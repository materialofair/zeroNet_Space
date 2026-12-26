import Foundation

nonisolated enum BackupProblem: LocalizedError {
    case invalid, unavailable, changed, empty, weakPassword, noSpace, save, pending

    var errorDescription: String? {
        switch self {
        case .invalid: String(localized: "backup.invalid")
        case .unavailable: String(localized: "backup.unreadable")
        case .changed: String(localized: "backup.changed")
        case .empty: String(localized: "backup.empty")
        case .weakPassword: String(localized: "backup.passwordHelp")
        case .noSpace: String(localized: "error.storageInsufficient")
        case .save: String(localized: "backup.saveFailed")
        case .pending: String(localized: "backup.pending")
        }
    }
}

nonisolated struct BackupFolder: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let parentID: UUID?
    let module: String
    let name: String

    @MainActor init(_ folder: VaultFolder) {
        id = folder.id
        parentID = folder.parentID
        module = folder.moduleRawValue
        name = folder.name
    }
}

nonisolated struct BackupManifest: Codable, Equatable, Sendable {
    let created: Date
    let folders: [BackupFolder]
    let entries: [VaultEntry]
    let expectedThumbnails: Int?
    // Remains nil on manual and earlier SPBK v1 archives. Only an authenticated
    // edition can participate in folder sync, regardless of the filename.
    var edition: FolderEdition? = nil

    static let maximumManifest = 16 * 1_024 * 1_024
    static let maximumThumbnail = 4 * 1_024 * 1_024
    static let maximumDiary = 80 * 1_024 * 1_024

    /// Validate before creating any record. The wire format cannot specify a disk path.
    func validate() throws {
        guard !entries.isEmpty || !folders.isEmpty else { throw BackupProblem.empty }
        if let edition, edition.sequence == 0 { throw BackupProblem.invalid }
        guard folders.count <= 50_000, entries.count <= 100_000,
              created.timeIntervalSinceReferenceDate.isFinite else { throw BackupProblem.invalid }
        if let expectedThumbnails {
            guard (0...entries.lazy.filter({ !$0.isDiary }).count).contains(expectedThumbnails) else {
                throw BackupProblem.invalid
            }
        }
        var identifiers = Set<UUID>()
        var table = [UUID: BackupFolder]()
        for folder in folders {
            guard identifiers.insert(folder.id).inserted,
                  Self.modules.contains(folder.module), !folder.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  folder.name.utf8.count <= 4_096 else { throw BackupProblem.invalid }
            table[folder.id] = folder
        }
        var checked = Set<UUID>()
        for folder in folders where !checked.contains(folder.id) {
            var chain = Set<UUID>()
            var current: UUID? = folder.id
            while let id = current {
                guard let node = table[id], node.module == folder.module, chain.insert(id).inserted else {
                    throw BackupProblem.invalid
                }
                if checked.contains(id) { break }
                current = node.parentID
            }
            checked.formUnion(chain)
        }
        var total: Int64 = 0
        for entry in entries {
            guard identifiers.insert(entry.id).inserted, Self.modules.contains(entry.kind),
                  entry.createdAt.timeIntervalSinceReferenceDate.isFinite,
                  entry.modifiedAt.timeIntervalSinceReferenceDate.isFinite,
                  entry.tags.count <= 1024, entry.tags.allSatisfy({ $0.utf8.count <= 4_096 })
            else { throw BackupProblem.invalid }
            if let folder = entry.folderID, table[folder]?.module != entry.kind { throw BackupProblem.invalid }
            if entry.isDiary {
                guard entry.size == 0, entry.filename.isEmpty else { throw BackupProblem.invalid }
            } else {
                guard entry.size > 0, entry.size <= 1 << 44, total <= (1 << 48) - entry.size,
                      entry.filename.utf8.count <= 4_096, !entry.filename.isEmpty,
                      entry.filename != ".", entry.filename != "..",
                      !entry.filename.contains("/"), !entry.filename.contains("\0"),
                      entry.ext.isEmpty || entry.ext.hasPrefix("."),
                      entry.duration.map({ $0.isFinite && $0 >= 0 && $0 < 1e10 }) ?? true,
                      [entry.width, entry.height].compactMap({ $0 }).allSatisfy({ (0...1_000_000).contains($0) })
                else { throw BackupProblem.invalid }
                total += entry.size
            }
        }
    }

    private static let modules = Set(["photo", "video", "audio", "document", "note"])
}

nonisolated struct VerifiedBackup: Sendable {
    let manifest: BackupManifest
    let fingerprint: Data
    let diaryTitles: [UUID: String]
    let diarySizes: [UUID: Int64]
    let thumbnailSizes: [UUID: Int64]
    let fileSize: Int64

    var omittedThumbnails: Int { (manifest.expectedThumbnails ?? thumbnailSizes.count) - thumbnailSizes.count }
}

nonisolated struct BackupProgress: Sendable {
    enum Phase { case writing, checking, restoring }
    let phase: Phase
    let completed: Int
    let total: Int
    var fraction: Double { Double(completed) / Double(max(total, 1)) }

    /// Preserve every service checkpoint for cancellation and session checks.
    /// Only coalesce UI changes, always publishing phase boundaries and completion.
    @MainActor static func forDisplay(
        now: @escaping () -> ContinuousClock.Instant = { .now },
        _ receive: @escaping OwnerLibrary.Progress
    ) -> OwnerLibrary.Progress {
        var phase: Phase?
        var nextRefresh = now()
        return { state in
            let instant = now()
            guard state.completed == 0 || state.completed >= state.total ||
                    phase != state.phase || instant >= nextRefresh else { return }
            phase = state.phase
            nextRefresh = instant.advanced(by: .milliseconds(100))
            receive(state)
        }
    }
}
