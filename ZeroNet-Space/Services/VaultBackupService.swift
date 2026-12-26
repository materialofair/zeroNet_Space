import Foundation
import SwiftData

@MainActor
struct VaultInventory: Equatable {
    let manifest: BackupManifest
    let paths: [UUID: String]
    let estimatedBytes: Int64

    init(_ context: ModelContext, created: Date = Date(), measurePayloads: Bool = false,
         sharing selection: [VaultEntry]? = nil) throws {
        let requested = selection.map { entries in
            Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        if let selection {
            guard !selection.isEmpty else { throw BackupProblem.empty }
            guard requested?.count == selection.count else { throw BackupProblem.changed }
        }
        let folders = try selection == nil ? context.fetch(FetchDescriptor<VaultFolder>()).map(BackupFolder.init)
            .sorted { $0.id.uuidString < $1.id.uuidString } : []
        var entries = [VaultEntry]()
        var paths = [UUID: String]()
        var bytes: Int64 = 0
        var previews = 0
        var media = FetchDescriptor<MediaItem>()
        if !measurePayloads {
            media.propertiesToFetch = [\.id, \.folderID, \.fileName, \.fileExtension, \.fileSize, \.typeRawValue,
                                       \.encryptedPath, \.createdAt, \.modifiedAt, \.width, \.height, \.duration]
        }
        try context.enumerate(media, batchSize: 64) { item in
            if let requested, requested[item.id] == nil { return }
            guard item.fileSize >= 0, item.fileSize <= 1 << 44, bytes <= (1 << 48) - item.fileSize else {
                throw BackupProblem.unavailable
            }
            entries.append(VaultEntry(item))
            paths[item.id] = item.encryptedPath
            bytes += item.fileSize
            if measurePayloads, let thumbnail = item.thumbnailData {
                bytes += Int64(thumbnail.count)
                previews += 1
            }
        }
        try context.enumerate(FetchDescriptor<SecretNote>(), batchSize: 4) { note in
            if let requested, requested[note.id] == nil { return }
            entries.append(VaultEntry(note))
            if measurePayloads {
                bytes += Int64(note.encryptedDiary?.count ?? (note.title.utf8.count + note.content.utf8.count))
            }
        }
        if let requested {
            guard entries.count == requested.count, entries.allSatisfy({ requested[$0.id] == $0 })
            else { throw BackupProblem.changed }
            entries = entries.map(\.sharedCopy)
        }
        self.paths = paths
        self.estimatedBytes = bytes
        entries.sort { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt }
        manifest = BackupManifest(created: created, folders: folders, entries: entries,
                                  expectedThumbnails: measurePayloads ? previews : nil)
    }
}

extension OwnerLibrary {
    typealias Progress = @MainActor (BackupProgress) -> Void

    func inventory() throws -> VaultInventory { try VaultInventory(writer()) }

    func diarySource(_ id: UUID) throws -> DiarySource {
        let context = try writer()
        var fetch = FetchDescriptor<SecretNote>(predicate: #Predicate { $0.id == id })
        fetch.fetchLimit = 1
        guard let note = try context.fetch(fetch).first else { throw BackupProblem.changed }
        return DiarySource(note)
    }

    private func thumbnail(_ id: UUID) throws -> Data? {
        let context = try writer()
        var fetch = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
        fetch.fetchLimit = 1
        guard let item = try context.fetch(fetch).first else { throw BackupProblem.changed }
        return item.thumbnailData
    }

    static func validBackupPassword(_ password: String) -> Bool {
        password.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12 && password.utf8.count <= 1_024
    }

    /// A result is eligible for the document picker only after a full second,
    /// independent read of the completed archive. Never report a partial export.
    func makeBackup(password: String, edition: FolderEdition? = nil, sharing selection: [VaultEntry]? = nil,
                    progress: Progress = { _ in }) async throws -> (URL, VerifiedBackup) {
        let key = try key()
        guard Self.validBackupPassword(password) else { throw BackupProblem.weakPassword }
        guard edition == nil || selection == nil else { throw BackupProblem.invalid }
        let source = try VaultInventory(writer(), measurePayloads: true, sharing: selection)
        try source.manifest.validate()
        let url = try BackupStorage.newFile(sharing: selection != nil)
        try BackupStorage.requireSpace(source.estimatedBytes, at: url.deletingLastPathComponent())
        var draft = source.manifest
        draft.edition = edition
        let manifest = draft
        let total = manifest.entries.count
        var keep = false
        defer { if !keep { BackupStorage.discard(url) } }
        progress(.init(phase: .writing, completed: 0, total: total))
        let encoder = try await vaultWork { try BackupWriter(url: url, password: password, manifest: manifest) }
        for (index, entry) in manifest.entries.enumerated() {
            _ = try self.key()
            do {
                if entry.isDiary {
                    try await encoder.appendDiary(diarySource(entry.id), storage: resources.diary, key: key,
                                                  sharing: selection != nil)
                } else if let path = source.paths[entry.id] {
                    try await encoder.appendMedia(resources.files.getFileURL(for: path), size: entry.size,
                                                  thumbnail: thumbnail(entry.id), key: key)
                } else { throw BackupProblem.unavailable }
            } catch {
                try Task.checkCancellation()
                if (error as NSError).code == NSFileWriteOutOfSpaceError { throw BackupProblem.noSpace }
                throw BackupProblem.unavailable
            }
            _ = try self.key()
            progress(.init(phase: .writing, completed: index + 1, total: total))
        }
        let fingerprint = try await encoder.finish()
        let verified = try await verifyBackup(url, password: password, progress: progress)
        let current = try VaultInventory(writer(), created: manifest.created, sharing: selection)
        guard fingerprint == verified.fingerprint, verified.manifest == manifest,
              current.manifest.entries == manifest.entries, current.manifest.folders == manifest.folders,
              current.paths == source.paths else { throw BackupProblem.changed }
        keep = true
        return (url, verified)
    }

    func verifyBackup(_ url: URL, password: String, progress: Progress = { _ in }) async throws -> VerifiedBackup {
        try await inspectBackup(url, password: password, excerptID: nil, progress: progress).0
    }

    // Only return the requested excerpt after the entire archive, including
    // all other originals and the end marker, has authenticated successfully.
    func inspectBackup(_ url: URL, password: String, excerptID: UUID?, progress: Progress = { _ in })
        async throws -> (VerifiedBackup, BackupVersions.Excerpt?) {
        _ = try key()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let reader = try await vaultWork { try BackupReader(url: url, password: password) }
            let manifest = reader.manifest
            var excerpt: BackupVersions.Excerpt?
            let total = manifest.entries.count
            for (index, entry) in manifest.entries.enumerated() {
                _ = try key()
                progress(.init(phase: .checking, completed: index, total: total))
                if entry.isDiary {
                    if let requested = try await reader.inspectDiary(entry, excerptID: excerptID) {
                        excerpt = requested
                    }
                } else {
                    _ = try await reader.readMedia(entry, destination: nil, key: nil)
                }
            }
            let verified = try await reader.finish()
            _ = try key()
            progress(.init(phase: .checking, completed: total, total: total))
            return (verified, excerpt)
        } catch {
            _ = try key()
            throw BackupProblem.invalid
        }
    }

    /// Restore is additive. Encrypt each new payload with the receiving vault's
    /// key, re-check the preview and current library, then publish in one save.
    @discardableResult
    func restoreBackup(_ url: URL, password: String, preview: VerifiedBackup, selected: Set<UUID>,
                       copying current: VaultEntry? = nil,
                       progress: Progress = { _ in },
                       save: (ModelContext) throws -> Void = { try $0.save() }) async throws -> Int {
        let key = try key()
        let initial = try availability(for: preview)
        let manifest = preview.manifest
        let copyID: UUID?
        if let current {
            guard selected == [current.id], initial.versions[current.id] == current else { throw BackupProblem.changed }
            copyID = UUID()
        } else {
            guard selected.isSubset(of: initial.eligible),
                  !selected.isEmpty || (initial.eligible.isEmpty && initial.missingFolders > 0)
            else { throw BackupProblem.changed }
            copyID = nil
        }
        let count = initial.mediaCount(selected, in: manifest)
        try ImportQuota.check(additional: count, in: writer())
        let bytes = manifest.entries.filter { selected.contains($0.id) }.reduce(Int64(0)) {
            $0 + (preview.diarySizes[$1.id] ?? $1.size) + (preview.thumbnailSizes[$1.id] ?? 0)
        }
        try BackupStorage.requireSpace(bytes, at: resources.files.getStorageDirectory())
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let decoder = try await vaultWork { try BackupReader(url: url, password: password) }
        guard decoder.manifest == manifest else { throw BackupProblem.changed }
        let target = try writer()
        let stage = try RestoreStaging(files: resources.files)
        var committed = false
        defer { stage.close(committed: committed) }

        let total = manifest.entries.count
        for (index, entry) in manifest.entries.enumerated() {
            _ = try self.key()
            progress(.init(phase: .restoring, completed: index, total: total))
            let chosen = selected.contains(entry.id)
            if entry.isDiary {
                if let encrypted = try await decoder.readDiary(entry, storage: resources.diary,
                                                                key: chosen ? key : nil, copyID: copyID) {
                    let note = entry.diary(cipher: encrypted, folder: copyID == nil ? entry.folderID : nil)
                    if let copyID { note.id = copyID }
                    target.insert(note)
                }
            } else {
                let destination = chosen ? stage.destination() : nil
                let thumbnail = try await decoder.readMedia(entry, destination: destination, key: chosen ? key : nil)
                if let destination {
                    let item = try entry.media(path: destination.lastPathComponent, thumbnail: thumbnail,
                                               folder: copyID == nil ? entry.folderID : nil)
                    if let copyID {
                        item.id = copyID
                        item.fileName = BackupVersions.copyName(entry.name, ext: entry.ext)
                    }
                    target.insert(item)
                }
            }
        }
        let checked = try await decoder.finish()
        guard checked.fingerprint == preview.fingerprint else { throw BackupProblem.changed }
        let diaryIDs = Set(manifest.entries.filter { $0.isDiary && selected.contains($0.id) }.map { copyID ?? $0.id })
        if !diaryIDs.isEmpty {
            let storage = resources.diary
            let pending = try await vaultWork {
                try storage.recoveries(password: key).contains { diaryIDs.contains($0.id) }
            }
            guard !pending else { throw BackupProblem.pending }
        }
        let fresh = try availability(for: checked)
        if let current, fresh.versions[current.id] != current { throw BackupProblem.changed }
        guard fresh.existing == initial.existing, fresh.missingFolders == initial.missingFolders else {
            throw BackupProblem.changed
        }
        let existing = try writer()
        try ImportQuota.check(additional: count, in: existing)
        let needed = copyID == nil
            ? BackupFolderPlan.needed(in: manifest, selected: selected, all: selected == initial.eligible)
            : []
        let plan = try BackupFolderPlan(folders: needed, existing: existing.fetch(FetchDescriptor<VaultFolder>()))
        for model in target.insertedModelsArray {
            if let media = model as? MediaItem, let folder = media.folderID { media.folderID = plan.mapping[folder] }
            if let note = model as? SecretNote, let folder = note.folderID { note.folderID = plan.mapping[folder] }
        }
        for folder in plan.insertions { target.insert(folder) }
        _ = try self.key()
        try stage.publish()
        try save(target)
        committed = true
        didChange()
        progress(.init(phase: .restoring, completed: total, total: total))
        return selected.count
    }
}
