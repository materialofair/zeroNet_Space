import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class BackupRetrievalTests: XCTestCase {
    func testFreeOwnerCanReadAndExportAll82OriginalsWhileOnly75FitTheVault() async throws {
        let source = try RecoveryFixture(), target = try RecoveryFixture()
        defer { source.clean(); target.clean() }
        let wasVIP = AppSettings.shared.isVIP
        defer { AppSettings.shared.isVIP = wasVIP }
        AppSettings.shared.isVIP = false
        XCTAssertEqual(AppConstants.freeImportLimit, 75)
        var contents = [String: Data]()
        for number in 1...82 {
            let name = String(format: "Coast-%03d", number)
            let bytes = Data("SealedPocket · 海岸 · \(name)\n".utf8)
            let item = try source.media(.document, name: name, data: bytes)
            item.fileExtension = ".txt"
            item.createdAt = Date(timeIntervalSinceReferenceDate: 800_000_000 - Double(number))
            contents[name + ".txt"] = bytes
        }
        try source.store.mainContext.save()
        let password = "SyntheticTrip2042"
        let (url, backup) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let attachment = XCTAttachment(contentsOfFile: url)
        attachment.name = "OverLimitFixture.spbackup"
        attachment.lifetime = .keepAlways
        add(attachment)
        let availability = try target.library.availability(for: backup)
        let all = availability.eligible
        XCTAssertEqual(all.count, 82)
        let fitting = availability.fittingSelection(all, in: backup.manifest)
        XCTAssertEqual(fitting.count, 75)
        do {
            try await target.library.restoreBackup(url, password: password, preview: backup, selected: all)
            XCTFail("Over-limit restoration must not insert any records")
        } catch let limit as ImportQuota.LimitReached { XCTAssertEqual(limit.remaining, 75) }
        XCTAssertEqual(try ImportQuota(in: target.library.writer()).used, 0)
        try await target.library.restoreBackup(url, password: password, preview: backup, selected: fitting)
        let full = try target.library.availability(for: backup)
        XCTAssertEqual(full.remaining, 0)
        XCTAssertEqual(full.eligible.count, 7)
        let matches = BackupFilter(text: "Coast-082").matches(in: backup, eligible: all)
        let last = try XCTUnwrap(matches.first)
        XCTAssertTrue(full.eligible.contains(last.id))
        let single = try await target.library.retrieveBackup(url, password: password, preview: backup, selected: [last.id])
        defer { single.discard() }
        XCTAssertEqual(single.urls.count, 1)
        XCTAssertEqual(single.exportURL, single.urls.first)
        XCTAssertEqual(single.exportURL.lastPathComponent, "Coast-082.txt")
        XCTAssertEqual(try Data(contentsOf: single.exportURL), contents["Coast-082.txt"])
        let result = try await target.library.retrieveBackup(url, password: password, preview: backup, selected: all)
        defer { result.discard() }
        XCTAssertEqual(result.urls.count, contents.count)
        XCTAssertEqual(result.exportURL, result.directory)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: result.exportURL.path).sorted(),
                       result.urls.map(\.lastPathComponent).sorted())
        for file in result.urls {
            XCTAssertEqual(try Data(contentsOf: file), contents.removeValue(forKey: file.lastPathComponent))
        }
        XCTAssertTrue(contents.isEmpty)
        XCTAssertEqual(try ImportQuota(in: target.library.writer()).used, 75)
        XCTAssertEqual(try target.library.availability(for: backup).eligible, full.eligible)
    }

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
        XCTAssertTrue(saved.exportURL.hasDirectoryPath)
        XCTAssertTrue(saved.exportURL.lastPathComponent.hasPrefix("Originals-"))
        XCTAssertEqual(Set(saved.urls.map(\.lastPathComponent)).count, 4)
        let images = try saved.urls.filter { $0.pathExtension == "jpg" }.map { try Data(contentsOf: $0) }
        XCTAssertEqual(Set(images), Set([bytes, Data("Other".utf8), Data([2, 5, 8])]))
        let diary = try XCTUnwrap(saved.urls.first { $0.pathExtension == "txt" })
        XCTAssertEqual(try String(contentsOf: diary, encoding: .utf8), "Fictional itinerary\n\nSea")
        XCTAssertEqual(try receiver.library.inventory().manifest.entries, snapshot.manifest.entries)
        XCTAssertEqual(try ImportQuota(in: receiver.store.mainContext).remaining, 0)
        let again = try await source.library.retrieveBackup(url, password: password, preview: preview, selected: ids)
        defer { again.discard() }
        XCTAssertNotEqual(saved.directory.lastPathComponent, again.directory.lastPathComponent)
        XCTAssertEqual(again.exportURL, again.directory)
        XCTAssertEqual(Set(again.urls.map(\.lastPathComponent)), Set(saved.urls.map(\.lastPathComponent)))
        saved.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.directory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.directory.deletingLastPathComponent().path))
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
