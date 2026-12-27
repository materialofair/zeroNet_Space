import Foundation
import SwiftData

nonisolated private struct TrashSnapshot: Codable, Sendable {
    let item: VaultEntry
    let path: String?
    let thumbnail: Data?
    let diary: DiaryDocument?

    func seal(key: String) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try EncryptionService.shared.encrypt(data: encoder.encode(self), password: key)
    }

    static func open(_ payload: Data, id: UUID, key: String) throws -> Self {
        let data = try EncryptionService.shared.decrypt(encryptedData: payload, password: key)
        let snapshot = try PropertyListDecoder().decode(Self.self, from: data)
        guard snapshot.item.id == id, snapshot.item.isDiary == (snapshot.path == nil),
              snapshot.item.isDiary ? snapshot.diary?.id == id : snapshot.diary == nil
        else { throw CocoaError(.fileReadCorruptFile) }
        return snapshot
    }
}

@MainActor
enum VaultTrash {
    /// The active guest's deletion is permanent. Provisioned copies are never
    /// retained in a trash that might survive a subsequent owner withdrawal.
    static func remove(_ ids: Set<UUID>, in context: ModelContext, auth: AuthenticationViewModel,
                       check: OwnerLibrary.CheckedCopies? = nil) async throws {
        let generation = auth.presentationGeneration
        guard !ids.isEmpty, auth.canPresentSensitiveResult(generation), GuestWorkspace.permits(context.container)
        else { throw GuestCredentialError.unavailable }
        if context.hasChanges { try context.save() }
        if GuestModeManager.shared.isOwnerMode {
            try await OwnerLibrary(context: context, auth: auth).moveToTrash(ids, check: check)
            return
        }
        guard check == nil, let space = GuestWorkspace.active, space.container === context.container,
              space.id == GuestModeManager.shared.profile?.id, let key = auth.sessionPassword
        else { throw GuestCredentialError.unavailable }
        try await space.resources.lookup.removeEntries(ids, password: key)
        guard !Task.isCancelled, auth.canPresentSensitiveResult(generation), GuestWorkspace.active === space,
              space.id == GuestModeManager.shared.profile?.id else { throw CancellationError() }
        let writer = ModelContext(context.container)
        writer.autosaveEnabled = false
        let (media, notes) = try records(ids, in: writer)
        let paths = media.map(\.encryptedPath)
        let storage = space.resources.diary
        for note in notes {
            let saved = try DiarySource(note).read(using: storage, key: key)
            try discardRedundantRecovery(saved.recoveryID, cipher: note.encryptedDiary, in: storage)
        }
        for item in media { writer.delete(item) }
        for note in notes { writer.delete(note) }
        // Keep origin links to any outstanding drafts. GuestTransfer prunes
        // links once both the record and its recovery have disappeared.
        try writer.save()
        NotificationCenter.default.post(name: .vaultLibraryChanged, object: context.container)
        ThumbnailImageLoader.shared.clearAll()
        for path in paths {
            MediaLoaderService.shared.clearCache(forPath: path)
            try space.resources.files.deleteFile(path: path)
        }
    }

    /// Only remove a byte-for-byte duplicate of the committed note. On save
    /// failure the complete original is still present in the database.
    fileprivate static func discardRedundantRecovery(_ id: UUID, cipher: Data?, in storage: DiaryStorage) throws {
        let url = storage.recoveryURL(id)
        guard let cipher, FileManager.default.fileExists(atPath: url.path),
              try Data(contentsOf: url) == cipher else { return }
        try storage.removeRecovery(id)
    }

    fileprivate static func records(_ ids: Set<UUID>, in context: ModelContext) throws -> ([MediaItem], [SecretNote]) {
        let list = Array(ids)
        let media = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { list.contains($0.id) }))
        let notes = try context.fetch(FetchDescriptor<SecretNote>(predicate: #Predicate { list.contains($0.id) }))
        guard !ids.isEmpty, media.count + notes.count == ids.count,
              Set(media.map(\.id) + notes.map(\.id)) == ids else { throw CocoaError(.fileReadNoSuchFile) }
        return (media, notes)
    }
}

extension OwnerLibrary {
    /// Generate snapshots off the main actor. Re-fetch after suspension so a
    /// concurrent edit, folder move or lock cannot commit an outdated deletion.
    func moveToTrash(_ ids: Set<UUID>, now: Date = Date(),
                     check: CheckedCopies? = nil,
                     save: (ModelContext) throws -> Void = { try $0.save() }) async throws {
        let key = try key()
        let source = try writer()
        let (media, notes) = try VaultTrash.records(ids, in: source)
        let storage = resources.diary
        let originals = media.map { (VaultEntry($0), $0.encryptedPath, $0.thumbnailData) }
        let diaries = notes.map { (VaultEntry($0), DiarySource($0)) }
        let (sealed, recoveryIDs) = try await vaultWork {
            var values = [UUID: Data]()
            var recoveryIDs = [UUID: UUID]()
            for (entry, path, thumbnail) in originals {
                try Task.checkCancellation()
                let snapshot = TrashSnapshot(item: entry, path: path, thumbnail: thumbnail, diary: nil)
                values[entry.id] = try snapshot.seal(key: key)
            }
            for (entry, source) in diaries {
                let document = try source.read(using: storage, key: key)
                recoveryIDs[entry.id] = document.recoveryID
                let snapshot = TrashSnapshot(item: entry, path: nil, thumbnail: nil, diary: document)
                values[entry.id] = try snapshot.seal(key: key)
            }
            return (values, recoveryIDs)
        }

        // Invalidate derived text before the commit. If a later save fails,
        // live originals can be indexed again on the next search.
        try await resources.lookup.removeEntries(ids, password: key)
        let writer = try writer()
        try check?.validate(ids, in: writer, files: resources.files)
        let (currentMedia, currentNotes) = try VaultTrash.records(ids, in: writer)
        let list = Array(ids)
        guard try writer.fetchCount(FetchDescriptor<VaultTrashItem>(predicate: #Predicate { list.contains($0.id) })) == 0
        else { throw CocoaError(.fileWriteFileExists) }
        let expected = Dictionary(uniqueKeysWithValues: (originals.map { $0.0 } + diaries.map { $0.0 }).map { ($0.id, $0) })
        let paths = Dictionary(uniqueKeysWithValues: originals.map { ($0.0.id, $0.1) })
        for item in currentMedia {
            guard expected[item.id] == VaultEntry(item), paths[item.id] == item.encryptedPath, let payload = sealed[item.id]
            else { throw DiaryStorage.SaveError.conflict }
            writer.insert(VaultTrashItem(id: item.id, deletedAt: now, path: item.encryptedPath,
                                         byteCount: item.fileSize, payload: payload))
            writer.delete(item)
        }
        let savedNotes = Dictionary(uniqueKeysWithValues: diaries.map { ($0.0.id, $0.1) })
        for note in currentNotes {
            let current = DiarySource(note)
            guard expected[note.id] == VaultEntry(note), let payload = sealed[note.id],
                  let saved = savedNotes[note.id], saved.cipher == current.cipher,
                  saved.legacy?.title == current.legacy?.title, saved.legacy?.runs == current.legacy?.runs,
                  let recoveryID = recoveryIDs[note.id]
            else { throw DiaryStorage.SaveError.conflict }
            try VaultTrash.discardRedundantRecovery(recoveryID, cipher: saved.cipher, in: storage)
            writer.insert(VaultTrashItem(id: note.id, deletedAt: now, path: nil,
                                         byteCount: Int64(payload.count), payload: payload))
            writer.delete(note)
        }
        try save(writer)
        for path in paths.values { MediaLoaderService.shared.clearCache(forPath: path) }
        ThumbnailImageLoader.shared.clearAll()
        didChange()
    }

    func trashTitle(_ row: VaultTrashItem) async throws -> String {
        let key = try key()
        guard row.modelContext?.container === container, !row.isDeleted, !row.purging, row.expiresAt > Date()
        else { throw CocoaError(.fileReadNoSuchFile) }
        let id = row.id, payload = row.payload
        let title = try await vaultWork {
            let snapshot = try TrashSnapshot.open(payload, id: id, key: key)
            return snapshot.diary?.title ?? snapshot.item.filename
        }
        _ = try self.key()
        return title
    }

    private func trashRows(_ ids: Set<UUID>, in context: ModelContext) throws -> [VaultTrashItem] {
        let list = Array(ids)
        let rows = try context.fetch(FetchDescriptor<VaultTrashItem>(predicate: #Predicate { list.contains($0.id) }))
        guard !ids.isEmpty, rows.count == ids.count, Set(rows.map(\.id)) == ids else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return rows
    }

    func restoreTrash(_ ids: Set<UUID>, now: Date = Date()) async throws {
        let password = try key()
        let resources = resources
        let read = try writer()
        let target = try writer()
        let rows = try trashRows(ids, in: read)
        var stamps = [UUID: Date]()
        for row in rows {
            guard !row.purging, row.expiresAt > now else { throw CocoaError(.fileReadNoSuchFile) }
            let payload = row.payload, id = row.id, path = row.encryptedPath
            stamps[id] = row.deletedAt
            let (entry, thumbnail, diary) = try await vaultWork {
                let snapshot = try TrashSnapshot.open(payload, id: id, key: password)
                guard snapshot.path == path else { throw CocoaError(.fileReadCorruptFile) }
                if let path {
                    try EncryptionService.shared.readOriginal(resources.files.getFileURL(for: path),
                                                              password: password, size: snapshot.item.size) { _ in }
                }
                let diary = try snapshot.diary.map { try resources.diary.encrypt($0, password: password) }
                let thumbnail = try snapshot.thumbnail.map {
                    try VaultThumbnail.isSealed($0) ? $0 : VaultThumbnail.seal($0, key: password)
                }
                return (snapshot.item, thumbnail, diary)
            }
            _ = try key()
            if let diary {
                target.insert(entry.diary(cipher: diary, folder: entry.folderID))
            } else if let path {
                target.insert(try entry.media(path: path, thumbnail: thumbnail, folder: entry.folderID))
            }
        }

        let current = try writer()
        let list = Array(ids)
        guard try current.fetchCount(FetchDescriptor<MediaItem>(predicate: #Predicate { list.contains($0.id) })) == 0,
              try current.fetchCount(FetchDescriptor<SecretNote>(predicate: #Predicate { list.contains($0.id) })) == 0,
              try trashRows(ids, in: current).allSatisfy({ !$0.purging && $0.deletedAt == stamps[$0.id] && $0.expiresAt > now })
        else { throw DiaryStorage.SaveError.conflict }
        let folders = try current.fetch(FetchDescriptor<VaultFolder>())
        let modules = Dictionary(folders.map { ($0.id, $0.moduleRawValue) }, uniquingKeysWith: { a, _ in a })
        for model in target.insertedModelsArray {
            if let media = model as? MediaItem, let folder = media.folderID, modules[folder] != media.type.rawValue {
                media.folderID = nil
            }
            if let note = model as? SecretNote, let folder = note.folderID, modules[folder] != FolderModule.note.rawValue {
                note.folderID = nil
            }
        }
        for row in try trashRows(ids, in: target) { target.delete(row) }
        try target.save()
        didChange()
    }

    /// Commit intent before unlinking. A crash or locked filesystem leaves a
    /// retryable tombstone, never a "recoverable" item whose file was removed.
    func purgeTrash(_ ids: Set<UUID>) throws {
        let writer = try writer()
        let rows = try trashRows(ids, in: writer)
        let paths = Set(rows.compactMap(\.encryptedPath))
        if !paths.isEmpty {
            let live = try writer.fetch(FetchDescriptor<MediaItem>())
            let others = try writer.fetch(FetchDescriptor<VaultTrashItem>()).filter { !ids.contains($0.id) }
            let protected = (live.map(\.encryptedPath) + others.compactMap(\.encryptedPath))
                .map { resources.files.getFileURL(for: $0).standardizedFileURL.path }
            guard Set(protected).isDisjoint(with: paths.map { resources.files.getFileURL(for: $0).standardizedFileURL.path })
            else { throw CocoaError(.fileWriteNoPermission) }
        }
        for row in rows { row.purging = true }
        try writer.save()
        for path in paths { try resources.files.deleteFile(path: path) }
        for row in rows { writer.delete(row) }
        try writer.save()
        didChange()
    }

    func collectExpiredTrash(now: Date = Date()) throws {
        let cutoff = now.addingTimeInterval(-VaultTrashItem.lifetime)
        let descriptor = FetchDescriptor<VaultTrashItem>(predicate: #Predicate { $0.purging || $0.deletedAt <= cutoff })
        let ids = try Set(writer().fetch(descriptor).map(\.id))
        if !ids.isEmpty { try purgeTrash(ids) }
    }
}
