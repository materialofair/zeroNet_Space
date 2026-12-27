import Foundation
import SwiftData

struct GuestRow: Identifiable {
    let id: UUID
    let name: String
    let module: FolderModule
    let path: String
    let bytes: Int64
    let sourceID: UUID?
    var modified = false
}

/// The only bridge between stores. Calls are authorized as the owner, never by a guest PIN.
@MainActor
enum GuestTransfer {
    struct PendingDiary: LocalizedError {
        var errorDescription: String? { String(localized: "spaces.pendingDiary") }
    }

    private static var busy = Set<UUID>()
    static var hasGuests: Bool {
        guard GuestModeManager.shared.isOwnerMode else { return false }
        return (try? GuestCredentials.shared.profiles().isEmpty) != true
    }

    private static func ownerKey(_ auth: AuthenticationViewModel) throws -> String {
        guard auth.isAuthenticated, let key = auth.sessionPassword,
              GuestModeManager.shared.authenticatesOwnerKey(key), GuestWorkspace.active == nil
        else { throw GuestCredentialError.unavailable }
        return key
    }

    private static func key(_ profile: GuestProfile, auth: AuthenticationViewModel) throws -> String {
        try GuestCredentials.shared.key(for: profile.id, ownerKey: ownerKey(auth))
    }

    static func inventory(in context: ModelContext, auth: AuthenticationViewModel) throws -> [GuestRow] {
        guard GuestWorkspace.permits(context.container) else { throw GuestCredentialError.unavailable }
        return try rows(context, password: ownerKey(auth), origins: [:])
    }

    static func summary(_ profile: GuestProfile, auth: AuthenticationViewModel) throws -> (assigned: Int, bytes: Int64) {
        _ = try ownerKey(auth)
        guard try GuestCredentials.shared.profiles().contains(where: { $0.id == profile.id }) else {
            throw GuestCredentialError.unavailable
        }
        let context = ModelContext(try GuestWorkspace.store(profile.id).container)
        let live = try liveIDs(context)
        let links = try context.fetch(FetchDescriptor<GuestOrigin>())
        var media = FetchDescriptor<MediaItem>()
        media.propertiesToFetch = [\.fileSize]
        let bytes = try context.fetch(media).reduce(Int64(0)) { $0 + $1.fileSize }
        var diaryBytes: Int64 = 0
        try context.enumerate(FetchDescriptor<SecretNote>(), batchSize: 8) { note in
            diaryBytes += Int64(note.encryptedDiary?.count ?? note.content.utf8.count)
        }
        return (links.filter { live.contains($0.localID) }.count, bytes + diaryBytes)
    }

    static func inventory(_ profile: GuestProfile, auth: AuthenticationViewModel) throws -> [GuestRow] {
        let password = try key(profile, auth: auth)
        let context = ModelContext(try GuestWorkspace.store(profile.id).container)
        let origins = try context.fetch(FetchDescriptor<GuestOrigin>())
        let map = Dictionary(origins.map { ($0.localID, $0) }, uniquingKeysWith: { first, _ in first })
        var result = try rows(context, password: password, origins: map)
        var seen = Set(result.map(\.id))
        let recovery = try GuestWorkspace.store(profile.id).resources.diary
        for draft in try recovery.recoveries(password: password) where seen.insert(draft.id).inserted {
            result.append(GuestRow(id: draft.id, name: draft.title, module: .note, path: "",
                                   bytes: 0, sourceID: map[draft.id]?.sourceID, modified: map[draft.id] != nil))
        }
        return result
    }

    private static func rows(_ context: ModelContext, password: String, origins: [UUID: GuestOrigin]) throws -> [GuestRow] {
        let folders = try context.fetch(FetchDescriptor<VaultFolder>())
        let paths = Dictionary(FolderModule.allCases.flatMap { folderLocations(in: folders, module: $0) }
            .map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a })
        var result = try context.fetch(FetchDescriptor<MediaItem>()).map { item in
            let origin = origins[item.id]
            let modified = origin.map {
                $0.originalModification != item.modifiedAt || $0.originalName != item.fullFileName || item.folderID != nil
            } ?? false
            return GuestRow(id: item.id, name: item.fullFileName, module: FolderModule(rawValue: item.typeRawValue) ?? .document,
                     path: item.folderID.flatMap { paths[$0] } ?? "", bytes: item.fileSize, sourceID: origin?.sourceID, modified: modified)
        }
        for note in try context.fetch(FetchDescriptor<SecretNote>()) {
            let title = (try? document(note, password: password).title) ?? String(localized: "spaces.unreadable")
            let origin = origins[note.id]
            let modified = origin.map { $0.originalModification != note.modifiedAt || note.folderID != nil } ?? false
            result.append(GuestRow(id: note.id, name: title, module: .note,
                                   path: note.folderID.flatMap { paths[$0] } ?? "",
                                   bytes: Int64(note.encryptedDiary?.count ?? note.content.utf8.count),
                                   sourceID: origin?.sourceID, modified: modified))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func document(_ note: SecretNote, password: String) throws -> DiaryDocument {
        if let cipher = note.encryptedDiary {
            let doc = try DiaryStorage.shared.decrypt(cipher, password: password)
            guard doc.id == note.id else { throw CocoaError(.fileReadCorruptFile) }
            return doc
        }
        return .legacy(id: note.id, title: note.title, content: note.content, date: note.modifiedAt)
    }

    // Resolve IDs in the target store without activating it or changing the owner's session.
    static func previewDiary(_ id: UUID, in profile: GuestProfile, auth: AuthenticationViewModel) throws -> DiaryDocument {
        let password = try key(profile, auth: auth)
        let space = try GuestWorkspace.store(profile.id)
        let context = ModelContext(space.container)
        if let entry = try context.fetch(FetchDescriptor<SecretNote>(predicate: #Predicate { $0.id == id })).first {
            return try document(entry, password: password)
        }
        guard let draft = try space.resources.diary.recoveries(password: password)
            .filter({ $0.id == id }).max(by: { $0.updatedAt < $1.updatedAt })
        else { throw CocoaError(.fileReadNoSuchFile) }
        return draft
    }

    static func previewMedia(_ id: UUID, in profile: GuestProfile, auth: AuthenticationViewModel) throws -> MediaItem {
        _ = try key(profile, auth: auth)
        let context = try GuestWorkspace.store(profile.id).container.mainContext
        guard let item = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })).first
        else { throw CocoaError(.fileReadNoSuchFile) }
        return item
    }

    static func previewFile(_ item: MediaItem, in profile: GuestProfile, auth: AuthenticationViewModel) async throws -> URL {
        let generation = auth.presentationGeneration
        let password = try key(profile, auth: auth)
        let space = try GuestWorkspace.store(profile.id)
        guard item.modelContext === space.container.mainContext, !item.isDeleted,
              auth.canPresentSensitiveResult(generation) else { throw GuestCredentialError.unavailable }
        let url = try await space.resources.files.createDecryptedTempFileAsync(
            path: item.encryptedPath, password: password, preferredExtension: item.fileExtension
        )
        guard !Task.isCancelled, auth.canPresentSensitiveResult(generation),
              (try? GuestCredentials.shared.profiles().contains(profile)) == true else {
            try? FileManager.default.removeItem(at: url)
            throw CancellationError()
        }
        return url
    }

    static func assign(_ ids: Set<UUID>, to profile: GuestProfile, in context: ModelContext,
                       auth: AuthenticationViewModel) async throws {
        guard AppSettings.shared.isVIP else { throw GuestCredentialError.unavailable }
        try await transfer(ids, profile: profile, owner: context, auth: auth, assigning: true)
    }

    static func keep(_ ids: Set<UUID>, from profile: GuestProfile, in context: ModelContext,
                     auth: AuthenticationViewModel) async throws {
        try checkRemoval(profile, ids: ids, auth: auth)
        try await transfer(ids, profile: profile, owner: context, auth: auth, assigning: false)
    }

    private static func transfer(_ ids: Set<UUID>, profile: GuestProfile, owner: ModelContext,
                                 auth: AuthenticationViewModel, assigning: Bool) async throws {
        guard GuestWorkspace.permits(owner.container), !ids.isEmpty, busy.insert(profile.id).inserted
        else { throw GuestCredentialError.unavailable }
        defer { busy.remove(profile.id) }
        let generation = auth.presentationGeneration
        let master = try ownerKey(auth)
        let guestKey = try key(profile, auth: auth)
        let space = try GuestWorkspace.store(profile.id)
        let source = ModelContext(assigning ? owner.container : space.container)
        let target = ModelContext(assigning ? space.container : owner.container)
        target.autosaveEnabled = false
        let from = assigning ? VaultResources.owner : space.resources
        let to = assigning ? space.resources : VaultResources.owner
        let inputKey = assigning ? master : guestKey
        let outputKey = assigning ? guestKey : master
        let originals = try source.fetch(FetchDescriptor<MediaItem>()).filter { ids.contains($0.id) }
        let notes = try source.fetch(FetchDescriptor<SecretNote>()).filter { ids.contains($0.id) }
        guard originals.count + notes.count == ids.count else { throw GuestCredentialError.unavailable }
        var already = Set<UUID>()
        if assigning {
            let recovered = try space.resources.diary.scanRecoveries(password: guestKey)
            guard recovered.unreadableCount == 0 else { throw PendingDiary() }
            let live = try liveIDs(target).union(recovered.documents.map(\.id))
            for link in try target.fetch(FetchDescriptor<GuestOrigin>()) {
                if live.contains(link.localID) { already.insert(link.sourceID) } else { target.delete(link) }
            }
        }

        var written = [URL]()
        func checkSession() throws {
            try Task.checkCancellation()
            guard auth.canPresentSensitiveResult(generation), GuestModeManager.shared.isOwnerMode,
                  !assigning || AppSettings.shared.isVIP else { throw CancellationError() }
        }
        do {
            for item in originals where !already.contains(item.id) {
                try checkSession()
                let file = from.files.getFileURL(for: item.encryptedPath)
                let size = item.fileSize
                let path = UUID().uuidString + AppConstants.encryptedFileExtension
                let output = to.files.getFileURL(for: path)
                let originalThumbnail = item.thumbnailData
                let thumbnail = try await vaultWork {
                    let sealed = try originalThumbnail.map {
                        try VaultThumbnail.rewrap($0, from: inputKey, to: outputKey)
                    }
                    try EncryptionService.shared.copyEncrypted(file, to: output, from: inputKey, using: outputKey, size: size)
                    return sealed
                }
                written.append(output)
                try checkSession()
                let copy = MediaItem(fileName: item.fileName, fileExtension: item.fileExtension,
                                     fileSize: size, type: item.type, encryptedPath: path,
                                     thumbnailData: thumbnail, createdAt: item.createdAt,
                                     modifiedAt: item.modifiedAt, width: item.width, height: item.height,
                                     duration: item.duration)
                target.insert(copy)
                if assigning {
                    target.insert(GuestOrigin(localID: copy.id, sourceID: item.id,
                                              modifiedAt: copy.modifiedAt, name: copy.fullFileName))
                }
            }
            for note in notes where !already.contains(note.id) {
                try checkSession()
                var doc = try document(note, password: inputKey)
                let copy = SecretNote(title: "", content: "", isFavorite: note.isFavorite, tags: note.tags)
                doc.id = copy.id
                doc.recoveryID = UUID()
                doc.initialFolderID = nil
                doc.baseModifiedAt = nil
                copy.createdAt = note.createdAt
                copy.modifiedAt = note.modifiedAt
                copy.encryptedDiary = try to.diary.encrypt(doc, password: outputKey)
                target.insert(copy)
                if assigning {
                    target.insert(GuestOrigin(localID: copy.id, sourceID: note.id, modifiedAt: copy.modifiedAt))
                }
                await Task.yield()
            }
            try checkSession()
            guard try GuestCredentials.shared.profiles().contains(profile) else { throw GuestCredentialError.unavailable }
            if assigning {
                guard try liveIDs(ModelContext(owner.container)).isSuperset(of: ids) else {
                    throw GuestCredentialError.unavailable
                }
            }
            try target.save()
        } catch {
            target.rollback()
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    private static func liveIDs(_ context: ModelContext) throws -> Set<UUID> {
        var media = FetchDescriptor<MediaItem>()
        media.propertiesToFetch = [\.id]
        var notes = FetchDescriptor<SecretNote>()
        notes.propertiesToFetch = [\.id]
        return try Set(context.fetch(media).map(\.id) + context.fetch(notes).map(\.id))
    }

    static func assignments(for ids: Set<UUID>, auth: AuthenticationViewModel) throws -> [(GuestProfile, Set<UUID>)] {
        _ = try ownerKey(auth)
        guard busy.isEmpty else { throw GuestCredentialError.unavailable }
        var result = [(GuestProfile, Set<UUID>)]()
        for profile in try GuestCredentials.shared.profiles() {
            let context = ModelContext(try GuestWorkspace.store(profile.id).container)
            let links = try context.fetch(FetchDescriptor<GuestOrigin>())
            let local = Set(links.filter { ids.contains($0.sourceID) }.map(\.localID))
            if !local.isEmpty {
                let recovery = try GuestWorkspace.store(profile.id).resources.diary
                let scan = try recovery.scanRecoveries(password: key(profile, auth: auth))
                guard scan.unreadableCount == 0 else { throw PendingDiary() }
                let live = try local.intersection(liveIDs(context).union(scan.documents.map(\.id)))
                if !live.isEmpty { result.append((profile, live)) }
            }
        }
        return result
    }

    /// Never destroy a recovery-only entry or a newer edit. Requiring a save in the guest
    /// space first also prevents "keep all" from silently keeping just an older version.
    @discardableResult
    static func checkRemoval(_ profile: GuestProfile, ids: Set<UUID>?, auth: AuthenticationViewModel) throws -> [URL] {
        let password = try key(profile, auth: auth)
        let space = try GuestWorkspace.store(profile.id)
        let storage = space.resources.diary
        let scan = try storage.scanRecoveries(password: password)
        guard scan.unreadableCount == 0 else { throw PendingDiary() }
        let context = ModelContext(space.container)
        var duplicates = [URL]()
        for draft in scan.documents where ids?.contains(draft.id) ?? true {
            let id = draft.id
            let query = FetchDescriptor<SecretNote>(predicate: #Predicate { $0.id == id })
            guard let note = try context.fetch(query).first, try document(note, password: password) == draft
            else { throw PendingDiary() }
            duplicates.append(storage.recoveryURL(draft.recoveryID))
        }
        return duplicates
    }

    static func revoke(_ ids: Set<UUID>, from profile: GuestProfile, auth: AuthenticationViewModel) async throws {
        guard !busy.contains(profile.id) else { throw GuestCredentialError.unavailable }
        let duplicates = try checkRemoval(profile, ids: ids, auth: auth)
        let space = try GuestWorkspace.store(profile.id)
        let context = ModelContext(space.container)
        context.autosaveEnabled = false
        let links = try context.fetch(FetchDescriptor<GuestOrigin>()).filter { ids.contains($0.localID) }
        guard Set(links.map(\.localID)) == ids else { throw GuestCredentialError.unavailable }
        let items = try context.fetch(FetchDescriptor<MediaItem>()).filter { ids.contains($0.id) }
        let notes = try context.fetch(FetchDescriptor<SecretNote>()).filter { ids.contains($0.id) }
        let paths = items.map(\.encryptedPath)
        for link in links { context.delete(link) }
        for item in items { context.delete(item) }
        for note in notes { context.delete(note) }
        let files = FileManager.default
        let index = space.resources.indexURL
        if files.fileExists(atPath: index.path) { try files.removeItem(at: index) }
        var staged = [(URL, URL)]()
        do {
            for original in duplicates {
                let temporary = original.appendingPathExtension("redundant")
                try files.moveItem(at: original, to: temporary)
                staged.append((original, temporary))
            }
            try context.save()
        } catch {
            context.rollback()
            for (original, temporary) in staged { try files.moveItem(at: temporary, to: original) }
            throw error
        }
        for (_, duplicate) in staged { try? files.removeItem(at: duplicate) }
        for path in paths { try space.resources.files.deleteFile(path: path) }
    }

    static func delete(_ profile: GuestProfile, auth: AuthenticationViewModel) async throws {
        guard !busy.contains(profile.id) else { throw GuestCredentialError.unavailable }
        try checkRemoval(profile, ids: nil, auth: auth)
        let master = try ownerKey(auth)
        try GuestWorkspace.retire(profile.id) {
            try GuestCredentials.shared.remove(profile.id, ownerKey: master)
        }
    }
}
