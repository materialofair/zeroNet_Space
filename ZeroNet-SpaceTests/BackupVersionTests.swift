import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class BackupVersionTests: XCTestCase {
    func testDifferentDiaryVersionsCanBeComparedAndKeptAsIndependentEditableRecords() async throws {
        let f = try RecoveryFixture()
        defer { f.clean() }
        let original = try f.note()
        let password = UUID().uuidString
        let (url, backup) = try await f.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        XCTAssertTrue(try f.library.availability(for: backup).versions.isEmpty)
        let old = try DiarySource(original).read(using: f.resources.diary, key: f.password)
        var edit = old
        edit.title = "Revised itinerary"
        edit.runs.append(.init(text: " + Bay"))
        edit.updatedAt = old.updatedAt.addingTimeInterval(300)
        original.modifiedAt = edit.updatedAt
        original.encryptedDiary = try f.resources.diary.encrypt(edit, password: f.password)
        try f.store.mainContext.save()
        let local = try XCTUnwrap(f.library.availability(for: backup).versions[original.id])
        let result = try await f.library.compareDiary(local, with: url, password: password, preview: backup)
        XCTAssertEqual(result.local.title, edit.title)
        XCTAssertEqual(result.local.text, "Sea + Bay")
        XCTAssertEqual(result.archived.title, old.title)
        XCTAssertEqual(result.archived.text, "Sea")
        XCTAssertEqual(result.archived.photos, 1)
        let saved = try await f.library.restoreBackup(url, password: password, preview: backup,
                                                     selected: [original.id], copying: local)
        XCTAssertEqual(saved, 1)
        let db = try f.library.writer()
        let notes = try db.fetch(FetchDescriptor<SecretNote>())
        XCTAssertEqual(notes.count, 2)
        let copy = try XCTUnwrap(notes.first { $0.id != original.id })
        XCTAssertTrue(copy.isFavorite)
        XCTAssertEqual(copy.tags, original.tags)
        XCTAssertNil(copy.folderID)
        XCTAssertTrue(copy.title.isEmpty && copy.content.isEmpty)
        let recovered = try DiarySource(copy).read(using: f.resources.diary, key: f.password)
        XCTAssertEqual(recovered.id, copy.id)
        XCTAssertNotEqual(recovered.recoveryID, old.recoveryID)
        XCTAssertEqual(recovered.title, BackupVersions.copyName(old.title))
        XCTAssertEqual(recovered.runs, old.runs)
        XCTAssertEqual(recovered.entryDate, old.entryDate)
        XCTAssertEqual(try f.library.diarySource(original.id).read(using: f.resources.diary, key: f.password), edit)
        XCTAssertEqual(try ImportQuota(in: db).used, 0)
        let (newURL, updated) = try await f.library.makeBackup(password: password)
        defer { BackupStorage.discard(newURL) }
        XCTAssertEqual(updated.diaryTitles.count, 2)
    }

    func testFileCopyHasANewIdentityAndPreservesBothOriginalsWithoutAddingFolders() async throws {
        let f = try RecoveryFixture()
        defer { f.clean() }
        let bytes = Data(repeating: 0x7a, count: 1024 * 1024 + 75)
        let item = try f.media(.document, name: "Old", data: bytes, stream: true)
        let db = f.store.mainContext
        let folder = VaultFolder(name: "Old folder", parentID: nil, module: .document)
        db.insert(folder)
        item.folderID = folder.id
        try db.save()
        let oldPath = item.encryptedPath
        let password = UUID().uuidString
        let (url, backup) = try await f.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        item.fileName = "Current"
        item.folderID = nil
        db.delete(folder)
        try db.save()
        let local = try XCTUnwrap(f.library.availability(for: backup).versions[item.id])
        try await f.library.restoreBackup(url, password: password, preview: backup, selected: [item.id], copying: local)
        let fresh = try f.library.writer()
        let files = try fresh.fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(files.count, 2)
        let copy = try XCTUnwrap(files.first { $0.id != item.id })
        XCTAssertEqual(copy.fileName, BackupVersions.copyName("Old"))
        XCTAssertNotEqual(copy.encryptedPath, oldPath)
        XCTAssertEqual(files.first(where: { $0.id == item.id })?.fileName, "Current")
        XCTAssertNil(copy.folderID)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<VaultFolder>()), 0)
        for path in [copy.encryptedPath, oldPath] {
            let output = try EncryptionService.shared.readForSearch(f.resources.files.getFileURL(for: path),
                                                                    password: f.password, limit: bytes.count)
            XCTAssertEqual(output, bytes)
        }
    }

    func testOverLimitCanReadBothVersionsAndKeepDiaryButAddingAnotherFileStillRequiresCapacity() async throws {
        let f = try RecoveryFixture()
        defer { f.clean() }
        let vip = AppSettings.shared.isVIP
        AppSettings.shared.isVIP = false
        defer { AppSettings.shared.isVIP = vip }
        let item = try f.media()
        let note = try f.note()
        let password = UUID().uuidString
        let (url, backup) = try await f.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        item.fileName = "New"
        note.modifiedAt = note.modifiedAt.addingTimeInterval(60)
        try f.store.mainContext.save()
        for _ in 1..<AppConstants.freeImportLimit { try f.media() }
        let available = try f.library.availability(for: backup)
        XCTAssertEqual(available.remaining, 0)
        do {
            try await f.library.restoreBackup(url, password: password, preview: backup, selected: [item.id],
                                              copying: XCTUnwrap(available.versions[item.id]))
            XCTFail("A second media item must consume one free slot")
        } catch let limit as ImportQuota.LimitReached { XCTAssertEqual(limit.remaining, 0) }
        let files = try await f.library.retrieveBackup(url, password: password, preview: backup, selected: [item.id])
        defer { files.discard() }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.urls.first)), Data("demo-image".utf8))
        try await f.library.restoreBackup(url, password: password, preview: backup, selected: [note.id],
                                          copying: XCTUnwrap(available.versions[note.id]))
        let fresh = try f.library.writer()
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<SecretNote>()), 2)
        XCTAssertEqual(try ImportQuota(in: fresh).used, AppConstants.freeImportLimit)
    }

    func testUnchangedTrashedStaleAndMismatchedSelectionsCannotBeCopied() async throws {
        let f = try RecoveryFixture()
        defer { f.clean() }
        let item = try f.media(), note = try f.note()
        let password = UUID().uuidString
        let (url, backup) = try await f.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let before = VaultEntry(item)
        item.fileName = "Different"
        try f.store.mainContext.save()
        let after = VaultEntry(item)
        for (record, chosen) in [(before, [item.id]), (after, [note.id]), (after, [item.id, note.id]), (after, [])] {
            do {
                try await f.library.restoreBackup(url, password: password, preview: backup,
                                                  selected: Set(chosen), copying: record)
                XCTFail()
            } catch BackupProblem.changed {}
        }
        try await f.library.moveToTrash([item.id])
        let available = try f.library.availability(for: backup)
        XCTAssertTrue(available.versions.isEmpty)
        XCTAssertTrue(available.existing.contains(item.id))
        do {
            try await f.library.restoreBackup(url, password: password, preview: backup, selected: [item.id], copying: after)
            XCTFail()
        } catch BackupProblem.changed {}
    }

    func testChangingInputsAndFailedSaveLeaveNoExtraCopyOrStagedMedia() async throws {
        let f = try RecoveryFixture()
        defer { f.clean() }
        let item = try f.media(.audio, stream: true)
        let note = try f.note()
        let password = UUID().uuidString
        let (url, backup) = try await f.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        item.fileName = "Changed"
        note.modifiedAt = note.modifiedAt.addingTimeInterval(60)
        try f.store.mainContext.save()
        let files = Set(f.resources.files.getAllEncryptedFiles())
        let local = VaultEntry(item)
        do {
            try await f.library.restoreBackup(url, password: password, preview: backup, selected: [item.id],
                                              copying: local, save: { _ in throw BackupProblem.save })
            XCTFail()
        } catch BackupProblem.save {}
        var edited = false
        do {
            try await f.library.restoreBackup(url, password: password, preview: backup, selected: [item.id],
                                              copying: local, progress: { _ in
                guard !edited else { return }
                edited = true
                item.fileName = "Local change during comparison"
                do { try f.store.mainContext.save() }
                catch { XCTFail("Could not apply concurrent edit") }
            })
            XCTFail("Refresh required after a concurrent edit")
        } catch BackupProblem.changed {}
        XCTAssertTrue(edited)
        var changed = try Data(contentsOf: url)
        changed[changed.count - 1] ^= 1
        try changed.write(to: url)
        do {
            _ = try await f.library.compareDiary(VaultEntry(note), with: url, password: password, preview: backup)
            XCTFail("No excerpt may be published when the final record fails verification")
        } catch BackupProblem.invalid {}
        XCTAssertEqual(try f.library.inventory().manifest.entries.count, 2)
        XCTAssertEqual(Set(f.resources.files.getAllEncryptedFiles()), files)
    }

    func testPreviewIsBoundedAndRevokedOnLock() async throws {
        let f = try RecoveryFixture()
        defer { f.clean() }
        let note = try f.note()
        var doc = try DiarySource(note).read(using: f.resources.diary, key: f.password)
        doc.runs = [.init(text: String(repeating: "海", count: 590)), .init(text: String(repeating: "🌊", count: 50))]
        XCTAssertEqual(BackupVersions.Excerpt(doc).text.count, 601)
        XCTAssertTrue(BackupVersions.Excerpt(doc).text.hasSuffix("…"))
        let password = UUID().uuidString
        let (url, backup) = try await f.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        note.modifiedAt = note.modifiedAt.addingTimeInterval(60)
        try f.store.mainContext.save()
        let local = VaultEntry(note)
        f.unlocked = false
        do {
            _ = try await f.library.compareDiary(local, with: url, password: password, preview: backup)
            XCTFail()
        } catch is CancellationError {}
        do {
            try await f.library.restoreBackup(url, password: password, preview: backup, selected: [note.id], copying: local)
            XCTFail()
        } catch is CancellationError {}
    }
}
