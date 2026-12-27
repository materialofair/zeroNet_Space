import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

/// Isolated synthetic library, with no dependency on the logged-in app or Keychain.
@MainActor
final class RecoveryFixture {
    let root: URL
    let store: ModelContainer
    let resources: VaultResources
    let password = UUID().uuidString
    var unlocked = true

    var library: OwnerLibrary {
        OwnerLibrary(container: store, resources: resources) { [weak self] in
            guard let self, self.unlocked else { throw CancellationError() }
            return self.password
        }
    }

    static var schema: Schema { Schema([VaultFolder.self, MediaItem.self, SecretNote.self, VaultTrashItem.self]) }

    init() throws {
        root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let schema = Self.schema
        store = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        resources = VaultResources(directory: root)
    }

    func clean() { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func media(_ type: MediaType = .photo, name: String = "Travel", data: Data = Data("demo-image".utf8),
               folder: UUID? = nil, stream: Bool = false) throws -> MediaItem {
        let path: String
        if stream {
            let original = root.appendingPathComponent(UUID().uuidString)
            try data.write(to: original)
            defer { try? FileManager.default.removeItem(at: original) }
            path = try resources.files.saveEncryptedFile(from: original, password: password)
        } else {
            path = try resources.files.saveEncrypted(data: EncryptionService.shared.encrypt(data: data, password: password))
        }
        let ext: [MediaType: String] = [.photo: ".jpg", .video: ".mov", .audio: ".wav", .document: ".pdf"]
        let item = MediaItem(fileName: name, fileExtension: ext[type]!, fileSize: Int64(data.count),
                             type: type, encryptedPath: path, thumbnailData: Data("test-thumb".utf8))
        item.folderID = folder
        store.mainContext.insert(item)
        try store.mainContext.save()
        return item
    }

    @discardableResult
    func note(legacy: Bool = false, folder: UUID? = nil) throws -> SecretNote {
        let note = SecretNote(title: legacy ? "Legacy" : "", content: legacy ? "Old text" : "",
                              isFavorite: true, tags: ["journal"])
        note.folderID = folder
        if !legacy {
            let picture = DiaryDocument.Photo(jpeg: Data([2, 5, 8]), width: 5, height: 9)
            let doc = DiaryDocument(id: note.id, title: "Fictional itinerary",
                                    runs: [.init(text: "Sea", bold: true), .init(photo: picture)],
                                    entryDate: note.createdAt, updatedAt: note.modifiedAt)
            note.encryptedDiary = try resources.diary.encrypt(doc, password: password)
        }
        store.mainContext.insert(note)
        try store.mainContext.save()
        return note
    }
}

@MainActor
final class VaultRecoveryTests: XCTestCase {
    func testAllLibrariesDisappearAndReturnWithOriginalIdentifiersAndEditableDiaries() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let library = fixture.library
        let media = try MediaType.allCases.map { try fixture.media($0, stream: $0 != .photo) }
        let notes = try [fixture.note(), fixture.note(legacy: true)]
        let paths = Set(media.map(\.encryptedPath))
        let ids = Set(media.map(\.id) + notes.map(\.id))
        let old = try notes.map { try DiarySource($0).read(using: fixture.resources.diary, key: fixture.password) }
        try await library.moveToTrash(ids)
        let reader = try library.writer()
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<MediaItem>()), 0)
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<SecretNote>()), 0)
        XCTAssertEqual(try ImportQuota(in: reader).inTrash, 4)
        XCTAssertEqual(try ImportQuota(in: reader).used, 4)
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<VaultTrashItem>()), ids.count)
        for row in try reader.fetch(FetchDescriptor<VaultTrashItem>()) {
            XCTAssertNil(row.payload.range(of: Data("test-thumb".utf8)))
            XCTAssertNil(row.payload.range(of: Data("Fictional itinerary".utf8)))
            let title = try await library.trashTitle(row)
            XCTAssertFalse(title.isEmpty)
        }
        try await library.restoreTrash(ids)
        let restored = try library.writer()
        let entries = try restored.fetch(FetchDescriptor<SecretNote>())
        let files = try restored.fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(Set(files.map(\.id) + entries.map(\.id)), ids)
        XCTAssertEqual(Set(files.map(\.encryptedPath)), paths)
        for file in files {
            let bytes = try XCTUnwrap(file.thumbnailData)
            XCTAssertTrue(file.thumbnailProtected && VaultThumbnail.isSealed(bytes))
            XCTAssertEqual(try VaultThumbnail.open(bytes, key: fixture.password), Data("test-thumb".utf8))
        }
        XCTAssertEqual(try restored.fetchCount(FetchDescriptor<VaultTrashItem>()), 0)
        XCTAssertEqual(try ImportQuota(in: restored).used, 4)
        for note in entries {
            XCTAssertTrue(note.isFavorite)
            XCTAssertEqual(note.tags, ["journal"])
            XCTAssertTrue(note.title.isEmpty && note.content.isEmpty)
            let doc = try DiarySource(note).read(using: fixture.resources.diary, key: fixture.password)
            let original = try XCTUnwrap(old.first { $0.id == doc.id })
            XCTAssertEqual(doc.runs, original.runs)
            XCTAssertEqual(doc.title, original.title)
        }
    }

    func testRestoreFallsBackToRootOnlyWhenOriginalFolderIsGone() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let photo = VaultFolder(name: "Tour", parentID: nil, module: .photo)
        let journal = VaultFolder(name: "Tour", parentID: nil, module: .note)
        let context = fixture.store.mainContext
        context.insert(photo)
        context.insert(journal)
        let folder = journal.id
        let ids = try Set([fixture.media(folder: photo.id).id, fixture.note(folder: journal.id).id])
        try await fixture.library.moveToTrash(ids)
        context.delete(photo)
        try context.save()
        try await fixture.library.restoreTrash(ids)
        let reader = try fixture.library.writer()
        XCTAssertNil(try reader.fetch(FetchDescriptor<MediaItem>()).first?.folderID)
        XCTAssertEqual(try reader.fetch(FetchDescriptor<SecretNote>()).first?.folderID, folder)
    }

    func testFailedCommitAndRevokedSessionPreserveOriginal() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let media = try fixture.media()
        let library = fixture.library
        do {
            try await library.moveToTrash([media.id]) { _ in throw CocoaError(.fileWriteOutOfSpace) }
            XCTFail("Failed save must be surfaced")
        } catch {}
        fixture.unlocked = false
        do { try await library.moveToTrash([media.id]); XCTFail("Locked") } catch {}
        XCTAssertThrowsError(try library.purgeTrash([media.id]))
        let reader = ModelContext(fixture.store)
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<MediaItem>()), 1)
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<VaultTrashItem>()), 0)
        XCTAssertTrue(fixture.resources.files.fileExists(path: media.encryptedPath))
    }

    func testOneMissingPayloadBlocksWholeRestoreAndPurgeDoesNotDeleteOtherMedia() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let kept = try fixture.media(name: "keep")
        let item = try fixture.media(name: "gone")
        let path = item.encryptedPath
        let ids = try Set([item.id, fixture.note().id])
        try await fixture.library.moveToTrash(ids)
        try fixture.resources.files.deleteFile(path: path)
        do { try await fixture.library.restoreTrash(ids); XCTFail("Missing original") } catch {}
        let reader = try fixture.library.writer()
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<SecretNote>()), 0)
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<VaultTrashItem>()), 2)
        try fixture.library.purgeTrash(ids)
        XCTAssertTrue(fixture.resources.files.fileExists(path: kept.encryptedPath))
        XCTAssertEqual(try fixture.library.writer().fetchCount(FetchDescriptor<VaultTrashItem>()), 0)
    }

    func testThirtyDaysAndPermanentRemovalReleaseSpace() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let now = Date(timeIntervalSinceReferenceDate: 780_000_000)
        let item = try fixture.media()
        let id = item.id, path = item.encryptedPath
        try await fixture.library.moveToTrash([id], now: now)
        try fixture.library.collectExpiredTrash(now: now.addingTimeInterval(VaultTrashItem.lifetime - 1))
        XCTAssertTrue(fixture.resources.files.fileExists(path: path))
        let cutoff = now.addingTimeInterval(VaultTrashItem.lifetime)
        do { try await fixture.library.restoreTrash([id], now: cutoff); XCTFail("Expired") } catch {}
        try fixture.library.collectExpiredTrash(now: cutoff)
        XCTAssertFalse(fixture.resources.files.fileExists(path: path))
        XCTAssertEqual(try ImportQuota(in: fixture.library.writer()).used, 0)
    }
}

extension VaultRecoveryTests {
    func testDiskUpgradeFromOwner15ThenTrashReopenAndRestore() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Library.store")
        let password = UUID().uuidString
        let resources = VaultResources(directory: root)
        let id = UUID(), noteID = UUID(), folderID = UUID()
        let doc = DiaryDocument(id: noteID, title: "1.5 sample", runs: [.init(text: "First Day")], updatedAt: Date())
        let bytes = Data("Original bytes".utf8)
        let cipher = try resources.diary.encrypt(doc, password: password)
        let file = try resources.files.saveEncrypted(data: EncryptionService.shared.encrypt(data: bytes, password: password))
        func open(_ schema: Schema) throws -> ModelContainer {
            try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
        }
        try autoreleasepool {
            let store = try open(Schema([Version15.MediaItem.self, SecretNote.self, VaultFolder.self]))
            let context = store.mainContext
            let folder = VaultFolder(name: "Old folder", parentID: nil, module: .photo)
            folder.id = folderID
            context.insert(folder)
            let item = Version15.MediaItem(id: id, size: bytes.count, path: file)
            item.folderID = folderID
            context.insert(item)
            let note = SecretNote(title: "", content: "")
            note.id = noteID
            note.encryptedDiary = cipher
            context.insert(note)
            try context.save()
        }
        let ids: Set<UUID> = [id, noteID]
        do {
            let store = try open(RecoveryFixture.schema)
            let library = OwnerLibrary(container: store, resources: resources) { password }
            XCTAssertEqual(try store.mainContext.fetch(FetchDescriptor<SecretNote>()).first?.encryptedDiary, cipher)
            XCTAssertEqual(try store.mainContext.fetch(FetchDescriptor<MediaItem>()).first?.folderID, folderID)
            try await VaultThumbnail.migrate(in: store, key: password) { true }
            let migrated = try XCTUnwrap(library.writer().fetch(FetchDescriptor<MediaItem>()).first)
            XCTAssertTrue(migrated.thumbnailProtected)
            XCTAssertEqual(try VaultThumbnail.open(XCTUnwrap(migrated.thumbnailData), key: password), Data("Preview".utf8))
            try await library.moveToTrash(ids)
        }
        do {
            let store = try open(RecoveryFixture.schema)
            let library = OwnerLibrary(container: store, resources: resources) { password }
            XCTAssertEqual(try store.mainContext.fetchCount(FetchDescriptor<VaultTrashItem>()), 2)
            try await library.restoreTrash(ids)
        }
        let reopened = try open(RecoveryFixture.schema)
        let item = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<MediaItem>()).first)
        XCTAssertEqual(item.folderID, folderID)
        XCTAssertTrue(item.thumbnailProtected)
        XCTAssertEqual(try VaultThumbnail.open(XCTUnwrap(item.thumbnailData), key: password), Data("Preview".utf8))
        XCTAssertEqual(try EncryptionService.shared.readForSearch(resources.files.getFileURL(for: item.encryptedPath),
                                                                  password: password, limit: 100), bytes)
        let note = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<SecretNote>()).first)
        XCTAssertEqual(try DiarySource(note).read(using: resources.diary, key: password), doc)
    }

    func testLockedAndGuestCannotObtainOwnerHandle() throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let auth = AuthenticationViewModel()
        let mode = GuestModeManager.shared.currentMode
        defer { GuestModeManager.shared.setAuthenticationMode(mode) }
        XCTAssertThrowsError(try OwnerLibrary(context: fixture.store.mainContext, auth: auth))
        GuestModeManager.shared.setAuthenticationMode(.guest)
        auth.isAuthenticated = true
        XCTAssertThrowsError(try OwnerLibrary(context: fixture.store.mainContext, auth: auth))
    }

    func testInvalidSelectionAndConflictingLiveIDCannotRemoveAValidItem() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let media = try fixture.media()
        let id = media.id, path = media.encryptedPath
        do { try await fixture.library.moveToTrash([id, UUID()]); XCTFail("Unknown item") } catch {}
        XCTAssertEqual(try fixture.library.writer().fetchCount(FetchDescriptor<VaultTrashItem>()), 0)
        try await fixture.library.moveToTrash([id])
        let copy = MediaItem(id: id, fileName: "Different", fileExtension: ".png", fileSize: 10,
                             type: .photo, encryptedPath: path)
        fixture.store.mainContext.insert(copy)
        try fixture.store.mainContext.save()
        do { try await fixture.library.restoreTrash([id]); XCTFail("Existing identifier") } catch {}
        XCTAssertThrowsError(try fixture.library.purgeTrash([id]))
        XCTAssertTrue(fixture.resources.files.fileExists(path: path))
    }
}

// Frozen 1.5 media entity, before the thumbnail migration flag and owner trash.
private enum Version15 {
    @Model final class MediaItem {
        var id: UUID
        var folderID: UUID?
        var fileName: String
        var fileExtension: String
        var fileSize: Int64
        var typeRawValue: String
        var encryptedPath: String
        var thumbnailData: Data?
        var createdAt: Date
        var modifiedAt: Date
        var width: Int?
        var height: Int?
        var duration: Double?

        init(id: UUID, size: Int, path: String) {
            self.id = id
            fileName = "Sample"
            fileExtension = ".png"
            fileSize = Int64(size)
            typeRawValue = "photo"
            encryptedPath = path
            thumbnailData = Data("Preview".utf8)
            let date = Date()
            createdAt = date
            modifiedAt = date
        }
    }
}

extension VaultRecoveryTests {
    func testThumbnailsResumeInBatchesWithoutTouchingOriginalsOrSavingAfterLock() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let context = fixture.store.mainContext
        let raw = Data("clear legacy preview".utf8)
        for i in 0..<16 {
            let item = MediaItem(fileName: String(i), fileExtension: ".png", fileSize: 20, type: .photo,
                                 encryptedPath: String(i), thumbnailData: raw)
            context.insert(item)
        }
        try context.save()
        let before = try fixture.library.inventory().manifest.entries
        var authorizations = 0
        try await VaultThumbnail.migrate(in: fixture.store, key: fixture.password) {
            authorizations += 1
            return authorizations == 1
        }
        let unchanged = try fixture.library.writer().fetch(FetchDescriptor<MediaItem>())
        XCTAssertTrue(unchanged.allSatisfy { $0.thumbnailData == raw && !$0.thumbnailProtected })
        try await VaultThumbnail.migrate(in: fixture.store, key: fixture.password) { true }
        let updated = try fixture.library.writer().fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(updated.count, 16)
        for item in updated {
            let data = try XCTUnwrap(item.thumbnailData)
            XCTAssertTrue(item.thumbnailProtected && VaultThumbnail.isSealed(data))
            XCTAssertNotEqual(data, raw)
            XCTAssertEqual(try VaultThumbnail.open(data, key: fixture.password), raw)
        }
        XCTAssertEqual(try fixture.library.inventory().manifest.entries, before)
        try await VaultThumbnail.migrate(in: fixture.store, key: fixture.password) { true }
        let again = try fixture.library.writer().fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(Set(updated.compactMap(\.thumbnailData)), Set(again.compactMap(\.thumbnailData)))
    }

    func testTrashRemovesOnlyDeletedEntriesFromEncryptedTextIndexAndKeepsNewerDraft() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let note = try fixture.note()
        let retained = try fixture.media().id
        let diary = fixture.resources.diary
        var draft = try DiarySource(note).read(using: diary, key: fixture.password)
        let id = note.id
        draft.title = "Unsaved changes"
        try diary.writeRecovery(diary.encrypt(draft, password: fixture.password), id: draft.recoveryID)
        let worker = fixture.resources.lookup
        let entries = [id, retained].map {
            LookupEntry(id: $0, kind: .diary, stamp: "1", name: "Sample", pages: [.init(page: nil, text: "Receipt")])
        }
        try await worker.save(.init(entries: entries, paused: true), password: fixture.password)
        try await fixture.library.moveToTrash([id])
        let index = try await worker.restore(password: fixture.password)
        XCTAssertEqual(index?.entries.map(\.id), [retained])
        XCTAssertEqual(index?.paused, true)
        XCTAssertEqual(try diary.recoveries(password: fixture.password), [draft])
        try await fixture.library.restoreTrash([id])
        XCTAssertEqual(try diary.recoveries(password: fixture.password), [draft])
    }

    func testStorageAndOverviewCountActiveDiaryAndReservedTrashOnlyOnce() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let library = fixture.library
        let item = try fixture.media()
        let mediaID = item.id
        let note = try fixture.note()
        let bytes = item.fileSize + Int64(try XCTUnwrap(note.encryptedDiary).count)
        let overview = try LibraryCounts(context: library.writer())
        XCTAssertEqual(overview.total, 2)
        XCTAssertEqual(overview.counts["photo"], 1)
        XCTAssertEqual(overview.counts["note"], 1)
        let used = await StorageService.shared.calculateTotalStorageUsed(modelContext: try library.writer())
        XCTAssertEqual(used, bytes)
        try await library.moveToTrash([mediaID])
        let after = await StorageService.shared.calculateTotalStorageUsed(modelContext: try library.writer())
        XCTAssertEqual(after, bytes)
        XCTAssertEqual(try LibraryCounts(context: library.writer()).total, 1)
        try library.purgeTrash([mediaID])
        let purged = await StorageService.shared.calculateTotalStorageUsed(modelContext: try library.writer())
        XCTAssertLessThan(purged, after)
    }

    func testFileDeletionNeverRecursesThroughADirectory() throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let storage = fixture.resources.files
        let folder = storage.getStorageDirectory().appendingPathComponent("not-a-file.enc", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sentinel = folder.appendingPathComponent("unrelated")
        try Data([1]).write(to: sentinel)
        XCTAssertThrowsError(try storage.deleteFile(path: folder.lastPathComponent))
        XCTAssertEqual(try Data(contentsOf: sentinel), Data([1]))
    }
}
