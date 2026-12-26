import Foundation
import ImageIO
import UniformTypeIdentifiers

extension MediaItem {
    var isLivePhoto: Bool { type == .photo && fileExtension == LivePhotoPair.marker }
}

extension VaultEntry {
    nonisolated var isLivePhoto: Bool { kind == "photo" && ext == LivePhotoPair.marker }
}

/// One vault row and one encrypted stream, so quota, guest copies, undo and backup
/// cannot orphan either resource. The marker is internal and never exported.
nonisolated struct LivePhotoPair: Sendable {
    static let marker = ".splive"
    static let maximumStill = 32 * 1024 * 1024
    static let maximumMotion = 192 * 1024 * 1024
    static let maximumSize = maximumStill + maximumMotion + headerCount
    private static let magic = Data("SPLIVE1\n".utf8)
    private static let headerCount = 16
    private static let block = 512 * 1024
    let still: URL
    let movie: URL
    let imageBytes: Int
    let movieBytes: Int
    var byteCount: Int64 { Int64(Self.headerCount + imageBytes + movieBytes) }

    init(still: URL, movie: URL) throws {
        self.still = still
        self.movie = movie
        imageBytes = try Self.fileSize(still)
        movieBytes = try Self.fileSize(movie)
        guard imageBytes <= Self.maximumStill, movieBytes <= Self.maximumMotion else { throw Problem.tooLarge }
    }

    enum Problem: LocalizedError {
        case incomplete, tooLarge
        var errorDescription: String? {
            self == .tooLarge ? String(localized: "live.size") : String(localized: "live.incomplete")
        }
    }

    private static func fileSize(_ url: URL) throws -> Int {
        guard url.isFileURL else { throw Problem.incomplete }
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let facts = try fresh.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard facts.isRegularFile == true, facts.isSymbolicLink == false, let count = facts.fileSize,
              count > 0 else { throw Problem.incomplete }
        return count
    }

    func write(_ emit: (Data) throws -> Void) throws {
        var header = Self.magic
        for count in [imageBytes, movieBytes] {
            header.append(contentsOf: withUnsafeBytes(of: UInt32(count).bigEndian) { Array($0) })
        }
        try emit(header)
        for (url, count) in [(still, imageBytes), (movie, movieBytes)] {
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            try Self.copy(input, count: count, emit: emit)
            guard try input.read(upToCount: 1)?.isEmpty != false else { throw Problem.incomplete }
        }
    }

    private static func copy(_ input: FileHandle, count: Int,
                             emit: (Data) throws -> Void) throws {
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            guard let bytes = try input.read(upToCount: min(block, remaining)), !bytes.isEmpty
            else { throw Problem.incomplete }
            try emit(bytes)
            remaining -= bytes.count
        }
    }

    private static func lengths(_ header: Data, size: Int64) throws -> (still: Int, motion: Int) {
        guard header.count == headerCount, header.starts(with: magic) else { throw Problem.incomplete }
        let photo = header.dropFirst(magic.count).prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        let video = header.suffix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...maximumStill).contains(photo), (1...maximumMotion).contains(video),
              size == Int64(headerCount + photo + video) else { throw Problem.incomplete }
        return (photo, video)
    }

    /// Keep only the still in memory for OCR, similarity and zoom. Verify the
    /// rest of the stream too, even if the movie spans multiple backup chunks.
    static func preview(_ encrypted: URL, password: String, size: Int64) throws -> Data {
        guard size > headerCount, size <= maximumSize else { throw Problem.incomplete }
        var data = Data()
        var wanted: Int?
        try EncryptionService.shared.readOriginal(encrypted, password: password, size: size) { bytes in
            var block = bytes
            if wanted == nil {
                let count = min(headerCount - data.count, block.count)
                data.append(block.prefix(count))
                guard data.count == headerCount else { return }
                wanted = try lengths(data, size: size).still
                data.removeAll()
                block = block.dropFirst(count)
            }
            if let wanted, data.count < wanted { data.append(block.prefix(wanted - data.count)) }
        }
        guard let wanted, data.count == wanted else { throw Problem.incomplete }
        return data
    }

    static func imageExtension(_ data: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0, let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String),
              [.jpeg, .heic, .heif, .png].contains(type),
              let ext = type.preferredFilenameExtension else { throw Problem.incomplete }
        return type == .jpeg ? "jpg" : ext
    }

    /// The caller owns the private staging directory. No path or file extension
    /// from a backup is trusted as a resource type. Both files keep the same stem.
    static func extract(_ package: URL, named name: String, in directory: URL,
                        used: inout Set<String>, cancelled: () -> Bool = { false }) throws -> (photo: URL, movie: URL) {
        let size = try fileSize(package)
        let input = try FileHandle(forReadingFrom: package)
        defer { try? input.close() }
        let header = try input.read(upToCount: headerCount) ?? Data()
        let counts = try lengths(header, size: Int64(size))
        guard let image = try input.read(upToCount: counts.still), image.count == counts.still,
              !cancelled() else { throw Problem.incomplete }
        let ext = try imageExtension(image)
        let files = FileManager.default
        var photo: URL
        var movie: URL
        repeat {
            try Task.checkCancellation()
            photo = try ExportService.destination(named: name + "." + ext, in: directory, used: &used)
            movie = photo.deletingPathExtension().appendingPathExtension("mov")
        } while files.fileExists(atPath: movie.path) || !used.insert(movie.lastPathComponent.lowercased()).inserted
        try image.write(to: photo, options: [.withoutOverwriting, .completeFileProtection])
        var keep = false
        var created = false
        defer {
            if !keep {
                try? files.removeItem(at: photo)
                if created { try? files.removeItem(at: movie) }
            }
        }
        try Data().write(to: movie, options: [.withoutOverwriting, .completeFileProtection])
        created = true
        let output = try FileHandle(forWritingTo: movie)
        defer { try? output.close() }
        try copy(input, count: counts.motion) { bytes in
            guard !cancelled() else { throw CancellationError() }
            try output.write(contentsOf: bytes)
        }
        try output.synchronize()
        guard try input.read(upToCount: 1)?.isEmpty != false else { throw Problem.incomplete }
        keep = true
        return (photo, movie)
    }
}
