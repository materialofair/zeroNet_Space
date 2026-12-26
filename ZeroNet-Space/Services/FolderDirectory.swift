
import CryptoKit
import Foundation

/// All provider work runs away from the main actor, under a balanced folder
/// grant. Copy encrypted archives locally before authenticating or restoring
/// them: providers can evict, replace, or rename a file between reads.
nonisolated struct FolderDirectory: Sendable {
    let root: URL

    static func checkDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false else { throw BackupProblem.save }
    }

    private func coordinated<T>(_ file: URL, writing: Bool = false, _ action: (URL) throws -> T) throws -> T {
        try Task.checkCancellation()
        let access = root.startAccessingSecurityScopedResource()
        defer { if access { root.stopAccessingSecurityScopedResource() } }
        try Self.checkDirectory(root)
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var result: Result<T, Error>?
        func work(_ url: URL) {
            result = Result {
                try Task.checkCancellation()
                guard url.standardizedFileURL == file.standardizedFileURL else { throw BackupProblem.changed }
                return try action(url)
            }
        }
        if writing {
            coordinator.coordinate(writingItemAt: file, options: [], error: &error, byAccessor: work)
        } else {
            coordinator.coordinate(readingItemAt: file, options: [], error: &error, byAccessor: work)
        }
        if let error { throw error }
        guard let result else { throw BackupProblem.save }
        return try result.get()
    }

    func peers(excluding device: UUID) throws -> [FolderEdition] {
        try coordinated(root) { folder in
            var latest = [UUID: FolderEdition]()
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                     options: [.skipsHiddenFiles])
            for file in files {
                try Task.checkCancellation()
                guard let edition = FolderEdition(peerFile: file.lastPathComponent), edition.device != device else { continue }
                if let prior = latest[edition.device] {
                    if prior.sequence > edition.sequence { continue }
                    if prior.sequence == edition.sequence && prior != edition { throw BackupProblem.changed }
                }
                latest[edition.device] = edition
                guard latest.count <= 32 else { throw BackupProblem.invalid }
            }
            return latest.values.sorted { $0.device.uuidString < $1.device.uuidString }
        }
    }

    private static func size(_ file: URL) throws -> Int64 {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false, let count = info.fileSize, count > 0
        else { throw BackupProblem.invalid }
        return Int64(count)
    }

    /// Stream so even a large video backup can be cancelled between blocks.
    private static func transfer(from input: URL, to output: URL? = nil, size: Int64) throws -> Data {
        let source = try FileHandle(forReadingFrom: input)
        defer { try? source.close() }
        var destination: FileHandle?
        if let output {
            try Data().write(to: output, options: [.withoutOverwriting, .completeFileProtection])
            destination = try FileHandle(forWritingTo: output)
        }
        defer { try? destination?.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while true {
            try Task.checkCancellation()
            let part = try autoreleasepool { try source.read(upToCount: 1_024 * 1_024) }
            guard let part, !part.isEmpty else { break }
            count += Int64(part.count)
            guard count <= size else { throw BackupProblem.changed }
            hash.update(data: part)
            try destination?.write(contentsOf: part)
        }
        guard count == size else { throw BackupProblem.changed }
        try destination?.synchronize()
        return Data(hash.finalize())
    }

    func publish(_ file: URL, as snapshot: FolderSnapshot) throws {
        let destination = root.appendingPathComponent(snapshot.edition.filename)
        try coordinated(destination, writing: true) { final in
            let manager = FileManager.default
            guard !manager.fileExists(atPath: final.path) else { throw BackupProblem.changed }
            let part = root.appendingPathComponent(".sp-\(UUID().uuidString).partial")
            defer { try? manager.removeItem(at: part) }
            let digest = try Self.transfer(from: file, to: part, size: snapshot.size)
            guard digest == snapshot.fingerprint, try Self.size(part) == snapshot.size else { throw BackupProblem.changed }
            try Task.checkCancellation()
            try manager.moveItem(at: part, to: final)
        }
        guard try contains(snapshot, verify: true) else { throw BackupProblem.save }
    }

    func contains(_ snapshot: FolderSnapshot, verify: Bool) throws -> Bool {
        let file = root.appendingPathComponent(snapshot.edition.filename)
        do {
            return try coordinated(file) { current in
                guard try Self.size(current) == snapshot.size else { return false }
                if verify { return try Self.transfer(from: current, size: snapshot.size) == snapshot.fingerprint }
                return true
            }
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            return false
        }
    }

    /// Only remove a byte-for-byte copy of a file this installation published.
    /// No globbing, no pruning peers or earlier installations, no replacing files.
    func retire(_ snapshot: FolderSnapshot) throws {
        let file = root.appendingPathComponent(snapshot.edition.filename)
        do {
            try coordinated(file, writing: true) { stored in
                guard try Self.size(stored) == snapshot.size,
                      try Self.transfer(from: stored, size: snapshot.size) == snapshot.fingerprint else {
                    throw BackupProblem.changed
                }
                try Task.checkCancellation()
                try FileManager.default.removeItem(at: stored)
            }
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            return
        }
    }

    func read(_ edition: FolderEdition) throws -> URL {
        let file = root.appendingPathComponent(edition.filename)
        let local = try BackupStorage.newFile()
        do {
            try coordinated(file) { source in
                let size = try Self.size(source)
                try BackupStorage.requireSpace(size, at: local.deletingLastPathComponent())
                _ = try Self.transfer(from: source, to: local, size: size)
            }
            try Task.checkCancellation()
            return local
        } catch {
            BackupStorage.discard(local)
            throw error
        }
    }
}
