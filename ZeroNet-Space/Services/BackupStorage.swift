import Foundation
import SwiftData

/// The picker receives a copy of a verified, encrypted file. Neither exported
/// user copies nor another window's in-progress work are owned by this cleanup.
nonisolated enum BackupStorage {
    static let fileExtension = "spbackup"
    private static let root = URL.temporaryDirectory.appendingPathComponent("SealedPocket-Backups", isDirectory: true)
    private static let session = root.appendingPathComponent(UUID().uuidString, isDirectory: true)

    static func newFile(sharing: Bool = false) throws -> URL {
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        let prefix = sharing ? "SealedPocket-Selection" : "SealedPocket"
        let name = "\(prefix)-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(8))"
        return session.appendingPathComponent(name).appendingPathExtension(fileExtension)
    }

    static func discard(_ url: URL?) {
        guard let url, url.deletingLastPathComponent().standardizedFileURL.path == session.standardizedFileURL.path,
              url.pathExtension == fileExtension else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func cleanAbandonedFiles() {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for url in urls where url.lastPathComponent != session.lastPathComponent && UUID(uuidString: url.lastPathComponent) != nil {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func requireSpace(_ bytes: Int64, at url: URL) throws {
        guard let info = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
              let available = info[.systemFreeSize] as? Int64 else { return }
        guard bytes <= available - 100 * 1_024 * 1_024 else { throw BackupProblem.noSpace }
    }
}

/// Interrupted restores leave only encrypted files. The staging directory is
/// also the commit journal. An authenticated relaunch keeps any file already
/// referenced by SwiftData and removes only this transaction's orphans.
@MainActor
final class RestoreStaging {
    private static var active = Set<String>()
    private static let prefix = ".sp-restore-"
    private let root: URL
    private let directory: URL
    private let token = UUID().uuidString
    private var names = [String]()
    private var published = [URL]()

    init(files: FileStorageService) throws {
        root = files.getStorageDirectory()
        directory = root.appendingPathComponent(Self.prefix + token, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        Self.active.insert(token)
    }

    func destination() -> URL {
        let name = "R-" + token + "-" + UUID().uuidString + AppConstants.encryptedFileExtension
        names.append(name)
        return directory.appendingPathComponent(name)
    }

    func publish() throws {
        for name in names {
            let to = root.appendingPathComponent(name)
            try FileManager.default.moveItem(at: directory.appendingPathComponent(name), to: to)
            published.append(to)
        }
    }

    func close(committed: Bool) {
        defer { Self.active.remove(token) }
        if !committed {
            for url in published {
                do { try FileManager.default.removeItem(at: url) }
                catch { return } // Keep the journal for the next owner session.
            }
        }
        try? FileManager.default.removeItem(at: directory)
    }

    static func collectAbandoned(in library: OwnerLibrary) throws {
        let context = try library.writer()
        let root = library.resources.files.getStorageDirectory()
        let files = FileManager.default
        let contents = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let pending = contents.filter { $0.lastPathComponent.hasPrefix(prefix) }
        guard !pending.isEmpty else { return }
        var media = FetchDescriptor<MediaItem>()
        media.propertiesToFetch = [\.encryptedPath]
        var deleted = FetchDescriptor<VaultTrashItem>()
        deleted.propertiesToFetch = [\.encryptedPath]
        let references = try context.fetch(media).map(\.encryptedPath) + context.fetch(deleted).compactMap(\.encryptedPath)
        let live = Set(references.map { ($0 as NSString).lastPathComponent })
        for folder in pending {
            let token = String(folder.lastPathComponent.dropFirst(prefix.count))
            let flags = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard UUID(uuidString: token) != nil, !active.contains(token),
                  flags.isDirectory == true, flags.isSymbolicLink != true else { continue }
            let match = "R-" + token + "-"
            for url in contents where url.lastPathComponent.hasPrefix(match) && !live.contains(url.lastPathComponent) {
                let suffix = String(url.deletingPathExtension().lastPathComponent.dropFirst(match.count))
                guard UUID(uuidString: suffix) != nil, "." + url.pathExtension == AppConstants.encryptedFileExtension,
                      try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                try files.removeItem(at: url)
            }
            try files.removeItem(at: folder)
        }
    }
}
