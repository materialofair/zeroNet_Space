import CryptoKit
import Foundation
import SwiftData

/// Fingerprints are scoped to this unlocked screen and are never persisted.
/// Group only byte-identical originals of the same media type, not similar photos.
nonisolated struct DuplicateGroup: Identifiable, Sendable {
    let members: [VaultEntry]
    let fingerprint: Data
    var id: UUID { members[0].id }
    var savings: Int64 { members[0].size * Int64(members.count - 1) }
}

nonisolated struct VaultCheck: Sendable {
    let checked: Int
    let duplicates: [DuplicateGroup]
    let unreadable: [VaultEntry]
    let largest: [VaultEntry]
    var savings: Int64 { duplicates.reduce(0) { $0 + $1.savings } }

    struct Match: Hashable {
        let kind: String
        let size: Int64
        let fingerprint: Data
    }

    static func fingerprint(_ url: URL, password: String, size: Int64) throws -> Data {
        var hash = SHA256()
        try EncryptionService.shared.readOriginal(url, password: password, size: size) { hash.update(data: $0) }
        return Data(hash.finalize())
    }

    static func allowsRemoval(_ ids: Set<UUID>, groups: [DuplicateGroup]) -> Bool {
        guard !ids.isEmpty else { return false }
        var found = Set<UUID>()
        for group in groups {
            let members = Set(group.members.map(\.id))
            if members.isSubset(of: ids) { return false }
            found.formUnion(members.intersection(ids))
        }
        return found == ids
    }
}

extension OwnerLibrary {
    struct CheckedCopies {
        let selected: Set<UUID>
        let entries: [UUID: VaultEntry]
        let paths: [UUID: String]

        /// The guest-copy prompt and trash encryption can suspend. Recheck
        /// both sides of the decision immediately before committing.
        @MainActor func validate(_ ids: Set<UUID>, in context: ModelContext, files: FileStorageService) throws {
            guard ids == selected else { throw BackupProblem.changed }
            let list = Array(entries.keys)
            let matches = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { list.contains($0.id) }))
            guard matches.count == entries.count, Set(matches.map(\.id)) == Set(list) else { throw BackupProblem.changed }
            for item in matches {
                guard entries[item.id] == VaultEntry(item), paths[item.id] == item.encryptedPath,
                      files.fileExists(path: item.encryptedPath) else { throw BackupProblem.changed }
            }
        }
    }

    private func fingerprint(_ entry: VaultEntry, paths: [UUID: String]) async throws -> Data {
        guard let path = paths[entry.id] else { throw BackupProblem.changed }
        let url = resources.files.getFileURL(for: path)
        let password = try key()
        return try await vaultWork {
            try VaultCheck.fingerprint(url, password: password, size: entry.size)
        }
    }

    func checkLibrary(progress: @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> VaultCheck {
        let source = try inventory()
        let entries = source.manifest.entries
        let storage = resources.diary
        var failures = [VaultEntry]()
        var groups = [VaultCheck.Match: [VaultEntry]]()
        for (index, item) in entries.enumerated() {
            let password = try key()
            progress(index, entries.count)
            do {
                if item.isDiary {
                    let note = try diarySource(item.id)
                    try await vaultWork { _ = try note.read(using: storage, key: password) }
                } else {
                    let digest = try await fingerprint(item, paths: source.paths)
                    groups[.init(kind: item.kind, size: item.size, fingerprint: digest), default: []].append(item)
                }
            } catch {
                _ = try key()
                failures.append(item)
            }
        }
        guard try VaultInventory(writer(), created: source.manifest.created) == source else { throw BackupProblem.changed }
        let duplicates = groups.compactMap { match, members -> DuplicateGroup? in
            guard members.count > 1 else { return nil }
            return DuplicateGroup(members: members, fingerprint: match.fingerprint)
        }.sorted { $0.savings == $1.savings ? $0.id.uuidString < $1.id.uuidString : $0.savings > $1.savings }
        let bad = Set(failures.map(\.id))
        let largest = entries.filter { !$0.isDiary && !bad.contains($0.id) }
            .sorted { $0.size > $1.size }.prefix(10)
        progress(entries.count, entries.count)
        return VaultCheck(checked: entries.count, duplicates: duplicates, unreadable: failures, largest: Array(largest))
    }

    /// Always check the retained original as well as the selected copies. A
    /// matching name, size, or an old report alone cannot authorize a deletion.
    @discardableResult
    func checkRemoval(_ selected: Set<UUID>, in report: VaultCheck) async throws -> CheckedCopies {
        guard VaultCheck.allowsRemoval(selected, groups: report.duplicates) else { throw BackupProblem.changed }
        let source = try inventory()
        let entries = Dictionary(source.manifest.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var verified = [UUID: VaultEntry]()
        for group in report.duplicates where group.members.contains(where: { selected.contains($0.id) }) {
            for entry in group.members {
                guard entries[entry.id] == entry,
                      try await fingerprint(entry, paths: source.paths) == group.fingerprint else {
                    throw BackupProblem.changed
                }
                verified[entry.id] = entry
            }
        }
        let checked = CheckedCopies(selected: selected, entries: verified, paths: source.paths)
        try checked.validate(selected, in: writer(), files: resources.files)
        return checked
    }
}
