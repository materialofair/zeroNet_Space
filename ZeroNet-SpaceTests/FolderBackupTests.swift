
import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class FolderBackupTests: XCTestCase {
    private func service(_ owner: RecoveryFixture) -> FolderBackup {
        FolderBackup(library: owner.library, store: FolderBackupStore(root: owner.root))
    }

    private func folder(_ fixture: RecoveryFixture) throws -> URL {
        let url = fixture.root.appendingPathComponent("Travel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    func testThreeGenerationsAreVerifiedReadableAndOtherFilesAreUntouched() async throws {
        let a = try RecoveryFixture()
        defer { a.clean() }
        let destination = try folder(a), service = service(a), password = UUID().uuidString
        let unrelated = destination.appendingPathComponent("My own file.spbackup")
        try Data("unrelated".utf8).write(to: unrelated)
        try await service.configure(folder: destination, password: password, login: a.password, sharesAdditions: false)
        let bytes = try Data(contentsOf: service.store.file)
        XCTAssertNil(bytes.range(of: Data(password.utf8)))
        XCTAssertNil(bytes.range(of: Data(destination.lastPathComponent.utf8)))
        XCTAssertThrowsError(try service.store.read(key: UUID().uuidString))
        let empty = try await service.run()
        XCTAssertTrue(empty.history.isEmpty)
        for index in 1...5 {
            try a.media(name: "Photo \(index)")
            let state = try await service.run()
            XCTAssertEqual(state.history.count, min(3, index))
            XCTAssertFalse(state.retentionWarning)
            let newest = try XCTUnwrap(state.history.first)
            XCTAssertEqual(newest.edition.sequence, UInt64(index))
            let copy = try await service.run(forceCheck: true)
            XCTAssertEqual(state.history, copy.history)
        }
        let plan = try await service.settings()
        for entry in plan.history {
            let (url, preview, _) = try await service.open(entry.edition)
            defer { BackupStorage.discard(url) }
            XCTAssertEqual(preview.fingerprint, entry.fingerprint)
            XCTAssertEqual(preview.manifest.entries.count, Int(entry.edition.sequence))
            XCTAssertFalse(entry.edition.sharesAdditions)
        }
        try service.store.forget(library: a.library)
        XCTAssertFalse(service.store.exists)
        XCTAssertEqual(try Data(contentsOf: unrelated), Data("unrelated".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path).count, 4)
    }

    func testTwoWayAdditionsKeepSameNamesAndDoNotPropagateDeletesOrResurrect() async throws {
        let a = try RecoveryFixture(), b = try RecoveryFixture()
        defer { a.clean(); b.clean() }
        let folder = try folder(a), first = service(a), second = service(b), password = UUID().uuidString
        let one = try a.media(name: "Tour", data: Data([1, 2, 3]))
        let two = try b.media(name: "Tour", data: Data([9, 8, 7]))
        let note = try a.note()
        try await first.configure(folder: folder, password: password, login: a.password, sharesAdditions: true)
        try await first.run()
        try await second.configure(folder: folder, password: password, login: b.password, sharesAdditions: true)
        let firstPull = try await second.run()
        XCTAssertEqual(firstPull.imported, 2)
        XCTAssertEqual(firstPull.peerFailures, 0)
        let secondPull = try await first.run()
        XCTAssertEqual(secondPull.imported, 1)
        XCTAssertEqual(try Set(a.library.inventory().manifest.entries.map(\.id)), [one.id, two.id, note.id])
        XCTAssertEqual(try Set(b.library.inventory().manifest.entries.map(\.id)), [one.id, two.id, note.id])
        let diary = try b.library.diarySource(note.id).read(using: b.resources.diary, key: b.password)
        XCTAssertEqual(diary.title, "Fictional itinerary")
        let unchanged = try await second.run()
        XCTAssertEqual(unchanged.history, firstPull.history)
        let deleted = two.id
        try await a.library.moveToTrash([deleted])
        try a.library.purgeTrash([deleted])
        let third = try b.media(.video)
        try await second.run()
        try await first.run()
        try await second.run()
        XCTAssertEqual(try Set(a.library.inventory().manifest.entries.map(\.id)), [one.id, note.id, third.id])
        XCTAssertEqual(try b.library.inventory().manifest.entries.count, 4)
    }

    func testPeerRevisionIsReportedWithoutReplacingTheLocalDiaryAndCanBeKeptAsACopy() async throws {
        let a = try RecoveryFixture(), b = try RecoveryFixture()
        defer { a.clean(); b.clean() }
        let folder = try folder(a), sender = service(a), receiver = service(b), password = UUID().uuidString
        let source = try a.note()
        try await sender.configure(folder: folder, password: password, login: a.password, sharesAdditions: true)
        let first = try await sender.run()
        try await receiver.configure(folder: folder, password: password, login: b.password, sharesAdditions: true)
        let initial = try await receiver.run()
        XCTAssertEqual(initial.imported, 1)
        let old = try XCTUnwrap(initial.received[first.device])
        XCTAssertEqual(initial.differencesAtReceipt?[old.nonce], 0)

        var doc = try DiarySource(source).read(using: a.resources.diary, key: a.password)
        doc.runs.append(.init(text: " and sky"))
        doc.updatedAt = doc.updatedAt.addingTimeInterval(300)
        source.modifiedAt = doc.updatedAt
        source.encryptedDiary = try a.resources.diary.encrypt(doc, password: a.password)
        try a.store.mainContext.save()
        try await sender.run()
        let incoming = try await receiver.run()
        XCTAssertEqual(incoming.imported, 1)
        XCTAssertEqual(incoming.peerFailures, 0)
        XCTAssertEqual(incoming.history, initial.history)
        let changed = try XCTUnwrap(incoming.received[first.device])
        XCTAssertNotEqual(old.nonce, changed.nonce)
        let refreshed = try await receiver.run()
        XCTAssertEqual(FolderBackupReport(refreshed).differencesAtReceipt, [changed.nonce: 1])
        let (url, preview, key) = try await receiver.open(changed)
        defer { BackupStorage.discard(url) }
        let local = try XCTUnwrap(b.library.availability(for: preview).versions[source.id])
        let comparison = try await b.library.compareDiary(local, with: url, password: key, preview: preview)
        XCTAssertEqual(comparison.local.text, "Sea")
        XCTAssertEqual(comparison.archived.text, "Sea and sky")
        try await b.library.restoreBackup(url, password: key, preview: preview, selected: [source.id], copying: local)
        let notes = try b.library.writer().fetch(FetchDescriptor<SecretNote>())
        XCTAssertEqual(notes.count, 2)
        let copy = try XCTUnwrap(notes.first { $0.id != source.id })
        let archived = try DiarySource(copy).read(using: b.resources.diary, key: b.password)
        XCTAssertEqual(archived.runs, doc.runs)
        let original = try b.library.diarySource(source.id).read(using: b.resources.diary, key: b.password)
        XCTAssertEqual(BackupVersions.Excerpt(original).text, "Sea")
    }

    func testFullLibraryReceivesDiaryAndCanReadPendingOriginalWithoutSpendingAnotherSlot() async throws {
        let a = try RecoveryFixture(), b = try RecoveryFixture()
        defer { a.clean(); b.clean() }
        let vip = AppSettings.shared.isVIP
        AppSettings.shared.isVIP = false
        defer { AppSettings.shared.isVIP = vip }
        let folder = try folder(a), sender = service(a), receiver = service(b), password = UUID().uuidString
        let source = try a.media(.document)
        try a.note()
        for _ in 0..<AppConstants.freeImportLimit { try b.media() }
        try await sender.configure(folder: folder, password: password, login: a.password, sharesAdditions: true)
        try await sender.run()
        try await receiver.configure(folder: folder, password: password, login: b.password, sharesAdditions: true)
        let state = try await receiver.run()
        XCTAssertEqual(state.imported, 1)
        XCTAssertEqual(state.deferred, 1)
        let (local, preview, _) = try await receiver.open(XCTUnwrap(state.pending.values.first))
        defer { BackupStorage.discard(local) }
        XCTAssertTrue(preview.manifest.entries.contains { $0.id == source.id })
        XCTAssertEqual(try ImportQuota(in: b.library.writer()).used, 75)
        let remove = try XCTUnwrap(b.library.inventory().manifest.entries.first { !$0.isDiary }?.id)
        try await b.library.moveToTrash([remove])
        try b.library.purgeTrash([remove])
        let updated = try await receiver.run()
        XCTAssertEqual(updated.deferred, 0)
        XCTAssertEqual(updated.imported, 2)
        XCTAssertEqual(try ImportQuota(in: b.library.writer()).used, 75)
        XCTAssertNotNil(try b.library.inventory().paths[source.id])
    }

    func testRejectsWrongPasswordForgedNameManualArchiveAndSymlink() async throws {
        let a = try RecoveryFixture(), b = try RecoveryFixture()
        defer { a.clean(); b.clean() }
        let folder = try folder(a), sender = service(a), receiver = service(b), password = UUID().uuidString
        try a.media()
        try await sender.configure(folder: folder, password: password, login: a.password, sharesAdditions: true)
        let latest = try await sender.run()
        let saved = folder.appendingPathComponent(try XCTUnwrap(latest.history.first).edition.filename)
        do {
            try await receiver.configure(folder: folder, password: UUID().uuidString, login: b.password, sharesAdditions: true)
            XCTFail("The first join must authenticate existing devices")
        } catch { XCTAssertFalse(receiver.store.exists) }

        try await receiver.configure(folder: folder, password: password, login: b.password, sharesAdditions: true)
        let (manual, _) = try await a.library.makeBackup(password: password)
        defer { BackupStorage.discard(manual) }
        func spoof() -> URL {
            let edition = FolderEdition(device: UUID(), sequence: 1, sharesAdditions: true)
            return folder.appendingPathComponent(edition.filename)
        }
        try FileManager.default.moveItem(at: saved, to: spoof())
        try FileManager.default.copyItem(at: manual, to: spoof())
        try FileManager.default.createSymbolicLink(at: spoof(), withDestinationURL: manual)
        let result = try await receiver.run()
        XCTAssertEqual(result.peerFailures, 3)
        XCTAssertEqual(result.imported, 0)
        XCTAssertEqual(try b.library.inventory().manifest.entries.count, 0)
    }

    func testDisabledSyncIgnoresPeersAndLocksAbortBeforePublishing() async throws {
        let a = try RecoveryFixture(), b = try RecoveryFixture()
        defer { a.clean(); b.clean() }
        let folder = try folder(a), sender = service(a), receiver = service(b), password = UUID().uuidString
        try a.note()
        try b.media()
        try await sender.configure(folder: folder, password: password, login: a.password, sharesAdditions: true)
        try await sender.run()
        try await receiver.configure(folder: folder, password: password, login: b.password, sharesAdditions: false)
        do {
            try await receiver.run { _ in b.unlocked = false }
            XCTFail("Must reject a revoked session")
        } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
        XCTAssertThrowsError(try receiver.store.forget(library: receiver.library))
        b.unlocked = true
        let local = try await receiver.run()
        XCTAssertEqual(local.imported, 0)
        XCTAssertEqual(try b.library.inventory().manifest.entries.count, 1)
        let other = try await sender.run()
        XCTAssertEqual(other.imported, 0)
        XCTAssertEqual(try a.library.inventory().manifest.entries.count, 1)
    }

    func testVerificationRebuildsCorruptCopyAndRetentionNeverDeletesChangedContent() async throws {
        let a = try RecoveryFixture()
        defer { a.clean() }
        let folder = try folder(a), service = service(a), password = UUID().uuidString
        try await service.configure(folder: folder, password: password, login: a.password, sharesAdditions: false)
        try a.media()
        let original = try await service.run()
        let first = try XCTUnwrap(original.history.first)
        let saved = folder.appendingPathComponent(first.edition.filename)
        let changed = Data(repeating: 13, count: Int(first.size))
        try changed.write(to: saved)
        let replaced = try await service.run(forceCheck: true)
        XCTAssertEqual(replaced.history.count, 2)
        XCTAssertNotEqual(replaced.history.first?.edition, first.edition)
        try a.note()
        try await service.run()
        try a.media()
        let state = try await service.run()
        XCTAssertTrue(state.retentionWarning)
        XCTAssertEqual(state.history.count, 3)
        XCTAssertFalse(state.history.contains(first))
        XCTAssertEqual(try Data(contentsOf: saved), changed)
        XCTAssertTrue(try FolderDirectory(root: folder).contains(XCTUnwrap(state.history.first), verify: true))
    }

    func testConfigurationEnforcesIndependentPasswordAndPermissionLossNeverFallsBackToAnotherDirectory() async throws {
        let a = try RecoveryFixture()
        defer { a.clean() }
        let folder = try folder(a), service = service(a)
        for invalid in [a.password, "", "short"] {
            do {
                try await service.configure(folder: folder, password: invalid, login: a.password, sharesAdditions: false)
                XCTFail("Invalid credential")
            } catch { XCTAssertFalse(service.store.exists) }
        }
        try await service.configure(folder: folder, password: UUID().uuidString, login: a.password, sharesAdditions: false)
        try a.note()
        try FileManager.default.removeItem(at: folder)
        do {
            try await service.run()
            XCTFail("No implicit local fallback")
        } catch {}
        let state = try await service.settings()
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertNil(state.lastCheck)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
}
