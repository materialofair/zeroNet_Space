import Foundation
import SwiftData

/// One in-memory undo. A root assignment is a real source, not a missing entry.
struct FolderMoveReceipt: Identifiable {
    let id = UUID()
    let module: FolderModule
    let destination: UUID?
    fileprivate let container: ObjectIdentifier
    fileprivate let sources: [UUID: UUID?]
    var count: Int { sources.count }
}

@MainActor
struct VaultFolderStore {
    enum FolderError: LocalizedError {
        case access, name, duplicate, destination, cycle, item

        var errorDescription: String? {
            switch self {
            case .access: String(localized: "folders.error.access")
            case .name: String(localized: "folders.error.name")
            case .duplicate: String(localized: "folders.error.duplicate")
            case .destination: String(localized: "folders.error.destination")
            case .cycle: String(localized: "folders.error.cycle")
            case .item: String(localized: "folders.error.item")
            }
        }
    }

    private let context: ModelContext
    private let hasAccess: @MainActor () -> Bool

    init(context: ModelContext, hasAccess: @escaping @MainActor () -> Bool = {
        GuestModeManager.shared.hasLibraryAccess && AppSettings.shared.isVIP
    }) {
        self.context = context
        self.hasAccess = hasAccess
    }

    @discardableResult
    func create(name: String, parentID: UUID?, module: FolderModule) throws -> VaultFolder {
        try authorize()
        let staged = try isolatedWriter()
        try staged.validateDestination(parentID, module: module)
        let name = try staged.checkedName(name, parentID: parentID, module: module)
        let folder = VaultFolder(name: name, parentID: parentID, module: module)
        staged.context.insert(folder)
        try staged.context.save()
        return try fetchFolder(folder.id)
    }

    func rename(_ folder: VaultFolder, to name: String) throws {
        try update(folder) { writer, target, module in
            target.name = try writer.checkedName(name, parentID: target.parentID, module: module, excluding: target.id)
        }
    }

    func move(_ folder: VaultFolder, to parentID: UUID?) throws {
        try update(folder) { writer, target, module in
            try writer.checkMove(target, to: parentID, module: module)
            target.parentID = parentID
        }
    }

    func delete(_ folder: VaultFolder) throws {
        try authorize()
        let module = try currentModule(of: folder)
        let id = folder.id
        let staged = try isolatedWriter()
        let writer = staged.context
        let target = try staged.fetchFolder(id)
        let parent = target.parentID
        try staged.validateDestination(parent, module: module)
        let children = try writer.fetch(FetchDescriptor<VaultFolder>(predicate: #Predicate { $0.parentID == id }))
        for child in children {
            _ = try staged.checkedName(child.name, parentID: parent, module: module, excluding: id)
        }
        let media = try writer.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { $0.folderID == id }))
        let notes = try writer.fetch(FetchDescriptor<SecretNote>(predicate: #Predicate { $0.folderID == id }))
        for child in children { child.parentID = parent }
        for item in media { item.folderID = parent }
        for note in notes { note.folderID = parent }
        writer.delete(target)
        try writer.save()

        // Refetch just the promoted records so existing row models update immediately.
        let childIDs = children.map(\.id), mediaIDs = media.map(\.id), noteIDs = notes.map(\.id)
        if !childIDs.isEmpty {
            _ = try context.fetch(FetchDescriptor<VaultFolder>(predicate: #Predicate { childIDs.contains($0.id) }))
        }
        _ = try mediaItems(with: mediaIDs)
        _ = try entries(with: noteIDs)
    }

    @discardableResult
    func move(media: [MediaItem], notes: [SecretNote], module: FolderModule, to folderID: UUID?) throws -> FolderMoveReceipt {
        try authorize()
        guard media.allSatisfy({ $0.modelContext === context && !$0.isDeleted }),
              notes.allSatisfy({ $0.modelContext === context && !$0.isDeleted && module == .note })
        else { throw FolderError.item }

        let mediaIDs = Array(Set(media.map(\.id))), noteIDs = Array(Set(notes.map(\.id)))
        let writer = try isolatedWriter()
        try writer.validateDestination(folderID, module: module)
        let mediaRows = try writer.mediaItems(with: mediaIDs)
        let noteRows = try writer.entries(with: noteIDs)
        guard mediaRows.count == mediaIDs.count, noteRows.count == noteIDs.count,
              Set(mediaRows.map(\.id)) == Set(mediaIDs), Set(noteRows.map(\.id)) == Set(noteIDs),
              mediaRows.allSatisfy({ $0.type.rawValue == module.rawValue })
        else { throw FolderError.item }

        var sources: [UUID: UUID?] = [:]
        for item in mediaRows where item.folderID != folderID {
            sources.updateValue(item.folderID, forKey: item.id)
            item.folderID = folderID
        }
        for note in noteRows where note.folderID != folderID {
            sources.updateValue(note.folderID, forKey: note.id)
            note.folderID = folderID
        }
        try writer.context.save()
        _ = try mediaItems(with: mediaIDs)
        _ = try entries(with: noteIDs)
        return FolderMoveReceipt(module: module, destination: folderID,
                                 container: ObjectIdentifier(context.container), sources: sources)
    }

    /// Do not partially undo a batch after another edit, deletion, or workspace change.
    func undo(_ receipt: FolderMoveReceipt) throws {
        try authorize()
        guard receipt.container == ObjectIdentifier(context.container) else { throw FolderError.access }
        let writer = try isolatedWriter()
        try writer.validateOrigins(of: receipt)
        let ids = Array(receipt.sources.keys)
        let media = try writer.mediaItems(with: receipt.module == .note ? [] : ids)
        let notes = try writer.entries(with: receipt.module == .note ? ids : [])
        guard media.count + notes.count == ids.count,
              Set(media.map(\.id) + notes.map(\.id)) == Set(ids),
              media.allSatisfy({ $0.type.rawValue == receipt.module.rawValue && $0.folderID == receipt.destination }),
              notes.allSatisfy({ $0.folderID == receipt.destination }) else { throw FolderError.item }
        for item in media { item.folderID = receipt.sources[item.id] ?? nil }
        for note in notes { note.folderID = receipt.sources[note.id] ?? nil }
        try writer.context.save()
        if !media.isEmpty { _ = try mediaItems(with: ids) }
        if !notes.isEmpty { _ = try entries(with: ids) }
    }

    /// Set placement before the importer's own insert/save, including mixed-type imports.
    func prepareImport(_ items: [MediaItem], to folderID: UUID) throws {
        try authorize()
        let destination = try fetchFolder(folderID)
        for item in items where item.type.rawValue == destination.moduleRawValue {
            item.folderID = folderID
        }
    }

    // A failed SwiftData save can leave the live context's cached values changed even
    // after rollback. Keep all folder mutations isolated from the UI until committed.
    private func isolatedWriter() throws -> VaultFolderStore {
        if context.hasChanges { try context.save() }
        let writer = ModelContext(context.container)
        writer.autosaveEnabled = false
        return VaultFolderStore(context: writer, hasAccess: hasAccess)
    }

    private func update(_ folder: VaultFolder, changes: (VaultFolderStore, VaultFolder, FolderModule) throws -> Void) throws {
        try authorize()
        let module = try currentModule(of: folder)
        let writer = try isolatedWriter()
        let target = try writer.fetchFolder(folder.id)
        try changes(writer, target, module)
        try writer.context.save()
        _ = try fetchFolder(target.id)
    }

    private func mediaItems(with ids: [UUID]) throws -> [MediaItem] {
        guard !ids.isEmpty else { return [] }
        return try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { ids.contains($0.id) }))
    }

    private func entries(with ids: [UUID]) throws -> [SecretNote] {
        guard !ids.isEmpty else { return [] }
        return try context.fetch(FetchDescriptor<SecretNote>(predicate: #Predicate { ids.contains($0.id) }))
    }

    private func authorize() throws {
        guard hasAccess(), GuestWorkspace.permits(context.container) else { throw FolderError.access }
    }

    private func fetchFolder(_ id: UUID) throws -> VaultFolder {
        var descriptor = FetchDescriptor<VaultFolder>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 2
        let matches = try context.fetch(descriptor)
        guard matches.count == 1, let folder = matches.first, !folder.isDeleted else { throw FolderError.destination }
        return folder
    }

    /// A mixed selection can come from hundreds of folders. Check all non-root
    /// origins in one fetch and refuse a missing or ambiguous ID before writing.
    private func validateOrigins(of receipt: FolderMoveReceipt) throws {
        let origins = Set(receipt.sources.values.compactMap { $0 })
        guard !origins.isEmpty else { return }
        let ids = Array(origins)
        let folders = try context.fetch(FetchDescriptor<VaultFolder>(predicate: #Predicate { ids.contains($0.id) }))
        guard folders.count == ids.count, Set(folders.map(\.id)) == origins,
              folders.allSatisfy({ !$0.isDeleted && $0.moduleRawValue == receipt.module.rawValue })
        else { throw FolderError.destination }
    }

    private func currentModule(of folder: VaultFolder) throws -> FolderModule {
        guard folder.modelContext === context, !folder.isDeleted,
              let module = FolderModule(rawValue: folder.moduleRawValue),
              try fetchFolder(folder.id) === folder else { throw FolderError.destination }
        return module
    }

    private func validateDestination(_ id: UUID?, module: FolderModule) throws {
        if let id, try fetchFolder(id).moduleRawValue != module.rawValue { throw FolderError.destination }
    }

    private func checkedName(_ input: String, parentID: UUID?, module: FolderModule, excluding: UUID? = nil) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw FolderError.name }
        let rawModule = module.rawValue
        let siblings = try context.fetch(FetchDescriptor<VaultFolder>(predicate: #Predicate {
            $0.parentID == parentID && $0.moduleRawValue == rawModule
        }))
        guard !siblings.contains(where: { $0.id != excluding && $0.name.caseInsensitiveCompare(name) == .orderedSame })
        else { throw FolderError.duplicate }
        return name
    }

    private func checkMove(_ folder: VaultFolder, to parentID: UUID?, module: FolderModule) throws {
        var visited: Set<UUID> = [folder.id]
        var ancestor = parentID
        while let id = ancestor {
            guard visited.insert(id).inserted else { throw FolderError.cycle }
            let parent = try fetchFolder(id)
            guard parent.moduleRawValue == module.rawValue else { throw FolderError.destination }
            ancestor = parent.parentID
        }
        _ = try checkedName(folder.name, parentID: parentID, module: module, excluding: folder.id)
    }
}
