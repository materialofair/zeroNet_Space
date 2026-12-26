import CryptoKit
import Foundation

/// SPBK v1. Only magic, version, random salt and frame lengths are public.
/// Each tag binds the header, record kind, ordinal and length. A final authenticated
/// marker and exact EOF are required, even when restoring a subset of the archive.
nonisolated private final class BackupFrames {
    enum Kind: UInt8 { case manifest = 1, thumbnail, original, diarySize, diary, finished }

    static let chunk = 1_024 * 1_024
    private static let magic = Data([0x53, 0x50, 0x42, 0x4B, 1])
    private let stream: FileHandle
    private let header: Data
    private let key: SymmetricKey
    private var ordinal: UInt64 = 0
    private var digest = SHA256()

    init(writing url: URL, password: String) throws {
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw BackupProblem.save }
        header = Self.magic + salt
        key = try EncryptionService.shared.backupKey(password: password, salt: salt)
        guard !FileManager.default.fileExists(atPath: url.path),
              FileManager.default.createFile(atPath: url.path, contents: nil,
                                             attributes: [.protectionKey: FileProtectionType.complete])
        else { throw BackupProblem.save }
        stream = try FileHandle(forWritingTo: url)
        try stream.write(contentsOf: header)
        digest.update(data: header)
    }

    init(reading url: URL, password: String) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw BackupProblem.invalid }
        stream = try FileHandle(forReadingFrom: url)
        guard let bytes = try stream.read(upToCount: Self.magic.count + 16),
              bytes.count == Self.magic.count + 16, bytes.starts(with: Self.magic) else { throw BackupProblem.invalid }
        header = bytes
        key = try EncryptionService.shared.backupKey(password: password, salt: Data(bytes.suffix(16)))
        digest.update(data: bytes)
    }

    private func context(_ kind: Kind, length: Data) -> Data {
        var data = header
        data.append(kind.rawValue)
        withUnsafeBytes(of: ordinal.bigEndian) { data.append(contentsOf: $0) }
        data.append(length)
        return data
    }

    func write(_ kind: Kind, _ bytes: Data) throws {
        try Task.checkCancellation()
        guard let count = UInt32(exactly: bytes.count + 28) else { throw BackupProblem.invalid }
        let length = withUnsafeBytes(of: count.bigEndian) { Data($0) }
        let box = try AES.GCM.seal(bytes, using: key, authenticating: context(kind, length: length))
        guard let block = box.combined, block.count == count else { throw BackupProblem.save }
        try stream.write(contentsOf: length)
        try stream.write(contentsOf: block)
        digest.update(data: length)
        digest.update(data: block)
        ordinal += 1
    }

    func read(_ kind: Kind, limit: Int) throws -> Data {
        try Task.checkCancellation()
        guard let bytes = try stream.read(upToCount: 4), bytes.count == 4 else { throw BackupProblem.invalid }
        let count = bytes.reduce(0) { ($0 << 8) | Int($1) }
        guard count >= 28, count <= limit + 28,
              let block = try stream.read(upToCount: count), block.count == count else { throw BackupProblem.invalid }
        let sealed = try AES.GCM.SealedBox(combined: block)
        let plain = try AES.GCM.open(sealed, using: key, authenticating: context(kind, length: bytes))
        digest.update(data: bytes)
        digest.update(data: block)
        ordinal += 1
        return plain
    }

    func chunks(_ kind: Kind, data: Data) throws {
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = min(offset + Self.chunk, data.endIndex)
            try autoreleasepool { try write(kind, data[offset..<end]) }
            offset = end
        }
    }

    func consume(_ kind: Kind, size: Int64, _ body: (Data) throws -> Void) throws {
        var remaining = size
        while remaining > 0 {
            try autoreleasepool {
                let data = try read(kind, limit: min(Int(remaining), Self.chunk))
                guard !data.isEmpty else { throw BackupProblem.invalid }
                try body(data)
                remaining -= Int64(data.count)
            }
        }
    }

    func finish(writing: Bool) throws -> Data {
        if writing {
            try write(.finished, Data())
            try stream.synchronize()
        } else {
            _ = try read(.finished, limit: 0)
            guard try stream.read(upToCount: 1)?.isEmpty != false else { throw BackupProblem.invalid }
        }
        try stream.close()
        return Data(digest.finalize())
    }
}

actor BackupWriter {
    private let frames: BackupFrames

    init(url: URL, password: String, manifest: BackupManifest) throws {
        try manifest.validate()
        let header = try JSONEncoder().encode(manifest)
        guard header.count <= BackupManifest.maximumManifest else { throw BackupProblem.unavailable }
        frames = try BackupFrames(writing: url, password: password)
        try frames.write(.manifest, header)
    }

    func appendMedia(_ url: URL, size: Int64, thumbnail: Data?, key: String) throws {
        // A derived preview is optional. Its absence is reported using the
        // authenticated manifest count. The original must still pass every check.
        var preview = Data()
        if let thumbnail {
            do {
                let data = try VaultThumbnail.open(thumbnail, key: key)
                if data.count <= BackupManifest.maximumThumbnail { preview = data }
            } catch {
                try Task.checkCancellation()
            }
        }
        try frames.write(.thumbnail, preview)
        try EncryptionService.shared.readOriginal(url, password: key, size: size) {
            try frames.chunks(.original, data: $0)
        }
    }

    func appendDiary(_ source: DiarySource, storage: DiaryStorage, key: String, sharing: Bool = false) throws {
        var doc = try source.read(using: storage, key: key)
        if sharing {
            doc.recoveryID = UUID()
            doc.baseModifiedAt = nil
            doc.initialFolderID = nil
        }
        let data = try JSONEncoder().encode(doc)
        guard data.count <= BackupManifest.maximumDiary else { throw BackupProblem.unavailable }
        try frames.write(.diarySize, withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) })
        try frames.chunks(.diary, data: data)
    }

    func finish() throws -> Data { try frames.finish(writing: true) }
}

actor BackupReader {
    let manifest: BackupManifest
    private let frames: BackupFrames
    private var titles = [UUID: String]()
    private var sizes = [UUID: Int64]()
    private var thumbnailSizes = [UUID: Int64]()
    private let fileSize: Int64

    init(url: URL, password: String) throws {
        frames = try BackupFrames(reading: url, password: password)
        let data = try frames.read(.manifest, limit: BackupManifest.maximumManifest)
        manifest = try JSONDecoder().decode(BackupManifest.self, from: data)
        try manifest.validate()
        fileSize = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }

    /// Validation and restore use exactly the same parser. A nil destination
    /// still authenticates every byte without exporting or materializing media.
    func readMedia(_ entry: VaultEntry, destination: URL?, key: String?, original: URL? = nil) throws -> Data? {
        let preview = try frames.read(.thumbnail, limit: BackupManifest.maximumThumbnail)
        if !preview.isEmpty { thumbnailSizes[entry.id] = Int64(preview.count) }
        if let original {
            guard destination == nil, key == nil,
                  !FileManager.default.fileExists(atPath: original.path),
                  FileManager.default.createFile(atPath: original.path, contents: nil,
                                                 attributes: [.protectionKey: FileProtectionType.complete])
            else { throw BackupProblem.save }
            let output = try FileHandle(forWritingTo: original)
            defer { try? output.close() }
            try frames.consume(.original, size: entry.size) { try output.write(contentsOf: $0) }
            try output.synchronize()
        } else if let destination, let key {
            try EncryptionService.shared.storeOriginal(to: destination, password: key, size: entry.size) { emit in
                try frames.consume(.original, size: entry.size, emit)
            }
        } else {
            try frames.consume(.original, size: entry.size) { _ in }
        }
        guard let key, !preview.isEmpty else { return nil }
        return try VaultThumbnail.seal(preview, key: key)
    }

    func readDocument(_ entry: VaultEntry) throws -> DiaryDocument {
        let bytes = try frames.read(.diarySize, limit: 4)
        let count = bytes.reduce(0) { ($0 << 8) | Int($1) }
        guard bytes.count == 4, count > 0, count <= BackupManifest.maximumDiary else { throw BackupProblem.invalid }
        var data = Data()
        try frames.consume(.diary, size: Int64(count)) { data.append($0) }
        let doc = try JSONDecoder().decode(DiaryDocument.self, from: data)
        guard doc.id == entry.id, doc.version == 1,
              doc.runs.allSatisfy({ run in
                  guard let photo = run.photo else { return true }
                  return (1...1_000_000).contains(photo.width) && (1...1_000_000).contains(photo.height)
              }) else { throw BackupProblem.invalid }
        titles[entry.id] = String(doc.title.prefix(256))
        sizes[entry.id] = Int64(count)
        return doc
    }

    func readDiary(_ entry: VaultEntry, storage: DiaryStorage, key: String?, copyID: UUID? = nil) throws -> Data? {
        var doc = try readDocument(entry)
        guard let key else { return nil }
        if let copyID {
            doc.id = copyID
            doc.title = BackupVersions.copyName(doc.title)
        }
        doc.recoveryID = UUID()
        doc.initialFolderID = nil
        doc.baseModifiedAt = nil
        return try storage.encrypt(doc, password: key)
    }

    func inspectDiary(_ entry: VaultEntry, excerptID: UUID?) throws -> BackupVersions.Excerpt? {
        let document = try readDocument(entry)
        return entry.id == excerptID ? BackupVersions.Excerpt(document) : nil
    }

    func finish() throws -> VerifiedBackup {
        if let expected = manifest.expectedThumbnails, thumbnailSizes.count > expected { throw BackupProblem.invalid }
        return try VerifiedBackup(manifest: manifest, fingerprint: frames.finish(writing: false),
                                  diaryTitles: titles, diarySizes: sizes, thumbnailSizes: thumbnailSizes, fileSize: fileSize)
    }
}
