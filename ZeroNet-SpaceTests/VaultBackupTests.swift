import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class VaultBackupTests: XCTestCase {
    func testLargeStreamAndShortFinalFrameRoundTripAcrossKeys() async throws {
        let source = try RecoveryFixture(), receiver = try RecoveryFixture()
        defer { source.clean(); receiver.clean() }
        let original = source.root.appendingPathComponent("synthetic.bin")
        try Data().write(to: original)
        var expected = SHA256()
        let blockSize = 1_024 * 1_024
        let size = 128 * blockSize + 509
        do {
            let file = try FileHandle(forWritingTo: original)
            defer { try? file.close() }
            for offset in stride(from: 0, to: size, by: blockSize) {
                let block = Data(repeating: UInt8(offset / blockSize), count: min(blockSize, size - offset))
                expected.update(data: block)
                try file.write(contentsOf: block)
            }
        }
        let path = try source.resources.files.saveEncryptedFile(from: original, password: source.password, expectedBytes: size)
        let item = MediaItem(fileName: "Synthetic", fileExtension: ".bin", fileSize: Int64(size),
                             type: .document, encryptedPath: path)
        source.store.mainContext.insert(item)
        try source.store.mainContext.save()

        let password = UUID().uuidString
        let (url, verified) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        XCTAssertGreaterThan(verified.fileSize, Int64(size))
        try await receiver.library.restoreBackup(url, password: password, preview: verified, selected: [item.id])
        let restored = try XCTUnwrap(receiver.library.inventory().paths[item.id])
        var result = SHA256()
        var count = 0
        try EncryptionService.shared.readOriginal(receiver.resources.files.getFileURL(for: restored),
                                                  password: receiver.password, size: Int64(size)) { data in
            XCTAssertLessThanOrEqual(data.count, blockSize)
            count += data.count
            result.update(data: data)
        }
        XCTAssertEqual(count, size)
        XCTAssertEqual(result.finalize(), expected.finalize())
    }

    func testMixedOwnerVaultRoundTripUnderDifferentKeyAndIdempotentSecondRestore() async throws {
        let source = try RecoveryFixture(), receiver = try RecoveryFixture()
        defer { source.clean(); receiver.clean() }
        let password = UUID().uuidString
        let folder = VaultFolder(name: "Fictional passports", parentID: nil, module: .photo)
        let child = VaultFolder(name: "Summer", parentID: folder.id, module: .photo)
        let empty = VaultFolder(name: "Future", parentID: nil, module: .document)
        for item in [folder, child, empty] { source.store.mainContext.insert(item) }
        let contents = Data("Synthetic uncompressed original".utf8)
        let large = Data(repeating: 0x47, count: 5 * 1_024 * 1_024 + 157)
        let photo = try source.media(name: "Personal photo", data: contents, folder: child.id)
        photo.width = 1920
        photo.height = 1080
        let video = try source.media(.video, data: large, stream: true)
        video.duration = 88.125
        let audio = try source.media(.audio, data: contents, stream: true)
        let pdf = try source.media(.document, data: contents, stream: true)
        let diary = try source.note()
        let original = try DiarySource(diary).read(using: source.resources.diary, key: source.password)
        let legacy = try source.note(legacy: true)
        let ids = Set([photo.id, video.id, audio.id, pdf.id, diary.id, legacy.id])
        let excluded = try source.media(name: "In trash")
        try await source.library.moveToTrash([excluded.id])

        let (url, preview) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let archive = try Data(contentsOf: url)
        XCTAssertEqual(preview.fileSize, Int64(archive.count))
        for field in ["Personal photo", "Fictional passports", "Sea", "Fictional itinerary",
                      "test-thumb", "Old text", password, source.password, photo.encryptedPath, video.id.uuidString]
            where field.count > 3 {
            XCTAssertNil(archive.range(of: Data(field.utf8)))
        }
        XCTAssertNil(archive.range(of: contents))
        XCTAssertNotEqual(source.password, receiver.password)
        let checked = try await receiver.library.verifyBackup(url, password: password)
        XCTAssertEqual(checked.omittedThumbnails, 0)
        XCTAssertEqual(checked.fingerprint, preview.fingerprint)
        XCTAssertEqual(Set(checked.manifest.entries.map(\.id)), ids)
        XCTAssertEqual(checked.diaryTitles[diary.id], original.title)
        XCTAssertEqual(checked.manifest.folders.count, 3)
        XCTAssertEqual(try receiver.library.inventory().manifest.entries.count, 0)

        let count = try await receiver.library.restoreBackup(url, password: password, preview: checked, selected: ids)
        XCTAssertEqual(count, 6)
        let context = try receiver.library.writer()
        let media = try context.fetch(FetchDescriptor<MediaItem>())
        let notes = try context.fetch(FetchDescriptor<SecretNote>())
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VaultFolder>()), 3)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VaultTrashItem>()), 0)
        XCTAssertEqual(media.count, 4)
        XCTAssertEqual(notes.count, 2)
        for file in media {
            let local = receiver.resources.files.getFileURL(for: file.encryptedPath)
            let bytes = try EncryptionService.shared.readForSearch(local, password: receiver.password, limit: large.count)
            XCTAssertEqual(bytes, file.id == video.id ? large : contents)
            let preview = try XCTUnwrap(file.thumbnailData)
            XCTAssertTrue(file.thumbnailProtected && VaultThumbnail.isSealed(preview))
            XCTAssertEqual(try VaultThumbnail.open(preview, key: receiver.password), Data("test-thumb".utf8))
            XCTAssertThrowsError(try VaultThumbnail.open(preview, key: source.password))
            if file.id == video.id { XCTAssertEqual(file.duration, 88.125) }
            if file.id == photo.id {
                XCTAssertEqual(file.folderID, child.id)
                XCTAssertEqual(file.width, 1920)
                XCTAssertEqual(file.createdAt, photo.createdAt)
            }
            XCTAssertNotEqual(file.encryptedPath, photo.encryptedPath)
        }
        for note in notes {
            XCTAssertTrue(note.title.isEmpty && note.content.isEmpty && note.isFavorite)
            let doc = try DiarySource(note).read(using: receiver.resources.diary, key: receiver.password)
            if note.id == legacy.id { XCTAssertEqual(doc.plainText, "Old text") }
            else {
                XCTAssertEqual(doc.runs, original.runs)
                XCTAssertEqual(doc.updatedAt, original.updatedAt)
                XCTAssertNotEqual(doc.recoveryID, original.recoveryID)
            }
        }
        XCTAssertFalse(try receiver.library.availability(for: checked).hasChanges)
        do {
            try await receiver.library.restoreBackup(url, password: password, preview: checked, selected: ids)
            XCTFail("Existing items must never be replaced")
        } catch {}
        XCTAssertEqual(receiver.resources.files.getAllEncryptedFiles().count, 4)
    }

    func testWrongPasswordTruncatedOrTrailingBytesRejectArchiveBeforeWriting() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let password = UUID().uuidString
        try fixture.media()
        let (url, _) = try await fixture.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let original = try Data(contentsOf: url)
        do { _ = try await fixture.library.verifyBackup(url, password: UUID().uuidString); XCTFail("Wrong password") } catch {}
        for value in [Data(), original.prefix(22), original.dropLast(), original + Data([1])] {
            let other = fixture.root.appendingPathComponent(UUID().uuidString)
            try value.write(to: other)
            do { _ = try await fixture.library.verifyBackup(other, password: password); XCTFail("Incomplete file") } catch {}
        }
        XCTAssertEqual(try fixture.library.inventory().manifest.entries.count, 1)
    }

    func testRestoreOnlyChosenItemRemapsMatchingFolderAndDoesNotRecreateUnrelatedFolders() async throws {
        let source = try RecoveryFixture(), receiver = try RecoveryFixture()
        defer { source.clean(); receiver.clean() }
        let parent = VaultFolder(name: "Family", parentID: nil, module: .photo)
        let child = VaultFolder(name: "Travel", parentID: parent.id, module: .photo)
        let empty = VaultFolder(name: "Other", parentID: nil, module: .audio)
        for item in [child, empty, parent] { source.store.mainContext.insert(item) }
        let photo = try source.media(folder: child.id)
        let diary = try source.note()
        let copy = VaultFolder(name: "FAMILY", parentID: nil, module: .photo)
        receiver.store.mainContext.insert(copy)
        try receiver.store.mainContext.save()
        let password = UUID().uuidString
        let (url, preview) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        try await receiver.library.restoreBackup(url, password: password, preview: preview, selected: [photo.id])
        let target = try receiver.library.writer()
        let folders = try target.fetch(FetchDescriptor<VaultFolder>())
        XCTAssertEqual(folders.count, 2)
        XCTAssertEqual(folders.first(where: { $0.id == child.id })?.parentID, copy.id)
        XCTAssertEqual(try target.fetch(FetchDescriptor<MediaItem>()).first?.folderID, child.id)
        XCTAssertEqual(try target.fetchCount(FetchDescriptor<SecretNote>()), 0)
        try await receiver.library.moveToTrash([photo.id])
        let available = try receiver.library.availability(for: preview)
        XCTAssertEqual(available.eligible, [diary.id])
        XCTAssertEqual(available.existing, [photo.id])
    }

    func testFailedSaveChangedLibraryAndLockDuringRestoreLeaveNoOrphans() async throws {
        let source = try RecoveryFixture(), receiver = try RecoveryFixture()
        defer { source.clean(); receiver.clean() }
        let password = UUID().uuidString
        let ids = try Set([source.media().id, source.media(.audio).id, source.note().id])
        let (url, preview) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        do {
            try await receiver.library.restoreBackup(url, password: password, preview: preview, selected: ids,
                                                      save: { _ in throw CocoaError(.fileWriteOutOfSpace) })
            XCTFail("Expected rollback")
        } catch {}
        XCTAssertEqual(try receiver.library.inventory().manifest.entries.count, 0)
        XCTAssertTrue(receiver.resources.files.getAllEncryptedFiles().isEmpty)
        do {
            try await receiver.library.restoreBackup(url, password: password, preview: preview, selected: ids, progress: {
                if $0.completed == 1 { receiver.unlocked = false }
            })
            XCTFail("Revoked session")
        } catch {}
        receiver.unlocked = true
        XCTAssertTrue(try receiver.library.inventory().manifest.entries.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: receiver.resources.files.getStorageDirectory().path).isEmpty)
        let (replacement, _) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(replacement) }
        do {
            try await receiver.library.restoreBackup(replacement, password: password, preview: preview, selected: ids)
            XCTFail("Replaced backup")
        } catch {}
        XCTAssertTrue(receiver.resources.files.getAllEncryptedFiles().isEmpty)
    }

    func testEmptyWeakAndUnreadableBackupsAreNotPublished() async throws {
        let source = try RecoveryFixture()
        defer { source.clean() }
        XCTAssertFalse(OwnerLibrary.validBackupPassword("   abc   "))
        XCTAssertTrue(OwnerLibrary.validBackupPassword(String(repeating: "图", count: 12)))
        let password = UUID().uuidString
        do { _ = try await source.library.makeBackup(password: password); XCTFail("Empty") } catch {}
        let photo = try source.media()
        try source.resources.files.deleteFile(path: photo.encryptedPath)
        do { _ = try await source.library.makeBackup(password: password); XCTFail("Missing media") } catch {}
        XCTAssertEqual(try source.library.inventory().manifest.entries.count, 1)
    }

    func testDamagedDerivedPreviewDoesNotStrandAReadableOriginal() async throws {
        let source = try RecoveryFixture(), target = try RecoveryFixture()
        defer { source.clean(); target.clean() }
        let bytes = Data("Preserve this original".utf8)
        let photo = try source.media(data: bytes)
        let id = photo.id
        let damaged = Data(try VaultThumbnail.seal(Data("Preview".utf8), key: source.password).dropLast())
        photo.thumbnailData = damaged
        photo.thumbnailProtected = true
        try source.store.mainContext.save()
        let password = UUID().uuidString
        let (url, backup) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        XCTAssertNil(backup.thumbnailSizes[id])
        XCTAssertEqual(backup.omittedThumbnails, 1)
        let readBack = try await target.library.verifyBackup(url, password: password)
        XCTAssertEqual(readBack.omittedThumbnails, 1)
        XCTAssertEqual(photo.thumbnailData, damaged)
        try await target.library.restoreBackup(url, password: password, preview: backup, selected: [id])
        let path = try XCTUnwrap(target.library.inventory().paths[id])
        let data = try EncryptionService.shared.readForSearch(target.resources.files.getFileURL(for: path),
                                                               password: target.password, limit: bytes.count)
        XCTAssertEqual(data, bytes)

        let original = source.resources.files.getFileURL(for: photo.encryptedPath)
        let truncated = Data(try Data(contentsOf: original).dropLast())
        try truncated.write(to: original)
        do {
            _ = try await source.library.makeBackup(password: password)
            XCTFail("An incomplete original must never be handled as an optional preview")
        } catch BackupProblem.unavailable {}
    }

    func testEmptyFolderHierarchyCanBeRestoredOnceWithoutMediaOrPurchases() async throws {
        let source = try RecoveryFixture(), target = try RecoveryFixture()
        defer { source.clean(); target.clean() }
        let parent = VaultFolder(name: "Travel", parentID: nil, module: .audio)
        let child = VaultFolder(name: "Recordings", parentID: parent.id, module: .audio)
        source.store.mainContext.insert(parent)
        source.store.mainContext.insert(child)
        try source.store.mainContext.save()
        let password = UUID().uuidString
        let (url, backup) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let available = try target.library.availability(for: backup)
        XCTAssertTrue(available.hasChanges)
        XCTAssertEqual(available.missingFolders, 2)
        XCTAssertTrue(available.eligible.isEmpty)
        let items = try await target.library.restoreBackup(url, password: password, preview: backup, selected: [])
        XCTAssertEqual(items, 0)
        XCTAssertEqual(try target.library.inventory().manifest.folders, backup.manifest.folders)
        XCTAssertEqual(try ImportQuota(in: target.library.writer()).used, 0)
        XCTAssertFalse(try target.library.availability(for: backup).hasChanges)
        do {
            try await target.library.restoreBackup(url, password: password, preview: backup, selected: [])
            XCTFail("There must be at least one missing folder for a folder-only restore")
        } catch BackupProblem.changed {}
    }

    func testConcurrentNewItemAndQuotaAreCheckedAtCommit() async throws {
        let fixture = try RecoveryFixture(), target = try RecoveryFixture()
        defer { fixture.clean(); target.clean() }
        let vip = AppSettings.shared.isVIP
        AppSettings.shared.isVIP = false
        defer { AppSettings.shared.isVIP = vip }
        let item = try fixture.media()
        let password = UUID().uuidString
        let (url, preview) = try await fixture.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let context = target.store.mainContext
        do {
            try await target.library.restoreBackup(url, password: password, preview: preview, selected: [item.id], progress: { _ in
                for index in 0..<75 {
                    context.insert(MediaItem(fileName: "demo", fileExtension: ".jpg", fileSize: 1,
                                             type: .photo, encryptedPath: "demo-\(index)"))
                }
                do { try context.save() } catch { XCTFail("Could not prepare concurrent items") }
            })
            XCTFail("Changed quota")
        } catch {
            XCTAssertTrue(error is ImportQuota.LimitReached)
        }
        XCTAssertEqual(try target.library.inventory().manifest.entries.count, 75)
        XCTAssertTrue(target.resources.files.getAllEncryptedFiles().isEmpty)
    }

    func testAbandonedStagingCleansOnlyUnreferencedRestoreFiles() throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let root = fixture.resources.files.getStorageDirectory()
        let token = UUID().uuidString
        let stage = root.appendingPathComponent(".sp-restore-" + token)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        func sample() throws -> String {
            let name = "R-" + token + "-" + UUID().uuidString + AppConstants.encryptedFileExtension
            try Data([1]).write(to: root.appendingPathComponent(name))
            return name
        }
        let keep = try sample(), orphan = try sample()
        let original = try fixture.media()
        fixture.store.mainContext.insert(MediaItem(fileName: "already saved", fileExtension: ".jpg", fileSize: 1,
                                                   type: .photo, encryptedPath: keep))
        try fixture.store.mainContext.save()
        try RestoreStaging.collectAbandoned(in: fixture.library)
        XCTAssertTrue(fixture.resources.files.fileExists(path: keep))
        XCTAssertTrue(fixture.resources.files.fileExists(path: original.encryptedPath))
        XCTAssertFalse(fixture.resources.files.fileExists(path: orphan))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    }
}

extension VaultBackupTests {
    func testSearchOnlyEligibleBackupNamesDiaryTitlesOrParentFoldersAndKeepArchiveOrder() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let folder = VaultFolder(name: "Été", parentID: nil, module: .photo)
        let child = VaultFolder(name: "Family", parentID: folder.id, module: .photo)
        fixture.store.mainContext.insert(folder)
        fixture.store.mainContext.insert(child)
        let first = try fixture.media(name: "Ticket", folder: child.id)
        let hidden = try fixture.media(name: "Ticket", folder: child.id)
        let second = try fixture.media(.document, name: "Ticket")
        let note = try fixture.note()
        let (url, backup) = try await fixture.library.makeBackup(password: UUID().uuidString)
        defer { BackupStorage.discard(url) }
        let eligible: Set<UUID> = [first.id, second.id, note.id]
        func matches(_ query: String = "", _ module: FolderModule? = nil) -> [UUID] {
            BackupFilter(text: query, module: module).matches(in: backup, eligible: eligible).map(\.id)
        }
        XCTAssertEqual(matches(), [note.id, second.id, first.id])
        XCTAssertEqual(matches(" ticket "), [second.id, first.id])
        XCTAssertEqual(matches("TICKET", .document), [second.id])
        XCTAssertEqual(matches("ÉTÉ"), [first.id])
        XCTAssertEqual(matches("Family", .photo), [first.id])
        XCTAssertEqual(matches("itinerary", .note), [note.id])
        XCTAssertTrue(matches("itinerary", .photo).isEmpty)
        XCTAssertFalse(matches("Ticket").contains(hidden.id))
    }

    func testReceivingDraftBlocksOnlyAnOverlappingNoteWithoutChangingFiles() async throws {
        let source = try RecoveryFixture(), target = try RecoveryFixture()
        defer { source.clean(); target.clean() }
        let photo = try source.media().id
        let note = try source.note().id
        let password = UUID().uuidString
        let (url, backup) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let draft = DiaryDocument(id: note, title: "Unfinished", runs: [.init(text: "Later")], updatedAt: Date())
        let storage = target.resources.diary
        try storage.writeRecovery(storage.encrypt(draft, password: target.password), id: draft.recoveryID)
        do {
            try await target.library.restoreBackup(url, password: password, preview: backup, selected: [note, photo])
            XCTFail("A matching autosave needs to be handled first")
        } catch BackupProblem.pending {}
        XCTAssertTrue(try target.library.inventory().manifest.entries.isEmpty)
        XCTAssertTrue(target.resources.files.getAllEncryptedFiles().isEmpty)
        XCTAssertEqual(try storage.recoveries(password: target.password), [draft])
        try await target.library.restoreBackup(url, password: password, preview: backup, selected: [photo])
        XCTAssertEqual(try target.library.inventory().manifest.entries.map(\.id), [photo])
    }

    func testCancelWhileWritingOrRestoringLeavesNoPartialCopy() async throws {
        let source = try RecoveryFixture(), target = try RecoveryFixture()
        defer { source.clean(); target.clean() }
        let password = UUID().uuidString
        let ids = try Set([source.media().id, source.media(.video, stream: true).id])
        let directory = try BackupStorage.newFile().deletingLastPathComponent()
        let before = try Set(FileManager.default.contentsOfDirectory(atPath: directory.path))
        let writing = Task {
            try await source.library.makeBackup(password: password) { state in
                if state.completed == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await writing.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: directory.path)), before)
        let (url, backup) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let restoring = Task {
            try await target.library.restoreBackup(url, password: password, preview: backup, selected: ids, progress: { state in
                if state.completed == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        do { _ = try await restoring.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        XCTAssertTrue(try target.library.inventory().manifest.entries.isEmpty)
        let root = target.resources.files.getStorageDirectory()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testInvalidPathsCyclesCrossLibraryFoldersAndIdentifierCollisionsAreRejected() async throws {
        let source = try RecoveryFixture(), target = try RecoveryFixture()
        defer { source.clean(); target.clean() }
        let photo = try source.media()
        let a = VaultFolder(name: "A", parentID: nil, module: .photo)
        let b = VaultFolder(name: "B", parentID: a.id, module: .photo)
        let db = source.store.mainContext
        db.insert(a)
        db.insert(b)
        photo.folderID = b.id
        func validate() throws {
            try db.save()
            try source.library.inventory().manifest.validate()
        }
        try validate()
        a.parentID = b.id
        XCTAssertThrowsError(try validate())
        a.parentID = nil
        b.moduleRawValue = FolderModule.note.rawValue
        XCTAssertThrowsError(try validate())
        b.moduleRawValue = FolderModule.photo.rawValue
        photo.fileName = "../outside"
        XCTAssertThrowsError(try validate())
        photo.fileName = "Sample"
        try validate()
        let password = UUID().uuidString
        let (url, backup) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let conflict = try target.note()
        conflict.id = a.id
        try target.store.mainContext.save()
        XCTAssertThrowsError(try target.library.availability(for: backup))
        XCTAssertEqual(try target.library.inventory().manifest.entries.count, 1)
    }

    func testCorruptedUnselectedOriginalStillInvalidatesEntireRestore() async throws {
        let source = try RecoveryFixture(), target = try RecoveryFixture()
        defer { source.clean(); target.clean() }
        let firstID = try source.media(data: Data(repeating: 7, count: 8_192)).id
        let newerID = try source.media(.video, stream: true).id
        let password = UUID().uuidString
        let (url, backup) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        XCTAssertEqual(backup.manifest.entries.last?.id, firstID)
        var bytes = try Data(contentsOf: url)
        bytes[bytes.count - 100] ^= 1
        try bytes.write(to: url)
        do {
            _ = try await target.library.verifyBackup(url, password: password)
            XCTFail("Damaged archive was marked valid")
        } catch BackupProblem.invalid {}
        do {
            try await target.library.restoreBackup(url, password: password, preview: backup, selected: [newerID])
            XCTFail("Every original must be checked, including the unselected one")
        } catch {}
        XCTAssertTrue(try target.library.inventory().manifest.entries.isEmpty)
        XCTAssertTrue(target.resources.files.getAllEncryptedFiles().isEmpty)
    }
}

extension VaultBackupTests {
    func testValidOlderBackupReportsLocalEditsAndNeverOverwritesThem() async throws {
        let source = try RecoveryFixture()
        defer { source.clean() }
        let photo = try source.media(name: "Original")
        let note = try source.note()
        let password = UUID().uuidString
        let (url, preview) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let unchanged = try source.library.availability(for: preview)
        XCTAssertEqual(unchanged.localDifferences, 0)
        photo.fileName = "New title"
        note.modifiedAt = note.modifiedAt.addingTimeInterval(100)
        let db = source.store.mainContext
        db.insert(VaultFolder(name: "New", parentID: nil, module: .photo))
        try db.save()
        try source.media(.video, stream: true)
        let available = try source.library.availability(for: preview)
        XCTAssertFalse(available.hasChanges)
        XCTAssertEqual(available.localDifferences, 4)
        XCTAssertTrue(available.eligible.isEmpty)
        XCTAssertEqual(available.existing.count, 2)
    }

    func testQuotaChoiceKeepsSelectedNotesAndOnlyMostRecentEligibleMedia() throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let a = try fixture.media().id
        let b = try fixture.media(.video).id
        let c = try fixture.media(.document).id
        let note = try fixture.note().id
        let manifest = try fixture.library.inventory().manifest
        let eligible: Set<UUID> = [a, b, c, note]
        for remaining in [0, 1, 2, 3] {
            let available = BackupAvailability(existing: [], eligible: eligible, remaining: remaining,
                                               missingFolders: 0, localDifferences: 0)
            let choice = available.fittingSelection(eligible, in: manifest)
            XCTAssertTrue(choice.contains(note))
            XCTAssertEqual(choice.subtracting([note]), Set([c, b, a].prefix(remaining)))
            let subset = available.fittingSelection([a, b], in: manifest)
            XCTAssertEqual(subset, Set([b, a].prefix(remaining)))
        }
    }
}
