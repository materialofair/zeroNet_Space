import Foundation
import SwiftData

/// Owner-only tombstones keep removed records out of every live SwiftData query.
/// Only the fields needed to collect expired files remain outside the sealed snapshot.
@Model
final class VaultTrashItem {
    var id: UUID
    var deletedAt: Date
    var encryptedPath: String?
    var byteCount: Int64
    var purging: Bool = false
    @Attribute(.externalStorage) var payload: Data

    init(id: UUID, deletedAt: Date, path: String?, byteCount: Int64, payload: Data) {
        self.id = id
        self.deletedAt = deletedAt
        encryptedPath = path
        self.byteCount = byteCount
        self.payload = payload
    }

    static let lifetime: TimeInterval = 30 * 24 * 60 * 60
    var expiresAt: Date { deletedAt.addingTimeInterval(Self.lifetime) }
}

/// Portable metadata. File paths, workspace credentials and local encryption keys
/// never enter a backup. Diary titles and rich content travel in the diary body.
nonisolated struct VaultEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: String
    private(set) var folderID: UUID?
    let createdAt: Date
    let modifiedAt: Date
    let name: String
    let ext: String
    let size: Int64
    let width: Int?
    let height: Int?
    let duration: Double?
    private(set) var pinned: Bool
    private(set) var tags: [String]

    /// A portable selection keeps stable IDs for duplicate detection, without
    /// disclosing local organization or memberships to the receiving vault.
    var sharedCopy: Self {
        var copy = self
        copy.folderID = nil
        copy.pinned = false
        copy.tags = []
        return copy
    }

    var isDiary: Bool { kind == "note" }
    var filename: String { isLivePhoto ? name : name + ext }

    @MainActor init(_ item: MediaItem) {
        id = item.id
        kind = item.type.rawValue
        folderID = item.folderID
        createdAt = item.createdAt
        modifiedAt = item.modifiedAt
        name = item.fileName
        ext = item.fileExtension
        size = item.fileSize
        width = item.width
        height = item.height
        duration = item.duration
        pinned = false
        tags = []
    }

    @MainActor init(_ note: SecretNote) {
        id = note.id
        kind = FolderModule.note.rawValue
        folderID = note.folderID
        createdAt = note.createdAt
        modifiedAt = note.modifiedAt
        name = ""
        ext = ""
        size = 0
        width = nil
        height = nil
        duration = nil
        pinned = note.isFavorite
        tags = note.tags
    }

    @MainActor func media(path: String, thumbnail: Data?, folder: UUID?) throws -> MediaItem {
        guard let type = MediaType(rawValue: kind), size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let item = MediaItem(id: id, fileName: name, fileExtension: ext, fileSize: size, type: type,
                             encryptedPath: path, thumbnailData: thumbnail, createdAt: createdAt,
                             modifiedAt: modifiedAt, width: width, height: height, duration: duration)
        item.folderID = folder
        return item
    }

    @MainActor func diary(cipher: Data, folder: UUID?) -> SecretNote {
        let note = SecretNote(title: "", content: "", isFavorite: pinned, tags: tags)
        note.id = id
        note.createdAt = createdAt
        note.modifiedAt = modifiedAt
        note.folderID = folder
        note.encryptedDiary = cipher
        return note
    }
}

nonisolated struct DiarySource: Sendable {
    let id: UUID
    let cipher: Data?
    let legacy: DiaryDocument?

    @MainActor init(_ note: SecretNote) {
        id = note.id
        cipher = note.encryptedDiary
        legacy = cipher == nil ? .legacy(id: note.id, title: note.title, content: note.content,
                                        date: note.modifiedAt) : nil
    }

    func read(using storage: DiaryStorage, key: String) throws -> DiaryDocument {
        if let legacy { return legacy }
        guard let cipher else { throw CocoaError(.fileReadCorruptFile) }
        let doc = try storage.decrypt(cipher, password: key)
        guard doc.id == id else { throw CocoaError(.fileReadCorruptFile) }
        return doc
    }
}
