import Foundation
import SwiftData

/// The prefix distinguishes sealed previews from 1.5 JPEGs during migration.
/// The database flag only accelerates the query for remaining work.
nonisolated enum VaultThumbnail {
    private static let prefix = Data([0x53, 0x50, 0x54, 0x01])

    static func isSealed(_ data: Data) -> Bool { data.starts(with: prefix) }

    static func seal(_ bytes: Data, key: String) throws -> Data {
        guard !bytes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return prefix + (try EncryptionService.shared.encrypt(data: bytes, password: key))
    }

    static func open(_ data: Data, key: String) throws -> Data {
        guard !key.isEmpty else { throw EncryptionError.invalidPassword }
        if !isSealed(data) { return data }
        return try EncryptionService.shared.decrypt(encryptedData: Data(data.dropFirst(prefix.count)), password: key)
    }

    static func rewrap(_ data: Data, from old: String, to new: String) throws -> Data {
        try seal(open(data, key: old), key: new)
    }

    @MainActor
    static func migrate(in context: ModelContext, auth: AuthenticationViewModel) async throws {
        let generation = auth.presentationGeneration
        let container = context.container
        guard let key = auth.sessionPassword else { return }
        try await migrate(in: container, key: key) {
            auth.canPresentSensitiveResult(generation) && auth.sessionPassword == key &&
            GuestModeManager.shared.hasLibraryAccess && GuestWorkspace.permits(container)
        }
    }

    /// Batches are independent. Cancellation, lock, a concurrent delete or an
    /// interrupted save leaves any uncommitted legacy data available next time.
    @MainActor
    static func migrate(in container: ModelContainer, key: String, authorized: () -> Bool) async throws {
        var pending = FetchDescriptor<MediaItem>(predicate: #Predicate { !$0.thumbnailProtected && $0.thumbnailData != nil })
        pending.fetchLimit = 12
        while authorized() {
            try Task.checkCancellation()
            let reader = ModelContext(container)
            let rows = try reader.fetch(pending)
            guard !rows.isEmpty else { return }
            let originals = rows.compactMap { row -> (UUID, Data)? in
                guard let data = row.thumbnailData else { return nil }
                return (row.id, data)
            }
            guard !originals.isEmpty else { return }
            let protected = try await vaultWork {
                var result = [UUID: Data]()
                for (id, data) in originals {
                    try Task.checkCancellation()
                    if !data.isEmpty { result[id] = isSealed(data) ? data : try seal(data, key: key) }
                }
                return result
            }
            try Task.checkCancellation()
            guard authorized() else { return }
            let writer = ModelContext(container)
            writer.autosaveEnabled = false
            for (id, data) in originals {
                var query = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
                query.fetchLimit = 1
                guard let row = try writer.fetch(query).first, !row.thumbnailProtected,
                      row.thumbnailData == data else { continue }
                row.thumbnailData = protected[id]
                row.thumbnailProtected = true
            }
            if writer.hasChanges { try writer.save() }
            await Task.yield()
        }
    }
}
