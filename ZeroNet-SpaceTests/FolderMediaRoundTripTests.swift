import AVFoundation
import PDFKit
import SwiftData
import UIKit
import XCTest
@testable import ZeroNet_Space

@MainActor
final class FolderMediaRoundTripTests: XCTestCase {
    func testEncryptedPhotoVideoAndFileOpenAfterMoveAndFolderDeletion() async throws {
        let mode = GuestModeManager.shared.currentMode
        let vip = AppSettings.shared.isVIP
        defer { GuestModeManager.shared.setAuthenticationMode(mode); AppSettings.shared.isVIP = vip }
        GuestModeManager.shared.setAuthenticationMode(.owner)
        AppSettings.shared.isVIP = true
        let auth = AuthenticationViewModel()
        auth.isAuthenticated = true

        let storage = FileStorageService.shared
        let password = "Test-fixture-7391"
        let container = try ModelContainer(for: VaultFolder.self, MediaItem.self, SecretNote.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let store = VaultFolderStore(context: context)
        let rect = CGRect(x: 0, y: 0, width: 24, height: 40)
        let photo = UIGraphicsImageRenderer(bounds: rect).pngData { renderer in
            UIColor.orange.setFill()
            renderer.fill(rect)
        }
        let pdf = UIGraphicsPDFRenderer(bounds: rect).pdfData { renderer in
            renderer.beginPage()
            renderer.cgContext.fill(rect)
        }
        // A synthetic two-frame, one-second H.264 clip generated with AVAssetWriter.
        let videoURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "folder-sample", withExtension: "mp4"))
        let samples: [(MediaType, String, Data)] = [
            (.photo, ".png", photo), (.video, ".mp4", try Data(contentsOf: videoURL)), (.document, ".pdf", pdf)
        ]
        for (type, ext, original) in samples {
            let path: String
            if type == .video {
                path = try storage.saveEncryptedFile(from: videoURL, password: password)
            } else {
                path = try storage.saveEncrypted(data: EncryptionService.shared.encrypt(data: original, password: password))
            }
            defer {
                MediaLoaderService.shared.clearCache(forPath: path)
                try? storage.deleteFile(path: path)
            }
            let cipher = try storage.loadEncrypted(path: path)
            XCTAssertNotEqual(cipher, original)
            let module = try XCTUnwrap(FolderModule(rawValue: type.rawValue))
            let source = try store.create(name: "Source", parentID: nil, module: module)
            let destination = try store.create(name: "Destination", parentID: nil, module: module)
            let item = MediaItem(fileName: "roundtrip", fileExtension: ext, fileSize: Int64(original.count),
                                 type: type, encryptedPath: path)
            try MediaImportService.persist([item], in: context, folderID: source.id,
                                           authentication: auth, generation: auth.presentationGeneration)
            try store.move(media: [item], notes: [], module: module, to: destination.id)
            XCTAssertEqual(item.folderID, destination.id)
            try store.delete(destination)
            let id = item.id
            let restored = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<MediaItem>(
                predicate: #Predicate { $0.id == id }
            )).first)
            XCTAssertNil(restored.folderID)
            XCTAssertEqual(try storage.loadEncrypted(path: restored.encryptedPath), cipher)
            let decoded = try await storage.loadDecryptedDataAsync(path: restored.encryptedPath,
                                                                    password: password, preferredExtension: ext)
            XCTAssertEqual(decoded, original)
            switch type {
            case .photo:
                let image = try await MediaLoaderService.shared.loadImage(from: restored, password: password)
                XCTAssertGreaterThan(image.size.height, image.size.width)
            case .video:
                let url = try await storage.createDecryptedTempFileAsync(path: restored.encryptedPath,
                                                                          password: password, preferredExtension: ext)
                defer { try? FileManager.default.removeItem(at: url) }
                let asset = AVURLAsset(url: url)
                let playable = try await asset.load(.isPlayable)
                let duration = try await asset.load(.duration)
                XCTAssertTrue(playable)
                XCTAssertEqual(duration.seconds, 1, accuracy: 0.05)
            case .document:
                XCTAssertEqual(PDFDocument(data: decoded)?.pageCount, 1)
                let loader = ThumbnailImageLoader()
                let cover = await loader.pdfCover(for: id, path: path, password: password)
                XCTAssertNotNil(cover, "An existing PDF without stored thumbnail data has a first-page preview")
                loader.clearAll()
                let unreadable = await loader.pdfCover(for: id, path: path, password: "wrong-password")
                XCTAssertNil(unreadable, "A cleared session must not reuse its decrypted PDF cover")
            case .audio:
                XCTFail("Unexpected fixture type")
            }
        }
    }
}
