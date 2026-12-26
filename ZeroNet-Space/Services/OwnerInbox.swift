import Foundation
import SwiftData

nonisolated struct InboxItem: Identifiable, Sendable {
    let entry: ShareInbox.Entry
    let receipt: ShareEnvelope.Receipt?
    var imported = false
    var id: UUID { entry.id }
    var canImport: Bool { receipt != nil && !imported }
}

nonisolated struct InboxSnapshot: Sendable {
    let enabled: Bool
    let items: [InboxItem]
}

/// The receiving key stays in the host's private container, sealed with the
/// vault key. Disabling new submissions does not destroy pending attachments.
nonisolated struct OwnerInbox: Sendable {
    let inbox: ShareInbox
    let privateRoot: URL

    static func system() throws -> Self {
        try Self(inbox: .system(), privateRoot: .applicationSupportDirectory)
    }

    private var directory: URL { privateRoot.appendingPathComponent("ShareReceiver", isDirectory: true) }
    var secretFile: URL { directory.appendingPathComponent("receiver-v1.sealed") }

    private func privateKey(_ key: String) throws -> ShareEnvelope.PrivateKey {
        guard try ShareEnvelope.size(of: secretFile) <= 256 else { throw InboxFailure.invalid }
        let raw = try EncryptionService.shared.decrypt(encryptedData: Data(contentsOf: secretFile), password: key)
        return try ShareEnvelope.PrivateKey(rawRepresentation: raw)
    }

    @MainActor
    func setReceiving(_ enabled: Bool, library: OwnerLibrary) async throws {
        let key = try library.key()
        guard enabled else {
            try inbox.disable()
            return
        }
        let exists = FileManager.default.fileExists(atPath: secretFile.path)
        if !exists, try !inbox.entries().isEmpty { throw InboxFailure.invalid }
        let (publicKey, sealed) = try await vaultWork { () throws -> (Data, Data?) in
            if exists { return (try privateKey(key).publicKey.rawRepresentation, nil) }
            let receiver = ShareEnvelope.PrivateKey()
            return (receiver.publicKey.rawRepresentation,
                    try EncryptionService.shared.encrypt(data: receiver.rawRepresentation, password: key))
        }
        _ = try library.key()
        if let sealed {
            try ShareInbox.makeDirectory(directory)
            try sealed.write(to: secretFile, options: [.withoutOverwriting, .completeFileProtection])
        }
        try inbox.enable(publicKey)
    }

    @MainActor
    func snapshot(library: OwnerLibrary) async throws -> InboxSnapshot {
        let key = try library.key()
        let (enabled, pending) = try await vaultWork { () throws -> (Bool, [InboxItem]) in
            try inbox.removeAbandoned()
            let entries = try inbox.entries()
            let receiver = try inbox.receiver()
            if entries.isEmpty && receiver == nil { return (false, []) }
            let secret = try privateKey(key)
            if let receiver, receiver.publicKey != secret.publicKey.rawRepresentation { throw InboxFailure.changed }
            let items = try entries.map { entry -> InboxItem in
                try Task.checkCancellation()
                let receipt = try? ShareEnvelope.open(inbox.url(for: entry), id: entry.id, key: secret)
                return InboxItem(entry: entry, receipt: receipt)
            }
            return (receiver != nil, items.sorted {
                ($0.receipt?.sent ?? .distantPast) > ($1.receipt?.sent ?? .distantPast)
            })
        }
        let context = try library.writer()
        let present = try existing(pending.map(\.id), in: context)
        return InboxSnapshot(enabled: enabled, items: pending.map { item in
            var row = item
            row.imported = present.contains(item.id)
            return row
        })
    }

    @MainActor
    private func existing(_ ids: [UUID], in context: ModelContext) throws -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        let active = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { ids.contains($0.id) }))
        let deleted = try context.fetch(FetchDescriptor<VaultTrashItem>(predicate: #Predicate { ids.contains($0.id) }))
        return Set(active.map(\.id) + deleted.map(\.id))
    }

    @MainActor
    func discard(_ items: [InboxItem], library: OwnerLibrary) throws {
        for item in items {
            _ = try library.key()
            try inbox.remove(item.entry)
        }
    }

    /// Save the entire selection or leave it pending. Treat the submission ID
    /// as the media ID to prevent a duplicate import after an interrupted cleanup.
    @MainActor
    func accept(_ items: [InboxItem], library: OwnerLibrary, folder: UUID? = nil,
                progress: (Int) -> Void = { _ in },
                save: (ModelContext) throws -> Void = { try $0.save() }) async throws -> Int {
        let key = try library.key()
        let files = library.resources.files
        let ids = items.map(\.id)
        guard !items.isEmpty, items.count <= ShareInbox.queueLimit, Set(ids).count == ids.count,
              items.allSatisfy(\.canImport), files === FileStorageService.shared else { throw InboxFailure.changed }
        let check = try library.writer()
        try ImportQuota.check(additional: items.count, in: check)
        guard try existing(ids, in: check).isEmpty else { throw InboxFailure.changed }
        let sizes = items.compactMap { $0.receipt?.bytes }
        try BackupStorage.requireSpace(Int64(sizes.reduce(0, +) + (sizes.max() ?? 0)), at: .temporaryDirectory)
        let secret = try await vaultWork { try privateKey(key) }
        let staging = try RestoreStaging(files: files)
        var committed = false
        defer { staging.close(committed: committed) }
        var media = [MediaItem]()
        for item in items {
            _ = try library.key()
            guard let receipt = item.receipt, files === FileStorageService.shared else { throw InboxFailure.changed }
            let folder = MediaImportService.importSession.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let source = try await vaultWork {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.protectionKey: FileProtectionType.complete])
                let location = try inbox.url(for: item.entry)
                _ = try ShareEnvelope.open(location, id: item.id, key: secret, into: folder, expected: receipt)
                return folder.appendingPathComponent(receipt.name)
            }
            _ = try library.key()
            guard files === FileStorageService.shared else { throw CancellationError() }
            let record = try await MediaImportService.shared.importSharedFile(source, password: key)
            do {
                _ = try library.key()
                let destination = staging.destination()
                try FileManager.default.moveItem(at: files.getFileURL(for: record.encryptedPath), to: destination)
                record.encryptedPath = destination.lastPathComponent
                record.id = receipt.id
                media.append(record)
            } catch {
                try? files.deleteFile(path: record.encryptedPath)
                throw error
            }
            progress(media.count)
        }
        let writer = try library.writer()
        try ImportQuota.check(additional: media.count, in: writer)
        guard try existing(ids, in: writer).isEmpty,
              Set(try inbox.entries()).isSuperset(of: items.map(\.entry)),
              files === FileStorageService.shared else { throw InboxFailure.changed }
        if let folder { try VaultFolderStore(context: writer).prepareImport(media, to: folder) }
        try staging.publish()
        for record in media { writer.insert(record) }
        do { try save(writer) } catch { writer.rollback(); throw error }
        committed = true
        library.didChange()
        // A cleanup failure is recoverable. The next review marks these rows
        // as already imported, and allows removing the redundant envelopes.
        for item in items {
            do { try inbox.remove(item.entry) }
            catch { break }
        }
        return media.count
    }
}
