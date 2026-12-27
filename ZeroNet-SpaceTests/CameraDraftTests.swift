
import UIKit
import XCTest
@testable import ZeroNet_Space

@MainActor
final class CameraDraftTests: XCTestCase {
    func testPhotoAndVideoUseProtectedDraftsAndReleaseOnlyTheirOwnCopies() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "folder-sample", withExtension: "mp4"))
        let data = try VisualLookupTests.image(.systemBlue)
        let original = try XCTUnwrap(UIImage(data: data))
        var photo: CameraDraft? = try CameraDraft(image: original, root: root)
        var video: CameraDraft? = try CameraDraft(video: source, root: root)
        let first = try XCTUnwrap(photo?.file)
        let second = try XCTUnwrap(video?.file)
        XCTAssertNotNil(UIImage(contentsOfFile: first.path))
        XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: second))
        XCTAssertNotEqual(first.deletingLastPathComponent(), second.deletingLastPathComponent())
        let key = UUID().uuidString
        let vault = MediaImportService.shared
        let items = try await vault.importFiles(from: [first, second], password: key)
        defer { for item in items { try? FileStorageService.shared.deleteFile(path: item.encryptedPath) } }
        XCTAssertEqual(items.map(\.type), [.photo, .video])
        for (item, input) in zip(items, [first, second]) {
            let reader = try await FileStorageService.shared.loadDecryptedDataAsync(
                path: item.encryptedPath, password: key, preferredExtension: item.fileExtension)
            XCTAssertEqual(reader, try Data(contentsOf: input))
        }
        photo = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        video = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testInvalidCameraVideoCannotFollowSymbolicLinkOrAcceptAnEmptyMovie() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = root.appendingPathComponent("empty.mov")
        try Data().write(to: empty)
        XCTAssertThrowsError(try CameraDraft(video: empty, root: root))
        let link = root.appendingPathComponent("video.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: empty)
        try Data([0x01]).write(to: empty)
        XCTAssertThrowsError(try CameraDraft(video: link, root: root))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2)
    }
}
