import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class OwnerInboxTests: XCTestCase {
    @MainActor
    private final class Setup {
        let fixture: RecoveryFixture
        let receiver: OwnerInbox
        var library: OwnerLibrary { OwnerLibrary(container: fixture.store, resources: .owner, authorize: fixture.library.authorize) }

        init() throws {
            let sample = try RecoveryFixture()
            fixture = sample
            receiver = OwnerInbox(inbox: .init(root: sample.root.appendingPathComponent("group", isDirectory: true)),
                                  privateRoot: sample.root.appendingPathComponent("owner", isDirectory: true))
        }

        func send(_ records: [(String, Data)]) throws {
            let batch = try receiver.inbox.begin()
            defer { receiver.inbox.abandon(batch) }
            for record in records {
                let source = fixture.root.appendingPathComponent(UUID().uuidString)
                try record.1.write(to: source)
                try batch.add(file: source, name: record.0, cancelled: { false })
            }
            try receiver.inbox.publish(batch, expected: records.count)
        }

        func clean() {
            if let stored = try? fixture.store.mainContext.fetch(FetchDescriptor<MediaItem>()) {
                for file in stored where file.encryptedPath.hasPrefix("R-") {
                    try? FileStorageService.shared.deleteFile(path: file.encryptedPath)
                }
            }
            fixture.clean()
        }
    }

    /// Run after the two live system-share UI flows on a dedicated simulator.
    func testReopenedSharedPhotoAndPDFMatchBothSystemSources() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Plus-Share")
        let schema = RecoveryFixture.schema
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let key = try KeychainService.shared.retrieveDataPassword(using: "Fictional-bay-4821")
        let inbox = try OwnerInbox.system()
        XCTAssertTrue(try inbox.inbox.entries().isEmpty)
        XCTAssertNil(try inbox.inbox.receiver())
        let saved = try db.mainContext.fetch(FetchDescriptor<MediaItem>())
        let sample = URL.documentsDirectory.appendingPathComponent("ExpectedShare")
        for name in ["Horizon.jpg", "TravelDemo.pdf"] {
            let expected = try Data(contentsOf: sample.appendingPathComponent(name))
            let record = try XCTUnwrap(saved.first { $0.fullFileName.lowercased() == name.lowercased() })
            let location = FileStorageService.shared.getFileURL(for: record.encryptedPath)
            XCTAssertNil(try Data(contentsOf: location).range(of: expected))
            var restored = Data()
            try EncryptionService.shared.readOriginal(location, password: key, size: record.fileSize) { restored.append($0) }
            XCTAssertEqual(restored, expected)
        }
        XCTAssertEqual(try ImportQuota(in: db.mainContext).used, saved.count)
        XCTAssertEqual(saved.filter { $0.type == .document }.count, 1)
    }

    func testPrivateKeyIsSealedAndInboxSurvivesPauseSelectiveImportAndDiscard() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        let owner = setup.library, receiver = setup.receiver
        let off = try await receiver.snapshot(library: owner)
        XCTAssertFalse(off.enabled)
        try await receiver.setReceiving(true, library: owner)
        let registration = try XCTUnwrap(receiver.inbox.receiver())
        let cipher = try Data(contentsOf: receiver.secretFile)
        let key = try ShareEnvelope.PrivateKey(rawRepresentation: EncryptionService.shared.decrypt(
            encryptedData: cipher, password: setup.fixture.password))
        XCTAssertEqual(registration.publicKey, key.publicKey.rawRepresentation)
        XCTAssertNil(cipher.range(of: key.rawRepresentation))
        XCTAssertFalse(receiver.secretFile.path.hasPrefix(receiver.inbox.root.path))
        XCTAssertTrue(try receiver.secretFile.deletingLastPathComponent()
            .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let picture = try VisualLookupTests.image(.systemOrange)
        try setup.send([("Trip.png", picture), ("Memo.txt", Data([4, 7, 9]))])
        try await receiver.setReceiving(false, library: owner)
        let state = try await receiver.snapshot(library: owner)
        XCTAssertFalse(state.enabled)
        XCTAssertEqual(state.items.count, 2)
        XCTAssertEqual(try ImportQuota(in: owner.container.mainContext).used, 0)
        let selection = state.items.filter { $0.receipt?.name == "Trip.png" }
        let count = try await receiver.accept(selection, library: owner)
        XCTAssertEqual(count, 1)
        let media = try owner.container.mainContext.fetch(FetchDescriptor<MediaItem>())
        let image = try XCTUnwrap(media.first)
        XCTAssertEqual(image.id, selection.first?.id)
        XCTAssertEqual(image.fullFileName, "Trip.png")
        XCTAssertEqual(image.type, .photo)
        XCTAssertNotNil(image.thumbnailData)
        XCTAssertTrue(image.thumbnailProtected)
        let restored = try await owner.resources.files.loadDecryptedDataAsync(
            path: image.encryptedPath, password: setup.fixture.password, preferredExtension: ".png")
        XCTAssertEqual(picture, restored)
        let remaining = try await receiver.snapshot(library: owner)
        XCTAssertEqual(remaining.items.map(\.receipt?.name), ["Memo.txt"])
        try receiver.discard(remaining.items, library: owner)
        XCTAssertTrue(try receiver.inbox.entries().isEmpty)
        XCTAssertEqual(try ImportQuota(in: owner.container.mainContext).used, 1)
        try await receiver.setReceiving(true, library: owner)
        XCTAssertNotEqual(try receiver.inbox.receiver()?.activation, registration.activation)
        XCTAssertEqual(try receiver.inbox.receiver()?.publicKey, registration.publicKey)
    }

    func testLockOrFailedDatabaseSaveRollsBackEveryFileAndKeepsQueue() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        let owner = setup.library, receiver = setup.receiver
        try await receiver.setReceiving(true, library: owner)
        try setup.send([("Example.txt", Data([4, 5])), ("Sample.txt", Data([9, 2]))])
        let list = try await receiver.snapshot(library: owner).items
        let initial = Set(FileStorageService.shared.getAllEncryptedFiles())
        do {
            _ = try await receiver.accept(list, library: owner, progress: { _ in setup.fixture.unlocked = false })
            XCTFail("Revoked session imported a file")
        } catch is CancellationError {}
        XCTAssertThrowsError(try receiver.discard(list, library: owner))
        do {
            try await receiver.setReceiving(false, library: owner)
            XCTFail("Revoked session changed receiving settings")
        } catch is CancellationError {}
        setup.fixture.unlocked = true
        do {
            _ = try await receiver.accept(list, library: owner, save: { _ in throw CocoaError(.fileWriteNoPermission) })
            XCTFail("Failed save was accepted")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteNoPermission) }
        XCTAssertEqual(try ImportQuota(in: owner.container.mainContext).used, 0)
        XCTAssertEqual(Set(FileStorageService.shared.getAllEncryptedFiles()), initial)
        XCTAssertEqual(try receiver.inbox.entries().count, 2)
        let saved = try await receiver.accept(list, library: owner)
        XCTAssertEqual(saved, 2)
        XCTAssertTrue(try receiver.inbox.entries().isEmpty)
    }

    func testOwnerCanPauseAfterReceiverDamageWithoutLosingPendingEnvelopes() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        let owner = setup.library, receiver = setup.receiver
        try await receiver.setReceiving(true, library: owner)
        try setup.send([("Saved.txt", Data([2, 1]))])
        let pending = try receiver.inbox.entries()
        let originalKey = try Data(contentsOf: receiver.secretFile)
        try Data().write(to: receiver.secretFile)
        do {
            _ = try await receiver.snapshot(library: owner)
            XCTFail("A damaged receiver looked healthy")
        } catch {
            XCTAssertTrue(receiver.inbox.hasRegistration)
        }
        try await receiver.setReceiving(false, library: owner)
        XCTAssertFalse(receiver.inbox.hasRegistration)
        XCTAssertThrowsError(try receiver.inbox.begin())
        XCTAssertEqual(try receiver.inbox.entries(), pending)
        try originalKey.write(to: receiver.secretFile)
        let restored = try await receiver.snapshot(library: owner)
        XCTAssertFalse(restored.enabled)
        XCTAssertEqual(restored.items.first?.receipt?.name, "Saved.txt")
    }

    func testCorruptEnvelopeAndFalseImageCannotHideOrImportOtherFiles() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        let owner = setup.library, receiver = setup.receiver
        try await receiver.setReceiving(true, library: owner)
        try setup.send([("Invalid.jpg", Data([23, 57])), ("Lost.txt", Data([2, 4])), ("OK.txt", Data([8]))])
        let items = try await receiver.snapshot(library: owner).items
        let lost = try XCTUnwrap(items.first { $0.receipt?.name == "Lost.txt" })
        try Data([0x44]).write(to: receiver.inbox.url(for: lost.entry))
        let state = try await receiver.snapshot(library: owner)
        XCTAssertEqual(state.items.filter(\.canImport).count, 2)
        XCTAssertNil(state.items.first { $0.id == lost.id }?.receipt)
        do {
            _ = try await receiver.accept(state.items.filter(\.canImport), library: owner)
            XCTFail("Invalid image was imported")
        } catch ImportError.unsupportedType {}
        XCTAssertEqual(try ImportQuota(in: owner.container.mainContext).used, 0)
        XCTAssertEqual(try receiver.inbox.entries().count, 3)
        let ok = state.items.filter { $0.receipt?.name == "OK.txt" }
        let saved = try await receiver.accept(ok, library: owner)
        XCTAssertEqual(saved, 1)
        try receiver.discard(state.items.filter { $0.receipt?.name != "OK.txt" }, library: owner)
        XCTAssertTrue(try receiver.inbox.entries().isEmpty)
    }

    func testQuotaCollisionAndDuplicateReceiptAreCheckedImmediatelyBeforeCommit() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        let owner = setup.library, receiver = setup.receiver
        try await receiver.setReceiving(true, library: owner)
        try setup.send([("One.txt", Data([1])), ("Two.txt", Data([3]))])
        let items = try await receiver.snapshot(library: owner).items
        let duplicate = try XCTUnwrap(items.first)
        let existing = try setup.fixture.media()
        existing.id = duplicate.id
        try setup.fixture.store.mainContext.save()
        let blocked = try await receiver.snapshot(library: owner)
        XCTAssertEqual(blocked.items.filter(\.imported).map(\.id), [duplicate.id])
        do {
            _ = try await receiver.accept(items, library: owner)
            XCTFail("Already committed item imported twice")
        } catch InboxFailure.changed {}
        if !AppSettings.shared.isVIP {
            for _ in 1..<74 { try setup.fixture.media() }
            do {
                _ = try await receiver.accept(blocked.items.filter(\.canImport), library: owner, progress: { _ in
                    do { try setup.fixture.media() } catch { XCTFail("Could not simulate the concurrent save") }
                })
                XCTFail("Failed to recheck available slots")
            } catch let error as ImportQuota.LimitReached { XCTAssertEqual(error.remaining, 0) }
            XCTAssertEqual(try ImportQuota(in: owner.container.mainContext).used, 75)
        }
        XCTAssertEqual(try receiver.inbox.entries().count, 2)
    }
}
