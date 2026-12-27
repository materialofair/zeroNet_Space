import Foundation
import SwiftData

/// Search only metadata already disclosed by a verified archive. A folder
/// match includes all its descendants, without materializing every full path.
struct BackupFilter {
    var text = ""
    var module: FolderModule?
    private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var active: Bool { module != nil || !query.isEmpty }

    func matches(in backup: VerifiedBackup, eligible: Set<UUID>? = nil) -> [VaultEntry] {
        matches(in: backup.manifest, titles: backup.diaryTitles, eligible: eligible)
    }

    func matches(in manifest: BackupManifest, titles: [UUID: String], eligible: Set<UUID>?) -> [VaultEntry] {
        let query = query
        if eligible == nil, module == nil, query.isEmpty { return manifest.entries }
        var folders = Set<UUID>()
        if !query.isEmpty {
            let all = manifest.folders
            let children = Dictionary(grouping: all, by: \.parentID)
            var stack = all.filter { $0.name.localizedStandardContains(query) }
            while let folder = stack.popLast() {
                if folders.insert(folder.id).inserted {
                    stack.append(contentsOf: children[folder.id] ?? [])
                }
            }
        }
        return manifest.entries.filter { entry in
            guard eligible?.contains(entry.id) != false, module == nil || entry.kind == module?.rawValue else { return false }
            return query.isEmpty || entry.folderID.map(folders.contains) == true ||
                (titles[entry.id] ?? entry.filename).localizedStandardContains(query)
        }
    }
}

struct BackupAvailability {
    let existing: Set<UUID>
    let eligible: Set<UUID>
    let remaining: Int?
    let missingFolders: Int
    let localDifferences: Int
    // Active records with the same identity but different metadata. Tombstones
    // still block restoration and never become candidates for making a copy.
    var versions: [UUID: VaultEntry] = [:]
    var hasChanges: Bool { !eligible.isEmpty || missingFolders > 0 }

    func mediaCount(_ selected: Set<UUID>, in manifest: BackupManifest) -> Int {
        manifest.entries.lazy.filter { !$0.isDiary && selected.contains($0.id) }.count
    }

    /// Limit only the user's current selection. Never replace a deliberately
    /// unselected record, and never spend a media slot on a note.
    func fittingSelection(_ selected: Set<UUID>, in manifest: BackupManifest) -> Set<UUID> {
        var left = remaining ?? Int.max
        var result = Set<UUID>()
        for entry in manifest.entries where eligible.contains(entry.id) && selected.contains(entry.id) {
            if !entry.isDiary {
                guard left > 0 else { continue }
                left -= 1
            }
            result.insert(entry.id)
        }
        return result
    }
}

extension OwnerLibrary {
    /// Only the review screen can fall back to read-only access. Restore and
    /// synchronization still require a successful comparison at commit time.
    func restoreOptions(for verified: VerifiedBackup) throws -> BackupAvailability? {
        do {
            return try availability(for: verified)
        } catch {
            _ = try key()
            guard !verified.manifest.entries.isEmpty else { throw error }
            return nil
        }
    }

    func availability(for backup: VerifiedBackup) throws -> BackupAvailability {
        let reader = try writer()
        let current = try VaultInventory(reader).manifest
        var trash = FetchDescriptor<VaultTrashItem>()
        trash.propertiesToFetch = [\.id]
        let folders = try reader.fetch(FetchDescriptor<VaultFolder>())
        let records = try Set(current.entries.map(\.id) + reader.fetch(trash).map(\.id))
        let all = Set(backup.manifest.entries.map(\.id))
        guard records.isDisjoint(with: backup.manifest.folders.map(\.id)),
              all.isDisjoint(with: folders.map(\.id)) else { throw BackupProblem.changed }
        let remaining = try AppSettings.shared.isVIP ? nil : ImportQuota(in: reader).remaining
        let plan = try BackupFolderPlan(folders: backup.manifest.folders, existing: folders)
        let entries = Dictionary(backup.manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let directories = Dictionary(backup.manifest.folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let differences = current.entries.lazy.filter { entries[$0.id] != $0 }.count
            + current.folders.lazy.filter { directories[$0.id] != $0 }.count
        var versions = [UUID: VaultEntry]()
        for local in current.entries {
            if let other = entries[local.id], other.kind == local.kind, other != local {
                versions[local.id] = local
            }
        }
        return BackupAvailability(existing: records.intersection(all), eligible: all.subtracting(records),
                                  remaining: remaining, missingFolders: plan.insertions.count,
                                  localDifferences: differences, versions: versions)
    }
}

/// Resolve parents first, matching renamed local folders by identity and
/// independently created folders by sibling name. Never rename existing folders.
struct BackupFolderPlan {
    private struct Sibling: Hashable {
        let module: String
        let parent: UUID?
        let name: String
        init(_ module: String, _ parent: UUID?, _ name: String) {
            self.module = module
            self.parent = parent
            self.name = name.folding(options: .caseInsensitive, locale: nil)
        }
    }
    private(set) var mapping = [UUID: UUID]()
    private(set) var insertions = [VaultFolder]()

    init(folders: [BackupFolder], existing: [VaultFolder]) throws {
        let byID = Dictionary(existing.map { ($0.id, $0.moduleRawValue) }, uniquingKeysWith: { first, _ in first })
        var siblings = Dictionary(existing.map { (Sibling($0.moduleRawValue, $0.parentID, $0.name), $0.id) },
                                  uniquingKeysWith: { first, _ in first })
        let children = Dictionary(grouping: folders, by: \.parentID)
        var queue = children[nil] ?? []
        var offset = 0
        while offset < queue.count {
            let source = queue[offset]
            offset += 1
            let parent = source.parentID.flatMap { mapping[$0] }
            let key = Sibling(source.module, parent, source.name)
            guard let module = FolderModule(rawValue: source.module), mapping[source.id] == nil else {
                throw BackupProblem.invalid
            }
            if let current = byID[source.id] {
                guard current == source.module else { throw BackupProblem.changed }
                mapping[source.id] = source.id
            } else if let match = siblings[key] {
                mapping[source.id] = match
            } else {
                let folder = VaultFolder(name: source.name, parentID: parent, module: module)
                folder.id = source.id
                mapping[source.id] = folder.id
                siblings[key] = folder.id
                insertions.append(folder)
            }
            queue.append(contentsOf: children[source.id] ?? [])
        }
        guard mapping.count == folders.count else { throw BackupProblem.invalid }
    }

    static func needed(in manifest: BackupManifest, selected: Set<UUID>, all: Bool) -> [BackupFolder] {
        if all { return manifest.folders }
        let byID = Dictionary(manifest.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ids = Set<UUID>()
        for entry in manifest.entries where selected.contains(entry.id) {
            var folder = entry.folderID
            while let id = folder, ids.insert(id).inserted { folder = byID[id]?.parentID }
        }
        return manifest.folders.filter { ids.contains($0.id) }
    }
}
