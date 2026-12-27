import Foundation

/// Browsing every item is a filter, never an import or move destination.
enum FolderSection: Equatable {
    case all
    case folder(UUID?)

    var folderID: UUID? {
        if case let .folder(id) = self { return id }
        return nil
    }

    func includes(_ id: UUID?) -> Bool { self == .all || id == folderID }
}

struct FolderLocation: Identifiable {
    let id: UUID
    let name: String
    let path: String
}

/// Build a single reachable, module-local tree. Resolve names only for display.
/// Never split a display path to find a destination: names may contain slashes.
struct VaultFolderIndex {
    let module: FolderModule
    private let byID: [UUID: VaultFolder]
    private let children: [UUID?: [VaultFolder]]
    private let pinned: Set<UUID>
    private let counts: [UUID?: Int]
    let ordered: [VaultFolder]
    let unfiledCount: Int

    init(_ folders: [VaultFolder], module: FolderModule, pinned: Set<UUID> = [],
         media: [MediaItem] = [], notes: [SecretNote] = [], excluding: UUID? = nil) {
        self.module = module
        self.pinned = pinned
        // A repeated identifier cannot be resolved safely by VaultFolderStore.
        // Omit both targets and their descendants, even if a duplicate is in another module.
        let active = folders.filter { !$0.isDeleted }
        var seen = Set<UUID>(), ambiguous = Set<UUID>()
        for folder in active where !seen.insert(folder.id).inserted {
            ambiguous.insert(folder.id)
        }
        let candidates = active.filter {
            $0.moduleRawValue == module.rawValue && $0.id != excluding && !ambiguous.contains($0.id)
        }
        let groups = Dictionary(grouping: candidates, by: \.parentID)
        var stack: [VaultFolder] = []
        var lookup: [UUID: VaultFolder] = [:]
        var tree: [UUID?: [VaultFolder]] = [:]
        var order: [VaultFolder] = []
        func enqueue(_ id: UUID?) {
            guard let group = groups[id] else { return }
            let sorted = group.sorted { left, right in
                let first = pinned.contains(left.id), second = pinned.contains(right.id)
                if first != second { return first }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
            tree[id] = sorted
            stack.append(contentsOf: sorted.reversed())
        }
        enqueue(nil)
        while let next = stack.popLast() {
            guard lookup[next.id] == nil else { continue }
            lookup[next.id] = next
            order.append(next)
            enqueue(next.id)
        }
        byID = lookup
        children = tree
        ordered = order

        var totals = [UUID?: Int]()
        if module == .note {
            for note in notes where !note.isDeleted { totals[note.folderID, default: 0] += 1 }
        } else {
            for item in media where !item.isDeleted && item.type.rawValue == module.rawValue {
                totals[item.folderID, default: 0] += 1
            }
        }
        // All must still include items with a missing or unusable folder. Only
        // genuinely unassigned items belong to the unfiled filter.
        unfiledCount = totals[nil, default: 0]
        let total = totals.values.reduce(0, +)
        for folder in order.reversed() where folder.parentID != nil {
            let count = totals[folder.id, default: 0]
            totals[folder.parentID, default: 0] += count
        }
        totals[nil] = total
        counts = totals
    }

    func folder(_ id: UUID?) -> VaultFolder? { id.flatMap { byID[$0] } }
    func children(of id: UUID?) -> [VaultFolder] { children[id] ?? [] }
    func count(in id: UUID?) -> Int { counts[id, default: 0] }
    var canFilter: Bool { !ordered.isEmpty || count(in: nil) > unfiledCount }

    /// Suggest an available sibling name. The store checks again on Save.
    func suggestedName(for input: String, at parentID: UUID?, excluding id: UUID? = nil) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let siblings = children(of: parentID)
        guard siblings.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame })
        else { return nil }
        let taken = Set(siblings.lazy.filter { $0.id != id }.map { $0.name.folding(options: .caseInsensitive, locale: nil) })
        let stem = name.folding(options: .caseInsensitive, locale: nil)
        var number = 2
        while taken.contains("\(stem) \(number)") { number += 1 }
        return "\(name) \(number)"
    }

    /// At the top level a pin also acts as a shortcut to a deeply nested folder.
    func shortcuts(at id: UUID?) -> [VaultFolder] {
        if id != nil || pinned.isEmpty { return children(of: id) }
        return ordered.filter { pinned.contains($0.id) } + children(of: nil).filter { !pinned.contains($0.id) }
    }

    func trail(to id: UUID?) -> [VaultFolder] {
        var result: [VaultFolder] = []
        var current = folder(id)
        var seen = Set<UUID>()
        while let row = current, seen.insert(row.id).inserted {
            result.append(row)
            current = folder(row.parentID)
        }
        return result.reversed()
    }

    func path(to id: UUID?) -> String? {
        guard let id else { return String(localized: "folders.root") }
        guard let row = folder(id) else { return nil }
        if row.parentID == nil { return row.name }
        return trail(to: id).map(\.name).joined(separator: " / ")
    }

    func matches(_ search: String) -> [VaultFolder] {
        let terms = search.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return ordered }
        return ordered.filter { row in
            let path = self.path(to: row.id) ?? row.name
            return terms.allSatisfy { path.localizedStandardContains(String($0)) }
        }
    }

    func destinations(matching search: String) -> [VaultFolder] {
        let rows = matches(search)
        guard !pinned.isEmpty else { return rows }
        return rows.filter { pinned.contains($0.id) } + rows.filter { !pinned.contains($0.id) }
    }
}

func folderLocations(in folders: [VaultFolder], module: FolderModule, excluding excludedID: UUID? = nil) -> [FolderLocation] {
    let index = VaultFolderIndex(folders, module: module, excluding: excludedID)
    return index.ordered.map { FolderLocation(id: $0.id, name: $0.name, path: index.path(to: $0.id) ?? $0.name) }
}
