
import CryptoKit
import Foundation

/// A filename is only a discovery hint. The same record inside the encrypted
/// SPBK manifest must match before the recipient accepts any data.
nonisolated struct FolderEdition: Codable, Equatable, Sendable {
    let device: UUID
    let sequence: UInt64
    let nonce: UUID
    let sharesAdditions: Bool

    var filename: String {
        let prefix = sharesAdditions ? "SealedPocket-Sync" : "SealedPocket-Auto"
        return "\(prefix)_\(device.uuidString)_\(sequence)_\(nonce.uuidString).\(BackupStorage.fileExtension)"
    }

    init(device: UUID, sequence: UInt64, sharesAdditions: Bool) {
        self.device = device
        self.sequence = sequence
        self.nonce = UUID()
        self.sharesAdditions = sharesAdditions
    }

    init?(peerFile name: String) {
        let parts = (name as NSString).deletingPathExtension.components(separatedBy: "_")
        guard parts.count == 4, parts[0] == "SealedPocket-Sync", let id = UUID(uuidString: parts[1]),
              let generation = UInt64(parts[2]), generation > 0, let nonce = UUID(uuidString: parts[3])
        else { return nil }
        device = id
        sequence = generation
        self.nonce = nonce
        sharesAdditions = true
        guard filename == name else { return nil }
    }
}

nonisolated struct FolderSnapshot: Codable, Equatable, Sendable {
    let edition: FolderEdition
    let created: Date
    let size: Int64
    let fingerprint: Data
    let inventory: Data

    static func stamp(_ manifest: BackupManifest) throws -> Data {
        // Exclude creation time, the device record and thumbnail cache.
        let stable = BackupManifest(created: Date(timeIntervalSinceReferenceDate: 0), folders: manifest.folders,
                                    entries: manifest.entries, expectedThumbnails: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try Data(SHA256.hash(data: encoder.encode(stable)))
    }
}

nonisolated struct FolderBackupPlan: Codable, Equatable, Sendable {
    let device: UUID
    let bookmark: Data
    let label: String
    let password: String
    let sharesAdditions: Bool
    var history = [FolderSnapshot]()
    // Keep the identities, including those already deleted here. Receiving
    // another device's next snapshot must never resurrect those records.
    var seen = Set<UUID>()
    var received = [UUID: FolderEdition]()
    var pending = [UUID: FolderEdition]()
    // Earlier plans contain no comparison data. Store only a count by edition,
    // never excerpts or filenames. The browser compares again when opened.
    var differencesAtReceipt: [UUID: Int]?
    var lastCheck: Date?
    var imported = 0
    var deferred = 0
    var peerFailures = 0
    var retentionWarning = false
    var lastVerified: Date?

    init(folder: URL, password: String, sharesAdditions: Bool) throws {
        guard folder.isFileURL else { throw BackupProblem.save }
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        try FolderDirectory.checkDirectory(folder)
        bookmark = try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                           relativeTo: nil)
        label = (try? folder.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? folder.lastPathComponent
        device = UUID()
        self.password = password
        self.sharesAdditions = sharesAdditions
    }

    func resolve() throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil,
                          bookmarkDataIsStale: &stale)
        guard !stale, url.isFileURL else { throw BackupProblem.save }
        return url
    }
}

/// Private local state. The provider sees only encrypted archives, sizes,
/// generations and random installation IDs. Never store the passphrase,
/// bookmark or a list of the user's item IDs in defaults or the shared group.
nonisolated struct FolderBackupStore: Sendable {
    static let local = FolderBackupStore(root: .applicationSupportDirectory)
    let root: URL
    private var directory: URL { root.appendingPathComponent("FolderBackup", isDirectory: true) }
    var file: URL { directory.appendingPathComponent("settings-v1.sealed") }
    var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    func read(key: String) throws -> FolderBackupPlan {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false,
              let size = info.fileSize, size <= 64 * 1_024 * 1_024 else { throw BackupProblem.invalid }
        let data = try EncryptionService.shared.decrypt(encryptedData: Data(contentsOf: file), password: key)
        let settings = try JSONDecoder().decode(FolderBackupPlan.self, from: data)
        guard settings.history.allSatisfy({ $0.edition.device == settings.device }) else {
            throw BackupProblem.invalid
        }
        return settings
    }

    @MainActor
    func save(_ plan: FolderBackupPlan, library: OwnerLibrary) async throws {
        let key = try library.key()
        let bytes = try await vaultWork {
            try EncryptionService.shared.encrypt(data: JSONEncoder().encode(plan), password: key)
        }
        // Commit synchronously after the final authorization check, so a
        // cancelled write can't re-enable the feature after it was disabled.
        _ = try library.key()
        guard bytes.count <= 64 * 1_024 * 1_024 else { throw BackupProblem.noSpace }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        try bytes.write(to: file, options: [.atomic, .completeFileProtection])
    }

    @MainActor
    func forget(library: OwnerLibrary) throws {
        _ = try library.key()
        if exists { try FileManager.default.removeItem(at: file) }
    }
}
