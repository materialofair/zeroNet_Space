import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class VaultFolderStoreTests: XCTestCase {
    private func makeContainer(url: URL? = nil) throws -> ModelContainer {
        let schema = Schema([MediaItem.self, SecretNote.self, VaultFolder.self])
        let configuration = url.map { ModelConfiguration(schema: schema, url: $0) }
            ?? ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func media(_ type: MediaType, ext: String = ".dat") -> MediaItem {
        MediaItem(fileName: "fixture", fileExtension: ext, fileSize: 123, type: type, encryptedPath: "cipher.bin")
    }

    func testLargeMixedBatchRestoresExactMembershipAfterReopeningDiskStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("batch.store")
        let expected = try autoreleasepool { () -> [UUID: UUID?] in
            let container = try makeContainer(url: url)
            let context = container.mainContext
            context.autosaveEnabled = false
            let store = VaultFolderStore(context: context, hasAccess: { true })
            let source = try store.create(name: "2026", parentID: nil, module: .video)
            let child = try store.create(name: "July", parentID: source.id, module: .video)
            let target = try store.create(name: "Highlights", parentID: nil, module: .video)
            // Many origins, a mixture of loose items and items already at the target.
            var locations: [UUID?] = [source.id, child.id]
            for index in 2..<1_024 {
                let folder = VaultFolder(name: "Trip \(index)", parentID: child.id, module: .video)
                context.insert(folder)
                locations.append(folder.id)
            }
            locations += Array(repeating: nil, count: 101)
            locations += Array(repeating: target.id, count: 375)
            let videos = locations.map { location in
                let item = media(.video, ext: ".mp4")
                item.folderID = location
                context.insert(item)
                return item
            }
            try context.save()
            let original = Dictionary(uniqueKeysWithValues: videos.map { ($0.id, $0.folderID) })
            let receipt = try store.move(media: videos, notes: [], module: .video, to: target.id)
            XCTAssertEqual(receipt.count, 1_125)
            XCTAssertTrue(videos.allSatisfy { $0.folderID == target.id })
            try store.undo(receipt)
            return original
        }
        let reopened = try makeContainer(url: url)
        let saved = try reopened.mainContext.fetch(FetchDescriptor<MediaItem>())
        let actual = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0.folderID) })
        XCTAssertEqual(actual.count, 1_500)
        XCTAssertTrue(expected == actual, "An item was restored to a different folder")
    }

    func testUndoRestoresMixedOriginsAndLeavesExistingDestinationMembersAlone() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = VaultFolderStore(context: context, hasAccess: { true })
        let source = try store.create(name: "Original", parentID: nil, module: .photo)
        let target = try store.create(name: "Selected", parentID: nil, module: .photo)
        let a = media(.photo), b = media(.photo), unchanged = media(.photo)
        b.folderID = source.id
        unchanged.folderID = target.id
        for item in [a, b, unchanged] { context.insert(item) }
        try context.save()
        let receipt = try store.move(media: [a, b, unchanged], notes: [], module: .photo, to: target.id)
        XCTAssertEqual(receipt.count, 2)
        XCTAssertTrue([a, b, unchanged].allSatisfy { $0.folderID == target.id })
        try store.undo(receipt)
        XCTAssertNil(a.folderID)
        XCTAssertEqual(b.folderID, source.id)
        XCTAssertEqual(unchanged.folderID, target.id)
        XCTAssertThrowsError(try store.undo(receipt))
        let reopened = try ModelContext(container).fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(reopened.filter { $0.folderID == nil }.map(\.id), [a.id])
        XCTAssertEqual(reopened.filter { $0.folderID == source.id }.map(\.id), [b.id])
    }

    func testUndoNeverPartiallyWritesIfARecordMovedOrItsOriginalFolderDisappeared() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = VaultFolderStore(context: context, hasAccess: { true })
        let a = media(.video), b = media(.video)
        context.insert(a)
        context.insert(b)
        let first = try store.create(name: "First", parentID: nil, module: .video)
        let second = try store.create(name: "Second", parentID: nil, module: .video)
        a.folderID = first.id
        let receipt = try store.move(media: [a, b], notes: [], module: .video, to: second.id)
        try store.move(media: [a], notes: [], module: .video, to: nil)
        XCTAssertThrowsError(try store.undo(receipt))
        XCTAssertNil(a.folderID)
        XCTAssertEqual(b.folderID, second.id)
        try store.move(media: [a], notes: [], module: .video, to: second.id)
        try store.delete(first)
        XCTAssertThrowsError(try store.undo(receipt))
        XCTAssertTrue([a, b].allSatisfy { $0.folderID == second.id })
    }

    func testUndoRejectsAmbiguousOriginalFoldersBeforeRestoringAnyItem() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = VaultFolderStore(context: context, hasAccess: { true })
        let source = try store.create(name: "Original", parentID: nil, module: .photo)
        let target = try store.create(name: "Target", parentID: nil, module: .photo)
        let filed = media(.photo), loose = media(.photo)
        filed.folderID = source.id
        context.insert(filed)
        context.insert(loose)
        try context.save()
        let receipt = try store.move(media: [filed, loose], notes: [], module: .photo, to: target.id)

        // SwiftData does not impose a uniqueness constraint on these identifiers.
        let duplicate = VaultFolder(name: "Other", parentID: nil, module: .photo)
        duplicate.id = source.id
        context.insert(duplicate)
        try context.save()
        XCTAssertThrowsError(try store.undo(receipt))
        XCTAssertThrowsError(try store.move(media: [loose], notes: [], module: .photo, to: source.id))
        let reopened = try ModelContext(container).fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(reopened.count, 2)
        XCTAssertTrue(reopened.allSatisfy { $0.folderID == target.id })
    }

    func testMissingAndDuplicatedItemCannotCancelEachOtherOutDuringUndo() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = VaultFolderStore(context: context, hasAccess: { true })
        let destination = try store.create(name: "Videos", parentID: nil, module: .video)
        let first = media(.video), removed = media(.video)
        context.insert(first)
        context.insert(removed)
        let receipt = try store.move(media: [first, removed], notes: [], module: .video, to: destination.id)

        context.delete(removed)
        let duplicate = media(.video)
        duplicate.id = first.id
        duplicate.folderID = destination.id
        context.insert(duplicate)
        try context.save()
        XCTAssertThrowsError(try store.undo(receipt))
        let reopened = try ModelContext(container).fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(reopened.count, 2)
        XCTAssertTrue(reopened.allSatisfy { $0.folderID == destination.id })
    }

    func testDiaryUndoChecksRightsAndOriginalContainer() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = VaultFolderStore(context: context, hasAccess: { true })
        let parent = try store.create(name: "Archive", parentID: nil, module: .note)
        let note = SecretNote()
        note.folderID = parent.id
        let bytes = Data([2, 4, 6, 8])
        note.encryptedDiary = bytes
        context.insert(note)
        let receipt = try store.move(media: [], notes: [note], module: .note, to: nil)
        let foreign = try makeContainer()
        XCTAssertThrowsError(try VaultFolderStore(context: foreign.mainContext, hasAccess: { true }).undo(receipt))
        XCTAssertThrowsError(try VaultFolderStore(context: context, hasAccess: { false }).undo(receipt))
        XCTAssertNil(note.folderID)
        try store.undo(receipt)
        XCTAssertEqual(note.folderID, parent.id)
        XCTAssertEqual(note.encryptedDiary, bytes)
    }

    func testNamesAndDestinationValidationLeaveHierarchyIntact() throws {
        let container = try makeContainer()
        let store = VaultFolderStore(context: container.mainContext, hasAccess: { true })
        let root = try store.create(name: "  Travel\n", parentID: nil, module: .photo)
        let child = try store.create(name: "Summer", parentID: root.id, module: .photo)
        let leaf = try store.create(name: "Paris", parentID: child.id, module: .photo)
        let other = try store.create(name: "Summer", parentID: nil, module: .photo)
        let video = try store.create(name: "Travel", parentID: nil, module: .video)

        XCTAssertEqual(root.name, "Travel")
        XCTAssertThrowsError(try store.create(name: "   \n", parentID: nil, module: .photo))
        XCTAssertThrowsError(try store.create(name: "travel", parentID: nil, module: .photo))
        XCTAssertThrowsError(try store.create(name: "Trip", parentID: video.id, module: .photo))
        XCTAssertThrowsError(try store.create(name: "Trip", parentID: UUID(), module: .photo))
        XCTAssertThrowsError(try store.rename(other, to: "Travel"))
        XCTAssertThrowsError(try store.move(root, to: root.id))
        XCTAssertThrowsError(try store.move(root, to: leaf.id))
        XCTAssertThrowsError(try store.move(child, to: nil))
        XCTAssertThrowsError(try store.move(child, to: video.id))
        XCTAssertNil(root.parentID)
        XCTAssertEqual(child.parentID, root.id)

        try store.rename(child, to: "Winter")
        try store.move(child, to: nil)
        try store.move(other, to: child.id)
        let read = ModelContext(container)
        let saved = try read.fetch(FetchDescriptor<VaultFolder>())
        XCTAssertEqual(saved.count, 5)
        XCTAssertNil(saved.first { $0.id == child.id }?.parentID)
        XCTAssertEqual(saved.first { $0.id == child.id }?.name, "Winter")
        XCTAssertEqual(saved.first { $0.id == leaf.id }?.parentID, child.id)
        XCTAssertEqual(saved.first { $0.id == other.id }?.parentID, child.id)
    }

    func testMovingItemsInEveryModuleAndRemovingMembershipPreservesPayloads() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = VaultFolderStore(context: context, hasAccess: { true })
        for type in MediaType.allCases {
            let module = try XCTUnwrap(FolderModule(rawValue: type.rawValue))
            let a = try store.create(name: "A", parentID: nil, module: module)
            let b = try store.create(name: "B", parentID: nil, module: module)
            let items = [media(type), media(type)]
            items.forEach(context.insert)
            try context.save()
            try store.move(media: items, notes: [], module: module, to: a.id)
            XCTAssertTrue(items.allSatisfy { $0.folderID == a.id })
            try store.move(media: items, notes: [], module: module, to: b.id)
            XCTAssertTrue(items.allSatisfy { $0.folderID == b.id })
            try store.move(media: items, notes: [], module: module, to: nil)
            XCTAssertTrue(items.allSatisfy { $0.folderID == nil && $0.encryptedPath == "cipher.bin" })
        }
        let folder = try store.create(name: "Notes", parentID: nil, module: .note)
        let note = SecretNote()
        let ciphertext = Data([0, 1, 2, 3])
        note.encryptedDiary = ciphertext
        context.insert(note)
        try context.save()
        try store.move(media: [], notes: [note], module: .note, to: folder.id)
        XCTAssertEqual(note.folderID, folder.id)
        try store.delete(folder)
        XCTAssertNil(note.folderID)
        XCTAssertEqual(note.encryptedDiary, ciphertext)
    }

    func testInvalidBatchOrRevokedAccessCannotPartiallyMoveItems() throws {
        let container = try makeContainer()
        let context = container.mainContext
        final class Access { var allowed = true }
        let access = Access()
        let store = VaultFolderStore(context: context, hasAccess: { access.allowed })
        let folder = try store.create(name: "One", parentID: nil, module: .photo)
        let photo = media(.photo), video = media(.video)
        let note = SecretNote()
        context.insert(photo); context.insert(video); context.insert(note)
        try context.save()
        XCTAssertThrowsError(try store.move(media: [photo, video], notes: [], module: .photo, to: folder.id))
        XCTAssertThrowsError(try store.move(media: [photo], notes: [note], module: .photo, to: folder.id))
        XCTAssertThrowsError(try store.move(media: [photo], notes: [], module: .photo, to: UUID()))
        XCTAssertThrowsError(try store.move(media: [media(.photo)], notes: [], module: .photo, to: folder.id))
        access.allowed = false
        XCTAssertThrowsError(try store.create(name: "New", parentID: nil, module: .photo))
        XCTAssertThrowsError(try store.rename(folder, to: "Two"))
        XCTAssertThrowsError(try store.move(folder, to: nil))
        XCTAssertThrowsError(try store.delete(folder))
        XCTAssertThrowsError(try store.move(media: [photo], notes: [], module: .photo, to: folder.id))
        XCTAssertThrowsError(try store.prepareImport([photo], to: folder.id))
        XCTAssertNil(photo.folderID)
        XCTAssertNil(note.folderID)
        XCTAssertEqual(folder.name, "One")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VaultFolder>()), 1)
    }

    func testDeleteLiftsImmediateChildrenAndItemsWithoutDroppingDescendants() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = VaultFolderStore(context: context, hasAccess: { true })
        let root = try store.create(name: "A", parentID: nil, module: .audio)
        let a = try store.create(name: "B", parentID: root.id, module: .audio)
        let b = try store.create(name: "C", parentID: a.id, module: .audio)
        let c = try store.create(name: "D", parentID: b.id, module: .audio)
        let collision = try store.create(name: "C", parentID: root.id, module: .audio)
        let file = media(.document, ext: ".m4a")
        context.insert(file)
        try context.save()
        try store.move(media: [file], notes: [], module: .audio, to: a.id)
        XCTAssertThrowsError(try store.delete(a))
        XCTAssertEqual(file.folderID, a.id)
        XCTAssertEqual(b.parentID, a.id)
        try store.rename(collision, to: "Other")
        try store.delete(a)
        XCTAssertEqual(b.parentID, root.id)
        XCTAssertEqual(c.parentID, b.id)
        XCTAssertEqual(file.folderID, root.id)
        try store.delete(root)
        XCTAssertNil(b.parentID)
        XCTAssertNil(file.folderID)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<MediaItem>()), 1)
    }

    func testMovingAnOpenDiaryKeepsTheNewFolderWhenTheEditorSaves() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = VaultFolderStore(context: context, hasAccess: { true })
        let from = try store.create(name: "From", parentID: nil, module: .note)
        let to = try store.create(name: "To", parentID: nil, module: .note)
        let note = SecretNote(title: "Original", content: "Original content")
        context.insert(note)
        try context.save()
        try store.move(media: [], notes: [note], module: .note, to: from.id)
        let editedRevision = note.modifiedAt
        var edit = DiaryDocument.legacy(id: note.id, title: "Edited", content: "Edited content", date: note.createdAt)
        edit.initialFolderID = from.id
        edit.updatedAt = editedRevision.addingTimeInterval(1)

        try store.move(media: [], notes: [note], module: .note, to: to.id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = DiaryStorage(directory: directory)
        let cipher = try storage.encrypt(edit, password: "Synthetic-4826")
        try storage.commit(edit, encrypted: cipher, container: container, expectedModifiedAt: editedRevision)
        let saved = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<SecretNote>()).first)
        XCTAssertEqual(saved.folderID, to.id)
        XCTAssertEqual(saved.encryptedDiary, cipher)
        XCTAssertEqual(saved.modifiedAt, edit.updatedAt)
    }

    func testMixedImportUsesEffectiveMediaTypeAndValidatesBeforePlacement() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let store = VaultFolderStore(context: context, hasAccess: { true })
        let folder = try store.create(name: "Audio", parentID: nil, module: .audio)
        let legacyAudio = media(.document, ext: ".m4a"), photo = media(.photo)
        XCTAssertThrowsError(try store.prepareImport([legacyAudio, photo], to: UUID()))
        XCTAssertNil(legacyAudio.folderID)
        try store.prepareImport([legacyAudio, photo], to: folder.id)
        XCTAssertEqual(legacyAudio.folderID, folder.id)
        XCTAssertNil(photo.folderID)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MediaItem>()), 0)
    }

    func testDiskSaveFailureRestoresLiveMembershipAndFolderHierarchy() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("readonly.store")
        try autoreleasepool {
            let disk = try makeContainer(url: url)
            let context = disk.mainContext
            let store = VaultFolderStore(context: context, hasAccess: { true })
            let folder = try store.create(name: "Parent", parentID: nil, module: .photo)
            try store.create(name: "Child", parentID: folder.id, module: .photo)
            let item = media(.photo)
            item.folderID = folder.id
            context.insert(item)
            try context.save()
        }
        let schema = Schema([MediaItem.self, SecretNote.self, VaultFolder.self])
        let disk = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url, allowsSave: false)])
        let context = disk.mainContext
        let store = VaultFolderStore(context: context, hasAccess: { true })
        let all = try context.fetch(FetchDescriptor<VaultFolder>())
        let folder = try XCTUnwrap(all.first { $0.parentID == nil })
        let child = try XCTUnwrap(all.first { $0.parentID != nil })
        let item = try XCTUnwrap(context.fetch(FetchDescriptor<MediaItem>()).first)
        XCTAssertEqual(child.parentID, folder.id)
        XCTAssertEqual(item.folderID, folder.id)
        XCTAssertThrowsError(try store.create(name: "New", parentID: nil, module: .photo))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VaultFolder>()), 2)
        XCTAssertThrowsError(try store.rename(folder, to: "Changed"))
        XCTAssertThrowsError(try store.move(child, to: nil))
        XCTAssertThrowsError(try store.move(media: [item], notes: [], module: .photo, to: nil))
        XCTAssertEqual(child.parentID, folder.id)
        XCTAssertEqual(item.folderID, folder.id)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VaultFolder>()), 2)
        XCTAssertThrowsError(try store.delete(folder))
        XCTAssertEqual(folder.name, "Parent")
        XCTAssertEqual(child.parentID, folder.id)
        XCTAssertEqual(item.folderID, folder.id)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VaultFolder>()), 2)
        XCTAssertFalse(context.hasChanges)

        item.fileName = "Unrelated pending edit"
        XCTAssertThrowsError(try store.rename(folder, to: "Changed"))
        XCTAssertEqual(item.fileName, "Unrelated pending edit")
        XCTAssertEqual(folder.name, "Parent")
    }

    func testDefaultProductionGateRequiresBothOwnerModeAndVIP() throws {
        let container = try makeContainer()
        let store = VaultFolderStore(context: container.mainContext)
        let guest = GuestModeManager.shared, settings = AppSettings.shared
        let originalMode = guest.currentMode, originalVIP = settings.isVIP
        defer { guest.setAuthenticationMode(originalMode); settings.isVIP = originalVIP }
        for mode in [AuthenticationMode.unauthenticated, .guest, .owner] {
            guest.setAuthenticationMode(mode)
            for vip in [false, true] {
                settings.isVIP = vip
                if mode == .owner && vip {
                    _ = try store.create(name: "Allowed", parentID: nil, module: .photo)
                } else {
                    XCTAssertThrowsError(try store.create(name: "Denied", parentID: nil, module: .photo))
                }
            }
        }
    }

    func testUpgradeFromReleaseSchemaAndReopenPreservesMembershipAndPayloads() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("vault.store")
        let noteID = UUID()
        let samples: [(module: FolderModule, storedType: String, ext: String)] = [
            (.photo, "photo", ".jpg"), (.video, "video", ".mov"),
            (.audio, "document", ".m4a"), (.document, "document", ".pdf")
        ]
        let ciphertext = Data([0x01, 0xAB, 0xCD])
        try autoreleasepool {
            let schema = Schema([PreFolders.MediaItem.self, PreFolders.SecretNote.self])
            let disk = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
            let context = disk.mainContext
            for sample in samples {
                context.insert(PreFolders.MediaItem(type: sample.storedType, ext: sample.ext))
            }
            context.insert(PreFolders.SecretNote(id: noteID, encryptedDiary: ciphertext))
            try context.save()
        }
        let destinations = try autoreleasepool {
            let disk = try makeContainer(url: url)
            let context = disk.mainContext
            let media = try context.fetch(FetchDescriptor<MediaItem>())
            let note = try XCTUnwrap(context.fetch(FetchDescriptor<SecretNote>()).first)
            XCTAssertEqual(note.id, noteID)
            XCTAssertNil(note.folderID)
            XCTAssertEqual(note.encryptedDiary, ciphertext)
            let store = VaultFolderStore(context: context, hasAccess: { true })
            XCTAssertEqual(media.count, samples.count)
            var memberships: [UUID: UUID] = [:]
            for sample in samples {
                let item = try XCTUnwrap(media.first { $0.fileExtension == sample.ext })
                XCTAssertNil(item.folderID)
                let folder = try store.create(name: "After upgrade", parentID: nil, module: sample.module)
                try store.move(media: [item], notes: [], module: sample.module, to: folder.id)
                XCTAssertEqual(item.folderID, folder.id)
                memberships[item.id] = folder.id
            }
            let folder = try store.create(name: "After upgrade", parentID: nil, module: .note)
            try store.move(media: [], notes: [note], module: .note, to: folder.id)
            XCTAssertEqual(note.folderID, folder.id)
            memberships[noteID] = folder.id
            return memberships
        }
        let disk = try makeContainer(url: url)
        let note = try XCTUnwrap(disk.mainContext.fetch(FetchDescriptor<SecretNote>()).first)
        XCTAssertEqual(note.folderID, try XCTUnwrap(destinations[noteID]))
        let media = try disk.mainContext.fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(media.count, samples.count)
        for item in media {
            XCTAssertEqual(item.folderID, try XCTUnwrap(destinations[item.id]))
            XCTAssertEqual(item.encryptedPath, "original.enc")
        }
        XCTAssertEqual(note.encryptedDiary, ciphertext)
        XCTAssertEqual(try disk.mainContext.fetch(FetchDescriptor<VaultFolder>()).first?.name, "After upgrade")
    }
}

// Persist the actual 1.3.11 columns using the original entity names.
private enum PreFolders {
    @Model final class MediaItem {
        var id: UUID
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

        init(type: String, ext: String) {
            id = UUID()
            fileName = "original"
            fileExtension = ext
            fileSize = 123
            typeRawValue = type
            encryptedPath = "original.enc"
            let now = Date()
            createdAt = now
            modifiedAt = now
        }
    }

    @Model final class SecretNote {
        var id: UUID
        var title: String
        var content: String
        var createdAt: Date
        var modifiedAt: Date
        var isFavorite: Bool
        var tags: [String]
        @Attribute(.externalStorage) var encryptedDiary: Data?

        init(id: UUID, encryptedDiary: Data) {
            self.id = id
            title = ""
            content = ""
            let now = Date()
            createdAt = now
            modifiedAt = now
            isFavorite = true
            tags = ["sample"]
            self.encryptedDiary = encryptedDiary
        }
    }
}
