import ImageIO
import SwiftData
import UniformTypeIdentifiers
import XCTest
@testable import ZeroNet_Space

@MainActor
final class LivePhotoSelectionTests: XCTestCase {
    func testOnlyExplicitImageAndMOVSelectionCountsAsOneAndIsNeverSplit() throws {
        let directory = URL.temporaryDirectory
        let image = directory.appendingPathComponent("Photo.HEIC")
        let movie = directory.appendingPathComponent("Original.MOV")
        let selection = try LivePhotoSelection([movie, image])
        XCTAssertEqual(selection.still, image)
        XCTAssertEqual(selection.motion, movie)
        let batch = ImportBatch.livePair(selection)
        XCTAssertEqual(batch.count, 1)
        XCTAssertNil(batch.encryptedFile)
        XCTAssertEqual(batch.subset([]).count, 0)
        XCTAssertEqual(batch.subset([1]).count, 0)
        XCTAssertEqual(batch.subset([0]).count, 1)
        XCTAssertTrue(batch.name(at: 0).contains("Original.MOV"))
        XCTAssertEqual(ImportBatch.files([movie, image]).count, 2)
        XCTAssertThrowsError(try LivePhotoSelection([movie]))
        XCTAssertThrowsError(try LivePhotoSelection([movie, image, movie]))
        XCTAssertThrowsError(try LivePhotoSelection([movie, movie]))
        XCTAssertThrowsError(try LivePhotoSelection([image, image]))
        XCTAssertThrowsError(try LivePhotoSelection([image, directory.appendingPathComponent("Sample.mp4")]))
        XCTAssertThrowsError(try LivePhotoSelection([movie, XCTUnwrap(URL(string: "https://example.invalid/photo.jpg"))]))
    }

    func testUnpairedCopiesCannotUseAMatchingFilenameToCreateALivePhoto() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent("A.jpg")
        let motion = folder.appendingPathComponent("A.mov")
        try VisualLookupTests.image(.orange).write(to: image)
        try Data("Not a movie".utf8).write(to: motion)
        let pair = try LivePhotoPair(still: image, movie: motion)
        do {
            try await LivePhotoSelection.verify(pair)
            XCTFail("Missing content identifiers must not be accepted")
        } catch LivePhotoSelection.Problem.mismatch {}
        let linked = folder.appendingPathComponent("Alias.jpg")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: image)
        let choice = try LivePhotoSelection([linked, motion])
        XCTAssertThrowsError(try choice.stage(in: folder.appendingPathComponent("stage")))
    }

    /// Uses the exact originals from scripts/GenerateLivePhotoFixture.swift.
    func testImportPairedResourcesWithDifferentNamesAndRejectWrongIdentifier() async throws {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]
        try XCTSkipUnless(device == "SealedPocket-Plus-Live" || device == "SealedPocket-Plus-Pair")
        let expected = URL.documentsDirectory.appendingPathComponent("ExpectedLive")
        let image = expected.appendingPathComponent("Horizon.jpg")
        let motion = expected.appendingPathComponent("Horizon.mov")
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let renamed = folder.appendingPathComponent("Holiday.MOV")
        try FileManager.default.copyItem(at: motion, to: renamed)
        let selection = try LivePhotoSelection([renamed, image])
        let service = MediaImportService.shared
        let key = UUID().uuidString
        let item = try await service.importLiveFiles(selection, password: key)
        let storage = FileStorageService.shared
        defer { try? storage.deleteFile(path: item.encryptedPath) }
        XCTAssertTrue(item.isLivePhoto)
        let copy = try LivePhotoFiles(root: folder, source: storage.getFileURL(for: item.encryptedPath),
                                      password: key, size: item.fileSize)
        XCTAssertEqual(try Data(contentsOf: copy.photo), try Data(contentsOf: image))
        XCTAssertEqual(try Data(contentsOf: copy.movie), try Data(contentsOf: motion))

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(image as CFURL, nil))
        let wrong = folder.appendingPathComponent("Holiday.jpg")
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(wrong as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let properties = [kCGImagePropertyMakerAppleDictionary: ["17": UUID().uuidString]]
        CGImageDestinationAddImage(output, try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)),
                                   properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let mismatched = try LivePhotoSelection([wrong, renamed])
        let before = Set(storage.getAllEncryptedFiles())
        do {
            _ = try await service.importLiveFiles(mismatched, password: key)
            XCTFail("Different photo and video identifiers were accepted")
        } catch LivePhotoSelection.Problem.mismatch {}
        XCTAssertEqual(Set(storage.getAllEncryptedFiles()), before)
    }
}
