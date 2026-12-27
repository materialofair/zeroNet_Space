import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class ImportQuotaTests: XCTestCase {
    func testInventoryIncludesEveryMediaTypeButNotDiaryAndReleasesDeletedSlot() throws {
        let container = try ModelContainer(for: MediaItem.self, SecretNote.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let previous = AppSettings.shared.isVIP
        defer { AppSettings.shared.isVIP = previous }
        AppSettings.shared.isVIP = false
        XCTAssertEqual(try ImportQuota(in: context).remaining, 75)
        let types: [MediaType] = [.photo, .video, .document, .audio]
        let items = (0..<75).map { i in
            MediaItem(fileName: "sample-\(i)", fileExtension: ".dat", fileSize: 1,
                      type: types[i % 4], encryptedPath: "synthetic-\(i)")
        }
        context.insert(SecretNote(title: "demo", content: "demo"))
        for item in items.prefix(6) { context.insert(item) }
        try context.save()
        XCTAssertEqual(try ImportQuota(in: context).used, 6)
        XCTAssertNoThrow(try ImportQuota.check(additional: 69, in: context))
        XCTAssertThrowsError(try ImportQuota.check(additional: 73, in: context)) {
            XCTAssertEqual(($0 as? ImportQuota.LimitReached)?.remaining, 69)
        }
        for item in items[6..<74] { context.insert(item) }
        try context.save()
        XCTAssertNoThrow(try ImportQuota.check(additional: 1, in: context))
        XCTAssertThrowsError(try ImportQuota.check(additional: 2, in: context))
        context.insert(items[74])
        try context.save()
        XCTAssertThrowsError(try ImportQuota.check(additional: 1, in: context))
        AppSettings.shared.isVIP = true
        XCTAssertNoThrow(try ImportQuota.check(additional: 100, in: context))
        AppSettings.shared.isVIP = false
        context.delete(items[74])
        try context.save()
        XCTAssertEqual(try ImportQuota(in: context).remaining, 1)
    }

    func testOverflowAtCommitRejectsWholeBatchAndCleansCiphertext() throws {
        let container = try ModelContainer(for: MediaItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let auth = AuthenticationViewModel()
        let mode = GuestModeManager.shared.currentMode
        let vip = AppSettings.shared.isVIP
        defer { GuestModeManager.shared.setAuthenticationMode(mode); AppSettings.shared.isVIP = vip }
        GuestModeManager.shared.setAuthenticationMode(.owner)
        auth.isAuthenticated = true
        AppSettings.shared.isVIP = false
        for i in 0..<74 {
            context.insert(MediaItem(fileName: "sample", fileExtension: ".png", fileSize: 1,
                                     type: .photo, encryptedPath: "synthetic-\(i)"))
        }
        try context.save()
        let paths = try (0..<2).map { _ in try FileStorageService.shared.saveEncrypted(data: Data([1])) }
        defer { for path in paths { try? FileStorageService.shared.deleteFile(path: path) } }
        let batch = paths.map { MediaItem(fileName: "a", fileExtension: ".png", fileSize: 1,
                                          type: .photo, encryptedPath: $0) }
        XCTAssertThrowsError(try MediaImportService.persist(batch, in: context, folderID: nil,
                                                             authentication: auth, generation: auth.presentationGeneration))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MediaItem>()), 74)
        XCTAssertFalse(paths.contains { FileStorageService.shared.fileExists(path: $0) })
    }

    func testOnlyTrustedStoreResultsChangeLifetimeAccess() {
        XCTAssertNil(PurchaseManager.entitlementChange(verified: nil, uncertain: false, afterSync: false))
        XCTAssertNil(PurchaseManager.entitlementChange(verified: nil, uncertain: true, afterSync: true))
        XCTAssertEqual(PurchaseManager.entitlementChange(verified: true, uncertain: false, afterSync: false), true)
        XCTAssertEqual(PurchaseManager.entitlementChange(verified: false, uncertain: false, afterSync: false), false)
        XCTAssertEqual(PurchaseManager.entitlementChange(verified: nil, uncertain: false, afterSync: true), false)
    }
}
