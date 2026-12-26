import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class BackupRetrievalTests: XCTestCase {
    func testFullFreeLibraryCanTakeOriginalsAndDiaryWithoutImportingOrReplacingAnything() async throws {
        let source = try RecoveryFixture(), receiver = try RecoveryFixture()
        defer { source.clean(); receiver.clean() }
        let password = UUID().uuidString
        let bytes = Data(repeating: 117, count: 1_024 * 1_024 + 51)
        try source.media(name: "Same name", data: bytes, stream: true)
        try source.media(name: "Same name", data: Data("Other".utf8))
        try source.note()
        let (url, preview) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let ids = Set(preview.manifest.entries.map(\.id))
        for _ in 0..<AppConstants.freeImportLimit { try receiver.media() }
        let snapshot = try receiver.library.inventory()
        XCTAssertEqual(try ImportQuota(in: receiver.store.mainContext).remaining, 0)
        let saved = try await receiver.library.retrieveBackup(url, password: password, preview: preview, selected: ids)
        defer { saved.discard() }
        XCTAssertEqual(saved.urls.count, 4)
        XCTAssertEqual(Set(saved.urls.map(\.lastPathComponent)).count, 4)
        let images = try saved.urls.filter { $0.pathExtension == "jpg" }.map { try Data(contentsOf: $0) }
        XCTAssertEqual(Set(images), Set([bytes, Data("Other".utf8), Data([2, 5, 8])]))
        let diary = try XCTUnwrap(saved.urls.first { $0.pathExtension == "txt" })
        XCTAssertEqual(try String(contentsOf: diary, encoding: .utf8), "Fictional itinerary\n\nSea")
        XCTAssertEqual(try receiver.library.inventory().manifest.entries, snapshot.manifest.entries)
        XCTAssertEqual(try ImportQuota(in: receiver.store.mainContext).remaining, 0)
        let again = try await source.library.retrieveBackup(url, password: password, preview: preview, selected: ids)
        defer { again.discard() }
        saved.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.directory.path))
        XCTAssertTrue(again.urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testRetrievalAuthenticatesRemainderAndRefusesMissingSelectionsLockAndStaleFile() async throws {
        let source = try RecoveryFixture()
        defer { source.clean() }
        let password = UUID().uuidString
        try source.media()
        try source.media(.audio)
        let (url, preview) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let selected: Set<UUID> = [preview.manifest.entries[0].id]
        for invalid in [Set<UUID>(), [UUID()], selected.union([UUID()])] {
            do {
                _ = try await source.library.retrieveBackup(url, password: password, preview: preview, selected: invalid)
                XCTFail("Invalid selection")
            } catch {}
        }
        do {
            _ = try await source.library.retrieveBackup(url, password: password, preview: preview, selected: selected) { step in
                if step.completed == 1 { source.unlocked = false }
            }
            XCTFail("Must revoke the last frame before handoff")
        } catch { XCTAssertFalse(source.unlocked) }
        source.unlocked = true
        let original = try Data(contentsOf: url)
        try (original + Data([1])).write(to: url)
        do {
            _ = try await source.library.retrieveBackup(url, password: password, preview: preview, selected: selected)
            XCTFail("Trailing bytes accepted")
        } catch {}
        let (another, _) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(another) }
        do {
            _ = try await source.library.retrieveBackup(another, password: password, preview: preview, selected: selected)
            XCTFail("An unrelated archive was used")
        } catch {}
    }
}
