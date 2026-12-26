import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class ImportReviewTests: XCTestCase {
    func testSubsetKeepsOrderAndMixedEncryptedSelectionCannotSilentlyDropItems() {
        let urls = ["a.txt", "b.jpg.ENCRYPTED", "c.pdf", "d.encrypted"].map { URL(fileURLWithPath: "/\($0)") }
        let selection = ImportBatch.files(urls)
        XCTAssertTrue(selection.needsSeparation)
        XCTAssertTrue(selection.subset([1, 3]).needsSeparation)
        XCTAssertEqual(selection.subset([1]).encryptedFile, urls[1])
        XCTAssertFalse(selection.subset([1]).needsSeparation)
        let normal = selection.subset([2, 0])
        XCTAssertNil(normal.encryptedFile)
        XCTAssertEqual(normal.name(at: 0), "a.txt")
        XCTAssertEqual(normal.name(at: 1), "c.pdf")
        XCTAssertEqual(normal.subset([]).count, 0)
    }

    func testPendingPicksDoNotSurviveLockOrCrossLogin() throws {
        let auth = AuthenticationViewModel()
        let mode = GuestModeManager.shared.currentMode
        let vip = AppSettings.shared.isVIP
        defer { GuestModeManager.shared.setAuthenticationMode(mode); AppSettings.shared.isVIP = vip }
        GuestModeManager.shared.setAuthenticationMode(.owner)
        AppSettings.shared.isVIP = false
        auth.isAuthenticated = true
        let db = try ModelContainer(for: MediaItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let viewModel = ImportViewModel()
        viewModel.configure(context: db.mainContext, auth: auth, folderID: nil) { _ in XCTFail("unexpected write") }
        let encrypted = URL(fileURLWithPath: "/sample.pdf.encrypted")
        viewModel.receive(.files([encrypted]))
        XCTAssertEqual(viewModel.selected?.encryptedFile, encrypted)
        XCTAssertFalse(viewModel.showPassword, "Do not present another sheet during picker dismissal")
        viewModel.submit()
        XCTAssertTrue(viewModel.showPassword)
        viewModel.showPassword = false
        let picks = ImportBatch.files((0..<76).map { URL(fileURLWithPath: "/test-\($0).txt") })
        viewModel.receive(picks)
        XCTAssertEqual(viewModel.selection.count, 76)
        XCTAssertFalse(viewModel.isImporting)
        viewModel.selection = [2, 17]
        viewModel.invalidate()
        viewModel.receive(picks)
        XCTAssertNil(viewModel.batch)
        XCTAssertTrue(viewModel.selection.isEmpty)
        AppSettings.shared.isVIP = true
        viewModel.receive(picks)
        viewModel.submit()
        XCTAssertNil(viewModel.batch)
        XCTAssertFalse(viewModel.isImporting)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<MediaItem>()), 0)
    }

    func testChangedSourceSizeCannotProduceUnretrievableEntry() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source) }
        try Data("changed".utf8).write(to: source)
        let files = FileStorageService.shared
        let before = Set(files.getAllEncryptedFiles())
        XCTAssertThrowsError(try files.saveEncryptedFile(from: source, password: "synthetic", expectedBytes: 3))
        XCTAssertEqual(Set(files.getAllEncryptedFiles()), before)
    }

    /// Only on a fresh, dedicated simulator paired with ImportReviewUITests.
    func testPrepareFictionalQuotaVault() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-P0-Quota-Duo")
        let keychain = KeychainService.shared
        let login = "QuotaTest-7391"
        let key: String
        if keychain.isPasswordSet() {
            try XCTSkipUnless(keychain.verifyPassword(login))
            key = try keychain.retrieveDataPassword(using: login)
        } else {
            key = try keychain.savePassword(login)
        }
        let schema = Schema([MediaItem.self, SecretNote.self, VaultFolder.self])
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = db.mainContext
        try XCTSkipUnless(context.fetchCount(FetchDescriptor<MediaItem>()) == 0, "Use a fresh quota simulator")
        for index in 0..<74 {
            let data = Data("Synthetic receipt \(index)".utf8)
            let encrypted = try EncryptionService.shared.encrypt(data: data, password: key)
            let path = try FileStorageService.shared.saveEncrypted(data: encrypted)
            context.insert(MediaItem(fileName: "Receipt \(index)", fileExtension: ".txt",
                                     fileSize: Int64(data.count), type: .document, encryptedPath: path))
        }
        try context.save()
        XCTAssertEqual(try ImportQuota(in: context).remaining, 1)
    }
}
