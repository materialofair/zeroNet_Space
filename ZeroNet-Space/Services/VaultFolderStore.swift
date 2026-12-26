import Foundation
import SwiftData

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

    func move(media: [MediaItem], notes: [SecretNote], module: FolderModule, to folderID: UUID?) throws {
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
              mediaRows.allSatisfy({ $0.type.rawValue == module.rawValue })
        else { throw FolderError.item }

        for item in mediaRows { item.folderID = folderID }
        for note in noteRows { note.folderID = folderID }
        try writer.context.save()
        _ = try mediaItems(with: mediaIDs)
        _ = try entries(with: noteIDs)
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
        descriptor.fetchLimit = 1
        guard let folder = try context.fetch(descriptor).first, !folder.isDeleted else { throw FolderError.destination }
        return folder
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
