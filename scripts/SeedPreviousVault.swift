// Install in a disposable copy of the 1.3.11 test target only.
// This uses the original app's SwiftData store, Keychain and file writer.
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class SeedPreviousVault: XCTestCase {
    func testSeedEmptyLibrary() throws {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]
        try XCTSkipUnless(device == "SealedPocket-20-PreFolders")
        let credentials = KeychainService.shared
        let schema = Schema([MediaItem.self, SecretNote.self])
        let model = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema)])
        let context = model.mainContext
        context.autosaveEnabled = false
        guard !credentials.isPasswordSet(),
              try context.fetchCount(FetchDescriptor<MediaItem>()) == 0,
              try context.fetchCount(FetchDescriptor<SecretNote>()) == 0 else {
            XCTFail("Requires a new, empty simulator")
            return
        }
        let key = try credentials.savePassword(ProtectionVaultSample.owner)
        try credentials.saveGuestPassword(ProtectionVaultSample.guest)
        try ProtectionVaultSample.insert(into: context, key: key) { _ in }
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MediaItem>()), 5)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SecretNote>()), 1)
    }
}
