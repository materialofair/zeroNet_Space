import SwiftData
import XCTest

@testable import ZeroNet_Space

@MainActor
final class MediaFolderImportTests: XCTestCase {
    func testMixedMediaImportPersistsFolderOnlyForMatchingType() throws {
        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let guest = GuestModeManager.shared
        let settings = AppSettings.shared
        let mode = guest.currentMode
        let vip = settings.isVIP
        defer { guest.setAuthenticationMode(mode); settings.isVIP = vip }
        guest.setAuthenticationMode(.owner)
        settings.isVIP = true
        let auth = AuthenticationViewModel()
        auth.isAuthenticated = true

        let audioFolder = try VaultFolderStore(context: context).create(name: "Sessions", parentID: nil, module: .audio)
        let audio = try makeItem(.audio, extension: ".m4a")
        defer { try? FileStorageService.shared.deleteFile(path: audio.encryptedPath) }
        let video = try makeItem(.video, extension: ".mov")
        defer { try? FileStorageService.shared.deleteFile(path: video.encryptedPath) }

        try MediaImportService.persist([audio, video], in: context, folderID: audioFolder.id,
                                       authentication: auth, generation: auth.presentationGeneration)
        let readContext = ModelContext(container)
        let restored = try readContext.fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(try XCTUnwrap(restored.first { $0.id == audio.id }).folderID, audioFolder.id)
        XCTAssertNil(try XCTUnwrap(restored.first { $0.id == video.id }).folderID)
        XCTAssertTrue(FileStorageService.shared.fileExists(path: audio.encryptedPath))
        XCTAssertTrue(FileStorageService.shared.fileExists(path: video.encryptedPath))
    }

    func testImportFailsAtomicallyAfterFolderDeletionRevocationOrLock() throws {
        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let guest = GuestModeManager.shared
        let settings = AppSettings.shared
        let mode = guest.currentMode
        let vip = settings.isVIP
        defer { guest.setAuthenticationMode(mode); settings.isVIP = vip }
        guest.setAuthenticationMode(.owner)
        settings.isVIP = true
        let auth = AuthenticationViewModel()
        auth.isAuthenticated = true

        func assertRejected(destination: UUID?, generation: UUID) throws {
            let input = try makeItem(.photo, extension: ".jpg")
            let path = input.encryptedPath
            defer { try? FileStorageService.shared.deleteFile(path: path) }
            XCTAssertThrowsError(try MediaImportService.persist([input], in: context, folderID: destination,
                                                                 authentication: auth, generation: generation))
            XCTAssertFalse(FileStorageService.shared.fileExists(path: path))
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<MediaItem>()), 0)
        }

        let store = VaultFolderStore(context: context)
        let folder = try store.create(name: "Fieldwork", parentID: nil, module: .photo)
        let destination = folder.id
        settings.isVIP = false
        try assertRejected(destination: destination, generation: auth.presentationGeneration)
        settings.isVIP = true
        try store.delete(folder)
        try assertRejected(destination: destination, generation: auth.presentationGeneration)
        try assertRejected(destination: nil, generation: UUID())
        guest.setAuthenticationMode(.guest)
        try assertRejected(destination: nil, generation: auth.presentationGeneration)
    }

    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: MediaItem.self, SecretNote.self, VaultFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func makeItem(_ type: MediaType, extension ext: String) throws -> MediaItem {
        let path = try FileStorageService.shared.saveEncrypted(data: Data([1, 2, 3]))
        return MediaItem(fileName: "Sample", fileExtension: ext, fileSize: 3, type: type, encryptedPath: path)
    }
}
