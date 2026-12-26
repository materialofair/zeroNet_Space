import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class SharedSelectionTests: XCTestCase {
    func testOnlyExplicitOriginalsAndDiaryTravelAcrossVaultsWithoutFolderTagsOrRecoveryMetadata() async throws {
        let sender = try RecoveryFixture(), target = try RecoveryFixture()
        defer { sender.clean(); target.clean() }
        let context = sender.store.mainContext
        let album = VaultFolder(name: "Not for sharing", parentID: nil, module: .photo)
        let journal = VaultFolder(name: "Private journal", parentID: nil, module: .note)
        context.insert(album)
        context.insert(journal)
        let original = Data("Keep this exact original".utf8)
        let photo = try sender.media(name: "Selected", data: original, folder: album.id)
        let note = try sender.note(folder: journal.id)
        var doc = try DiarySource(note).read(using: sender.resources.diary, key: sender.password)
        doc.initialFolderID = journal.id
        doc.baseModifiedAt = Date()
        note.encryptedDiary = try sender.resources.diary.encrypt(doc, password: sender.password)
        let privatePhoto = try sender.media(name: "Private", folder: album.id)
        try sender.resources.files.deleteFile(path: privatePhoto.encryptedPath)
        let unselected = try sender.note(legacy: true)
        try context.save()
        let ids = Set([photo.id, note.id])
        let selection = [VaultEntry(photo), VaultEntry(note)]
        let password = UUID().uuidString
        let (url, verified) = try await sender.library.makeBackup(password: password, sharing: selection)
        defer { BackupStorage.discard(url) }
        XCTAssertTrue(url.lastPathComponent.hasPrefix("SealedPocket-Selection-"))
        XCTAssertEqual(Set(verified.manifest.entries.map(\.id)), ids)
        XCTAssertNil(verified.manifest.edition)
        XCTAssertTrue(verified.manifest.folders.isEmpty)
        XCTAssertTrue(verified.manifest.entries.allSatisfy { $0.folderID == nil && $0.tags.isEmpty && !$0.pinned })
        XCTAssertEqual(verified.manifest.expectedThumbnails, 1)
        XCTAssertEqual(verified.diaryTitles, [note.id: doc.title])
        XCTAssertNil(verified.diarySizes[unselected.id])
        XCTAssertNil(verified.thumbnailSizes[privatePhoto.id])
        let reader = try BackupReader(url: url, password: password)
        for item in verified.manifest.entries {
            if item.isDiary {
                let payload = try await reader.readDocument(item)
                XCTAssertEqual(payload.runs, doc.runs)
                XCTAssertNil(payload.initialFolderID)
                XCTAssertNil(payload.baseModifiedAt)
                XCTAssertNotEqual(payload.recoveryID, doc.recoveryID)
            } else {
                _ = try await reader.readMedia(item, destination: nil, key: nil)
            }
        }
        _ = try await reader.finish()
        let reopened = try await target.library.verifyBackup(url, password: password)
        let restored = try await target.library.restoreBackup(url, password: password, preview: reopened, selected: ids)
        XCTAssertEqual(restored, 2)
        XCTAssertFalse(try target.library.availability(for: reopened).hasChanges)
        let inventory = try target.library.inventory()
        XCTAssertEqual(inventory.manifest.entries, verified.manifest.entries)
        let restoredPath = try XCTUnwrap(inventory.paths[photo.id])
        var bytes = Data()
        try EncryptionService.shared.readOriginal(target.resources.files.getFileURL(for: restoredPath),
                                                  password: target.password, size: photo.fileSize) { bytes.append($0) }
        XCTAssertEqual(bytes, original)
        XCTAssertTrue(note.isFavorite)
        XCTAssertEqual(note.tags, ["journal"])
        XCTAssertEqual(note.folderID, journal.id)
        XCTAssertEqual(photo.folderID, album.id)
    }

    func testSelectionCannotExpandToFullBackupOrActivateAutoSync() async throws {
        let sender = try RecoveryFixture()
        defer { sender.clean() }
        let photo = try sender.media()
        let selection = [VaultEntry(photo)]
        let password = UUID().uuidString
        for invalid in [[], selection + selection] {
            do {
                _ = try await sender.library.makeBackup(password: password, sharing: invalid)
                XCTFail("Accepted an invalid selection")
            } catch is BackupProblem {}
        }
        let edition = FolderEdition(device: UUID(), sequence: 1, sharesAdditions: true)
        do {
            _ = try await sender.library.makeBackup(password: password, edition: edition, sharing: selection)
            XCTFail("Published a partial selection as a full sync snapshot")
        } catch BackupProblem.invalid {}
        photo.fileName = "Changed after confirmation"
        try sender.store.mainContext.save()
        do {
            _ = try await sender.library.makeBackup(password: password, sharing: selection)
            XCTFail("Shared an item that had changed")
        } catch BackupProblem.changed {}
        let updated = [VaultEntry(photo)]
        try await sender.library.moveToTrash([photo.id])
        do {
            _ = try await sender.library.makeBackup(password: password, sharing: updated)
            XCTFail("Shared an item in trash")
        } catch BackupProblem.changed {}
    }

    func testUnselectedChangeDoesNotBlockSharingButSelectedChangeAndLockCancelPublication() async throws {
        let sender = try RecoveryFixture()
        defer { sender.clean() }
        let photo = try sender.media()
        let other = try sender.media()
        let selection = [VaultEntry(photo)]
        let password = UUID().uuidString
        let (url, first) = try await sender.library.makeBackup(password: password, sharing: selection) { state in
            if state.phase == .writing && state.completed == 1 {
                other.fileName = "Unrelated edit"
                do { try sender.store.mainContext.save() } catch { XCTFail("Could not save edit") }
            }
        }
        defer { BackupStorage.discard(url) }
        XCTAssertEqual(first.manifest.entries.map(\.id), [photo.id])
        do {
            _ = try await sender.library.makeBackup(password: password, sharing: selection) { state in
                if state.phase == .checking {
                    photo.modifiedAt = Date().addingTimeInterval(20)
                    do { try sender.store.mainContext.save() } catch { XCTFail("Could not change selected item") }
                }
            }
            XCTFail("Shared a modified selection")
        } catch BackupProblem.changed {}
        do {
            _ = try await sender.library.makeBackup(password: password, sharing: [VaultEntry(photo)]) { _ in
                sender.unlocked = false
            }
            XCTFail("Shared after logout")
        } catch is CancellationError {}
    }
}
