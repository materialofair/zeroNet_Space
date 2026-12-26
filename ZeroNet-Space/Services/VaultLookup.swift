import Foundation
import ImageIO
import PDFKit
import Vision

nonisolated struct LookupEntry: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case photo, pdf, diary }
    struct Passage: Codable, Sendable {
        let page: Int?
        let text: String
    }

    let id: UUID
    let kind: Kind
    let stamp: String
    let name: String
    let pages: [Passage]
    var partial = false

    var size: Int {
        pages.reduce(name.utf8.count + stamp.utf8.count + 128) { $0 + $1.text.utf8.count + 48 }
    }
}

nonisolated struct LookupHit: Identifiable, Sendable {
    let id: UUID
    let kind: LookupEntry.Kind
    let name: String
    let page: Int?
    let snippet: String
    let rank: Int
}

/// The actor serializes cache removal, replacement, and resource-intensive recognition.
/// No SwiftData model, password or decrypted index is kept on the actor.
actor VaultLookup {
    static var shared: VaultLookup { VaultResources.active.lookup }
    static let textBudget = 8 * 1_024 * 1_024
    static let sourceLimit = 32 * 1_024 * 1_024
    static let itemLimit = 200_000
    static var cacheURL: URL { VaultResources.active.indexURL }
    private let file: URL

    private let files: FileStorageService

    init(file: URL = VaultLookup.cacheURL, storage: FileStorageService = .shared) {
        self.file = file
        self.files = storage
    }

    nonisolated struct Archive: Codable, Sendable {
        let entries: [LookupEntry]
        let paused: Bool
    }

    func restore(password: String) throws -> Archive? {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let bytes = info.fileSize, bytes < Self.textBudget * 3 else { throw CocoaError(.fileReadCorruptFile) }
        let data = try EncryptionService.shared.decrypt(encryptedData: Data(contentsOf: file), password: password)
        try Task.checkCancellation()
        return try JSONDecoder().decode(Archive.self, from: data)
    }

    func save(_ archive: Archive, password: String) throws {
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(archive)
        guard data.count + 44 < Self.textBudget * 3 else { throw CocoaError(.fileWriteOutOfSpace) }
        let encrypted = try EncryptionService.shared.encrypt(data: data, password: password)
        try Task.checkCancellation()
        try encrypted.write(to: file, options: [.atomic, .completeFileProtection])
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    /// A cache can always be rebuilt. If it cannot be filtered, invalidate it
    /// instead of retaining searchable content for a deleted record.
    func removeEntries(_ ids: Set<UUID>, password: String) throws {
        do {
            guard let archive = try restore(password: password) else { return }
            let retained = archive.entries.filter { !ids.contains($0.id) }
            guard retained.count != archive.entries.count else { return }
            try save(Archive(entries: retained, paused: archive.paused), password: password)
        } catch {
            try clear()
        }
    }

    nonisolated struct Media: Sendable {
        let id: UUID
        let kind: LookupEntry.Kind
        let path: String
        let size: Int64
        let name: String
    }

    func pdfData(path: String, password: String, size: Int64) throws -> Data {
        let url = try mediaURL(path: path, size: size)
        return try Self.read(url, password: password, size: size)
    }

    private func mediaURL(path: String, size: Int64) throws -> URL {
        let url = files.getFileURL(for: path).resolvingSymlinksInPath()
        guard url.deletingLastPathComponent().path == files.getStorageDirectory().resolvingSymlinksInPath().path,
              size >= 0, size <= Self.sourceLimit else { throw CocoaError(.fileReadNoPermission) }
        return url
    }

    nonisolated private static func read(_ url: URL, password: String, size: Int64) throws -> Data {
        try Task.checkCancellation()
        let bytes = try EncryptionService.shared.readForSearch(url, password: password, limit: Self.sourceLimit)
        guard size == 0 || bytes.count == size else { throw CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        return bytes
    }

    func media(_ input: Media, password: String, cached: LookupEntry?, cachedOnly: Bool = false) async throws -> LookupEntry {
        try Task.checkCancellation()
        let url = try mediaURL(path: input.path, size: input.size)
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, let modified = values.contentModificationDate,
              size > 0, size <= Self.sourceLimit * 2 else { throw CocoaError(.fileReadTooLarge) }
        let stamp = "\(url.lastPathComponent)/\(size)/\(input.size)/\(modified.timeIntervalSinceReferenceDate)"
        if let cached, cached.id == input.id, cached.kind == input.kind, cached.name == input.name,
           cached.stamp == stamp { return cached }
        guard !cachedOnly else { throw CocoaError(.fileReadCorruptFile) }
        let bytes = try Self.read(url, password: password, size: input.size)
        if input.kind == .pdf {
            return try Self.pdf(bytes, id: input.id, name: input.name, stamp: stamp)
        }
        guard input.kind == .photo else { throw CocoaError(.fileReadUnsupportedScheme) }
        let recognition = Recognition()
        let text = try await withTaskCancellationHandler {
            try Self.recognize(bytes, request: recognition.request)
        } onCancel: {
            recognition.request.cancel()
        }
        return LookupEntry(id: input.id, kind: .photo, stamp: stamp, name: input.name,
                           pages: text.isEmpty ? [] : [.init(page: nil, text: String(text.prefix(Self.itemLimit)))],
                           partial: text.count > Self.itemLimit)
    }

    nonisolated static func pdf(_ bytes: Data, id: UUID, name: String, stamp: String) throws -> LookupEntry {
        guard let document = PDFDocument(data: bytes), !document.isLocked, document.pageCount > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var pages: [LookupEntry.Passage] = []
        var remaining = itemLimit
        var partial = document.pageCount > 500
        for index in 0..<min(document.pageCount, 500) {
            try Task.checkCancellation()
            let text = autoreleasepool {
                document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            if text.isEmpty { continue }
            let portion = String(text.prefix(remaining))
            pages.append(.init(page: index + 1, text: portion))
            remaining -= portion.count
            if remaining == 0 {
                partial = partial || portion != text || index + 1 < document.pageCount
                break
            }
        }
        return LookupEntry(id: id, kind: .pdf, stamp: stamp, name: name, pages: pages, partial: partial)
    }

    /// The cancellation handler only calls VNRequest.cancel(), even during synchronous perform.
    private nonisolated final class Recognition: @unchecked Sendable {
        let request = VNRecognizeTextRequest()
    }

    private nonisolated static func recognize(_ bytes: Data, request: VNRecognizeTextRequest) throws -> String {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2800
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = false
        let supported = try request.supportedRecognitionLanguages()
        let preferred = Locale.preferredLanguages.first ?? "en"
        let language = supported.first { $0.prefix(2) == preferred.prefix(2) }
        let ordered = [language, "en-US", "zh-Hans", "zh-Hant"].compactMap { $0 }
        request.recognitionLanguages = ordered.reduce(into: [String]()) { result, value in
            if supported.contains(value), !result.contains(value) { result.append(value) }
        }
        try Task.checkCancellation()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
        return lines.joined(separator: "\n")
    }

    nonisolated struct Diary: Sendable {
        let id: UUID
        let updated: Date
        let title: String
        let content: String
        let cipher: Data?
    }

    func document(_ note: Diary, password: String) throws -> DiaryDocument {
        try Task.checkCancellation()
        if let cipher = note.cipher {
            let document = try DiaryStorage.shared.decrypt(cipher, password: password)
            guard document.id == note.id else { throw CocoaError(.fileReadCorruptFile) }
            return document
        }
        return .legacy(id: note.id, title: note.title, content: note.content, date: note.updated)
    }

    func diary(_ input: Diary, password: String) throws -> LookupEntry {
        let stamp = String(input.updated.timeIntervalSinceReferenceDate)
        let note = try document(input, password: password)
        let text = note.runs.map { $0.photo == nil ? $0.text : "\n" + $0.text }.joined()
        return LookupEntry(id: note.id, kind: .diary, stamp: stamp, name: String(note.title.prefix(512)),
                           pages: [.init(page: nil, text: String(text.prefix(Self.itemLimit)))],
                           partial: text.count > Self.itemLimit || note.title.count > 512)
    }

    /// Preserve global relevance. Grouping all photos before all PDFs can bury an exact title.
    nonisolated static func sections(_ hits: [LookupHit]) -> [[LookupHit]] {
        var sections: [[LookupHit]] = []
        for hit in hits {
            if sections.last?.first?.kind == hit.kind {
                sections[sections.count - 1].append(hit)
            } else {
                sections.append([hit])
            }
        }
        return sections
    }

    nonisolated static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    /// Return one hit per item and the first matching page, even when the name also matches.
    nonisolated static func matches(_ query: String, in entries: [LookupEntry]) throws -> [LookupHit] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var hits = [LookupHit]()
        for entry in entries {
            try Task.checkCancellation()
            // Persist a no-text result to avoid re-running OCR on every visit.
            guard !entry.pages.isEmpty else { continue }
            let name = entry.name.range(of: term, options: options)
            var passage: LookupEntry.Passage?
            var snippet = ""
            for candidate in entry.pages {
                try Task.checkCancellation()
                let text = candidate.text
                guard let range = text.range(of: term, options: options) else { continue }
                let start = text.index(range.lowerBound, offsetBy: -28, limitedBy: text.startIndex) ?? text.startIndex
                let end = text.index(range.upperBound, offsetBy: 48, limitedBy: text.endIndex) ?? text.endIndex
                snippet = (start > text.startIndex ? "…" : "") + text[start..<end].replacingOccurrences(of: "\n", with: " ")
                    + (end < text.endIndex ? "…" : "")
                passage = candidate
                break
            }
            guard name != nil || passage != nil else { continue }
            let exact = entry.name.compare(term, options: options) == .orderedSame
            hits.append(.init(id: entry.id, kind: entry.kind, name: entry.name,
                              page: passage?.page, snippet: snippet, rank: exact ? 0 : (name != nil ? 1 : 2)))
        }
        return hits.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            return $0.kind.rawValue < $1.kind.rawValue
        }
    }

    func search(_ query: String, in entries: [LookupEntry]) throws -> [LookupHit] {
        try Self.matches(query, in: entries)
    }
}
