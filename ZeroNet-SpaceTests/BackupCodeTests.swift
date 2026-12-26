import XCTest
@testable import ZeroNet_Space

@MainActor
final class BackupCodeTests: XCTestCase {
    func testGroupedEntryKeepsLeadingZerosAndRejectsPartialOrAmbiguousInput() throws {
        let line = String(repeating: "012345", count: 6)
        let known = try XCTUnwrap(BackupCode(entry: line))
        XCTAssertTrue(known.accepts(known.groups.joined(separator: "-")))
        XCTAssertTrue(known.accepts(known.groups.joined(separator: " \n")))
        XCTAssertFalse(known.accepts(String(line.dropLast()) + "4"))
        XCTAssertNil(BackupCode(entry: "０" + String(line.dropFirst())))
        XCTAssertNil(BackupCode(entry: String(line.dropLast())))
        XCTAssertNil(BackupCode(entry: line + "0"))
        XCTAssertNil(BackupCode(entry: line + "A"))
        XCTAssertNil(BackupCode(entry: line + String(repeating: " ", count: 100)))
        XCTAssertNil(BackupCode(entry: ""))
    }

    func testGeneratedCodesWorkAsOrdinaryPasswordsAndOnlyOpenTheirOwnBackup() async throws {
        let fixture = try RecoveryFixture(), other = try RecoveryFixture()
        defer { fixture.clean(); other.clean() }
        let bytes = Data("Fictional route, 2042".utf8)
        let item = try fixture.media(.document, name: "Journey", data: bytes)
        let code = BackupCode()
        XCTAssertEqual(code.groups.map(\.count), Array(repeating: 6, count: 6))
        XCTAssertTrue(OwnerLibrary.validBackupPassword(code.digits))
        let (file, _) = try await fixture.library.makeBackup(password: code.digits)
        defer { BackupStorage.discard(file) }
        do {
            _ = try await other.library.verifyBackup(file, password: BackupCode().digits)
            XCTFail("A different code was accepted")
        } catch {
            XCTAssertTrue(try other.library.inventory().manifest.entries.isEmpty)
        }
        let entered = try XCTUnwrap(BackupCode(entry: code.groups.joined(separator: " ")))
        let preview = try await other.library.verifyBackup(file, password: entered.digits)
        let count = try await other.library.restoreBackup(file, password: entered.digits,
                                                           preview: preview, selected: [item.id])
        XCTAssertEqual(count, 1)
        let path = try XCTUnwrap(other.library.inventory().paths[item.id])
        let restored = try await other.resources.files.loadDecryptedDataAsync(
            path: path, password: other.password, preferredExtension: ".txt")
        XCTAssertEqual(restored, bytes)
        XCTAssertTrue(try other.library.key() != fixture.library.key())
    }
}
