import XCTest
@testable import ZeroNet_Space

@MainActor
final class IncomingBackupTests: XCTestCase {
    func testOnlyLocalBackupDocumentsAreOfferedAndRoutingDoesNotRequireAFileRead() throws {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("SPBACKUP")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(IncomingBackup(url)?.url, url)
        XCTAssertNotEqual(IncomingBackup(url)?.id, IncomingBackup(url)?.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        for value in [
            "https://example.invalid/something.spbackup",
            "custom:///tmp/a.spbackup",
            "file://example.invalid/tmp/a.spbackup",
            "file:///tmp/a.spbackup%00",
            "file:///tmp/../a.spbackup",
            "file:///tmp/a.spbackup/?x",
            "file:///tmp/a.spbackup?preview",
            "file:///tmp/a.spbackup#review",
            "file:///tmp/a.spbackup/",
            "file:///tmp/a.spbackup.html",
            "file:///tmp/other.zip"
        ] {
            XCTAssertNil(IncomingBackup(try XCTUnwrap(URL(string: value))), value)
        }
    }

    func testOnlyTheBackupTypeIsRegisteredAndDocumentsAreReadInPlace() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let declarations = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        XCTAssertEqual(declarations.count, 1)
        let type = "com.zeronetspace.sealedpocket.backup"
        XCTAssertEqual(declarations[0]["CFBundleTypeRole"] as? String, "Viewer")
        XCTAssertEqual(declarations[0]["LSItemContentTypes"] as? [String], [type])
        XCTAssertEqual(info["LSSupportsOpeningDocumentsInPlace"] as? Bool, true)
        XCTAssertFalse((info["UIFileSharingEnabled"] as? Bool) ?? false)
        let exported = try XCTUnwrap(info["UTExportedTypeDeclarations"] as? [[String: Any]])
        let declaration = try XCTUnwrap(exported.first { $0["UTTypeIdentifier"] as? String == type })
        let tags = try XCTUnwrap(declaration["UTTypeTagSpecification"] as? [String: Any])
        XCTAssertEqual(tags["public.filename-extension"] as? [String], [BackupStorage.fileExtension])
    }

    func testReceivedFilesStillRequireAnAuthenticatedVaultAndAnIntactRegularFile() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        try fixture.media()
        let password = UUID().uuidString
        let (url, verified) = try await fixture.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let input = try XCTUnwrap(IncomingBackup(url))
        let checked = try await fixture.library.verifyBackup(input.url, password: password)
        XCTAssertEqual(checked.fingerprint, verified.fingerprint)
        let alias = fixture.root.appendingPathComponent("NotAnArchive.spbackup")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: url)
        let bogus = try XCTUnwrap(IncomingBackup(alias))
        do {
            _ = try await fixture.library.verifyBackup(bogus.url, password: password)
            XCTFail("A document extension cannot make a symlink acceptable")
        } catch BackupProblem.invalid {}
        XCTAssertEqual(try fixture.library.inventory().manifest.entries.count, 1)
        fixture.unlocked = false
        do {
            _ = try await fixture.library.verifyBackup(input.url, password: password)
            XCTFail("A delivered document cannot unlock the owner vault")
        } catch is CancellationError {}
    }
}
