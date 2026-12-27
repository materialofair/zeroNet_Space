import Foundation
import SwiftData

/// This mapping only exists inside the recipient store. A copied item gets its own new UUID.
@Model
final class GuestOrigin {
    var localID: UUID
    var sourceID: UUID

    var originalModification: Date?
    var originalName: String?

    init(localID: UUID, sourceID: UUID, modifiedAt: Date, name: String? = nil) {
        originalModification = modifiedAt
        originalName = name
        self.localID = localID
        self.sourceID = sourceID
    }
}

/// Readers capture these immutable services before dispatching work off the main actor.
nonisolated final class VaultResources: Sendable {
    static let owner = VaultResources()
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current = owner

    static var active: VaultResources {
        lock.withLock { current }
    }

    @MainActor static func activate(_ resources: VaultResources) {
        lock.withLock { current = resources }
    }

    let files: FileStorageService
    let diary: DiaryStorage
    let indexURL: URL
    let lookup: VaultLookup

    init(directory: URL? = nil) {
        files = FileStorageService(directory: directory?.appendingPathComponent("Media", isDirectory: true))
        diary = DiaryStorage(directory: directory?.appendingPathComponent("Recovery", isDirectory: true))
        indexURL = (directory ?? URL.cachesDirectory).appendingPathComponent("VaultLookup-v1.sealed")
        lookup = VaultLookup(file: indexURL, storage: files)
    }
}

@MainActor
final class GuestWorkspace {
    let id: UUID
    let container: ModelContainer
    let resources: VaultResources
    static private(set) var active: GuestWorkspace?
    private static var stores = [UUID: GuestWorkspace]()

    private static let root = URL.applicationSupportDirectory.appendingPathComponent("GuestSpaces", isDirectory: true)
    static func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    private static func retiring(_ id: UUID) -> URL {
        root.appendingPathComponent("Removing-" + id.uuidString, isDirectory: true)
    }

    // The credential catalogue is the commit point. If a process stops between the rename
    // and that commit, the next authenticated session can restore the original directory.
    private static func restoreIfNeeded(_ id: UUID) throws {
        let files = FileManager.default
        if files.fileExists(atPath: retiring(id).path) {
            try files.moveItem(at: retiring(id), to: directory(id))
        }
    }

    static func cleanRetiredSpaces() {
        let files = FileManager.default
        guard let ids = try? GuestCredentials.shared.profiles().map(\.id),
              let urls = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for url in urls where url.lastPathComponent.hasPrefix("Removing-") {
            guard let id = UUID(uuidString: String(url.lastPathComponent.dropFirst("Removing-".count))),
                  !ids.contains(id) else { continue }
            try? files.removeItem(at: url)
        }
    }

    static func retire(_ id: UUID, commit: () throws -> Void) throws {
        stores[id] = nil
        let files = FileManager.default
        try restoreIfNeeded(id)
        let original = directory(id)
        let staged = retiring(id)
        let present = files.fileExists(atPath: original.path)
        if present { try files.moveItem(at: original, to: staged) }
        do { try commit() } catch {
            if present { try files.moveItem(at: staged, to: original) }
            throw error
        }
        // A failed physical unlink is retried at the next owner login.
        if present { try? files.removeItem(at: staged) }
        for name in [AppConstants.UserDefaultsKeys.sortOrder, AppConstants.UserDefaultsKeys.gridColumns,
                     AppConstants.UserDefaultsKeys.pinnedFolders, AppConstants.UserDefaultsKeys.folderAppearances, "notice"] {
            UserDefaults.standard.removeObject(forKey: id.uuidString + "." + name)
        }
    }

    private init(id: UUID) throws {
        self.id = id
        try Self.restoreIfNeeded(id)
        var root = Self.directory(id)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        guard root.resolvingSymlinksInPath().standardizedFileURL.path ==
                root.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(id.uuidString).standardizedFileURL.path
        else { throw CocoaError(.fileReadNoPermission) }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        let schema = Schema([MediaItem.self, VaultFolder.self, SecretNote.self, GuestOrigin.self])
        let config = ModelConfiguration(schema: schema, url: root.appendingPathComponent("Library.store"),
                                        cloudKitDatabase: .none)
        container = try ModelContainer(for: schema, configurations: [config])
        resources = VaultResources(directory: root)
    }

    static func store(_ id: UUID) throws -> GuestWorkspace {
        if let existing = stores[id] { return existing }
        let store = try GuestWorkspace(id: id)
        stores[id] = store
        return store
    }

    static func permits(_ container: ModelContainer) -> Bool {
        if let active { return container === active.container }
        return !container.schema.entities.contains { $0.name == "GuestOrigin" }
    }

    static func open(_ profile: GuestProfile) throws {
        guard profile.enabled else { throw CocoaError(.fileReadNoPermission) }
        let store = try self.store(profile.id)
        clearTransientState()
        stores = [profile.id: store]
        active = store
        VaultResources.activate(store.resources)
        AppSettings.shared.selectDisplayPreferences(profile.id)
    }

    static func close() {
        clearTransientState()
        active = nil
        stores.removeAll()
        VaultResources.activate(.owner)
        AppSettings.shared.selectDisplayPreferences(nil)
    }

    private static func clearTransientState() {
        ExportService.shared.cancelCurrentExport()
        MediaLoaderService.shared.clearCache()
        ThumbnailImageLoader.shared.clearAll()
        let audio = AudioSessionController.shared
        if audio.hasRecording || audio.isPreparingRecording || audio.isRecording ||
            audio.playingID != nil || audio.isLoading || audio.isPlaying {
            audio.cleanup()
        }
    }
}
