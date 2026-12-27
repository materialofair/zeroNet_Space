import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class VaultCheckTests: XCTestCase {
    func testTrueDuplicatesAcrossFoldersAndFormatsAreRecoverableAndSameSizeIsNotEnough() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let folder = VaultFolder(name: "Album", parentID: nil, module: .photo)
        fixture.store.mainContext.insert(folder)
        let bytes = Data("apples".utf8)
        let a = try fixture.media(name: "image", data: bytes)
        let b = try fixture.media(name: "copy", data: bytes, folder: folder.id, stream: true)
        let c = try fixture.media(name: "image", data: Data("oranges".utf8).prefix(6))
        let other = try fixture.media(.audio, data: bytes)
        try fixture.note()
        let report = try await fixture.library.checkLibrary()
        XCTAssertEqual(report.checked, 5)
        XCTAssertTrue(report.unreadable.isEmpty)
        XCTAssertEqual(report.duplicates.count, 1)
        XCTAssertEqual(report.savings, 6)
        XCTAssertEqual(Set(report.duplicates[0].members.map(\.id)), [a.id, b.id])
        XCTAssertFalse(VaultCheck.allowsRemoval([a.id, b.id], groups: report.duplicates))
        XCTAssertFalse(VaultCheck.allowsRemoval([other.id], groups: report.duplicates))
        XCTAssertFalse(VaultCheck.allowsRemoval([c.id], groups: report.duplicates))
        let ids = Set([b.id])
        try await fixture.library.checkRemoval(ids, in: report)
        try await fixture.library.moveToTrash(ids)
        let after = try await fixture.library.checkLibrary()
        XCTAssertTrue(after.duplicates.isEmpty)
        try await fixture.library.restoreTrash(ids)
        let restored = try await fixture.library.checkLibrary()
        XCTAssertEqual(restored.duplicates.count, 1)
    }

    func testMissingMediaAndUnreadableDiaryReportedWithoutModifyingLibrary() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let media = try fixture.media()
        try fixture.resources.files.deleteFile(path: media.encryptedPath)
        let note = try fixture.note()
        note.encryptedDiary = Data([0, 1, 2])
        try fixture.store.mainContext.save()
        try fixture.media(.document, data: Data(count: 100), stream: true)
        let report = try await fixture.library.checkLibrary()
        XCTAssertEqual(Set(report.unreadable.map(\.id)), [media.id, note.id])
        XCTAssertEqual(report.largest.map(\.size), [100])
        XCTAssertEqual(try fixture.library.inventory().manifest.entries.count, 3)
    }

    func testMissingRetainedOriginalBlocksRemovalAndLockAbortsScan() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let original = try fixture.media()
        let copy = try fixture.media()
        let report = try await fixture.library.checkLibrary()
        try fixture.resources.files.deleteFile(path: original.encryptedPath)
        do { try await fixture.library.checkRemoval([copy.id], in: report); XCTFail("Retained file missing") } catch {}
        XCTAssertTrue(fixture.resources.files.fileExists(path: copy.encryptedPath))
        do {
            _ = try await fixture.library.checkLibrary { _, _ in fixture.unlocked = false }
            XCTFail("Revoked owner session")
        } catch {}
    }
}

extension VaultCheckTests {
    func testRemovingLastRetainedCopyInAnotherWindowInvalidatesSelectionAtCommit() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let library = fixture.library
        let first = try fixture.media().id
        let second = try fixture.media().id
        let report = try await library.checkLibrary()
        let proof = try await library.checkRemoval([first], in: report)
        try await library.moveToTrash([second])
        do {
            try await library.moveToTrash([first], check: proof)
            XCTFail("The only remaining copy must stay live")
        } catch BackupProblem.changed {}
        XCTAssertEqual(try library.inventory().manifest.entries.map(\.id), [first])
        XCTAssertEqual(try library.writer().fetch(FetchDescriptor<VaultTrashItem>()).map(\.id), [second])
    }
}
