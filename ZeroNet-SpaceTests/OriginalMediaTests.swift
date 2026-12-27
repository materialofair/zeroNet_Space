import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import ZeroNet_Space

@MainActor
final class OriginalMediaTests: XCTestCase {
    private let storage = FileStorageService.shared
    private let service = MediaImportService.shared
    private let password = UUID().uuidString

    private func sample(named name: String, data: Data) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func provider(_ type: UTType, url: URL, name: String?) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { done in
            done(url, false, nil)
            return nil
        }
        return provider
    }

    private func assertOriginal(_ item: MediaItem, matches input: Data) async throws {
        XCTAssertEqual(item.fileSize, Int64(input.count))
        let output = try await storage.loadDecryptedDataAsync(
            path: item.encryptedPath, password: password, preferredExtension: item.fileExtension)
        XCTAssertEqual(output, input)
    }

    private func image(_ type: UTType, frames: Int = 1) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            data, type.identifier as CFString, frames, nil))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = type == .heic
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 96), format: format)
        for index in 0..<frames {
            let image = renderer.image { context in
                (index == 0 ? UIColor.systemBlue : UIColor.orange).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 64, height: 96))
            }
            CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testDetectLiveBundlesWithoutQueryingPhotoKitForStillImages() {
        for (type, isLive) in [("public.jpeg", false), ("public.heic", false), ("public.movie", false),
                               ("com.apple.live-photo", true), ("com.apple.live-photo-bundle", true)] {
            let picker = NSItemProvider()
            for identifier in [type, "public.jpeg"] {
                picker.registerDataRepresentation(forTypeIdentifier: identifier, visibility: .all) { done in
                    XCTFail("Checking provider types must never load a resource")
                    done(nil, ImportError.originalUnavailable)
                    return nil
                }
            }
            XCTAssertEqual(MediaImportService.offersLivePhoto(picker), isLive, type)
        }
    }

    func testPhotoPickerPreservesAlphaAnimationAndSuggestedNames() async throws {
        for (type, name, frames) in [(UTType.png, "Trip 001.PNG", 1), (.gif, "票据.gif", 2)] {
            let data = try image(type, frames: frames)
            let file = try sample(named: "provider." + type.preferredFilenameExtension!, data: data)
            let item = try await service.importOriginal(from: provider(type, url: file, name: name), password: password)
            defer { try? storage.deleteFile(path: item.encryptedPath) }
            XCTAssertEqual(item.fullFileName, name)
            XCTAssertEqual(item.type, .photo)
            XCTAssertEqual(item.width, 128)
            XCTAssertEqual(item.height, 96)
            let thumbnail = try XCTUnwrap(item.thumbnailData)
            XCTAssertTrue(item.thumbnailProtected && VaultThumbnail.isSealed(thumbnail))
            XCTAssertNil(UIImage(data: thumbnail))
            let result = await ThumbnailImageLoader.shared.storedImage(for: item.id, data: thumbnail, password: password)
            XCTAssertNotNil(result)
            let wrong = await ThumbnailImageLoader.shared.storedImage(for: item.id, data: thumbnail, password: UUID().uuidString)
            XCTAssertNil(wrong, "A cached preview must not bypass authentication")
            try await assertOriginal(item, matches: data)
        }
    }

    func testHEICSourceDoesNotGetTranscoded() async throws {
        let data = try image(.heic)
        let file = try sample(named: "source.heic", data: data)
        let item = try await service.importOriginal(
            from: provider(.heic, url: file, name: "IMG_003"), password: password)
        defer { try? storage.deleteFile(path: item.encryptedPath) }
        XCTAssertEqual(item.fullFileName.lowercased(), "img_003.heic")
        try await assertOriginal(item, matches: data)
    }

    func testPhotoPickerDoesNotUseUnsafePathsOrTrustMisleadingExtensions() async throws {
        let data = try image(.png)
        let file = try sample(named: "sample.png", data: data)
        for name in ["../outside.png", "Safe.jpg"] {
            let item = try await service.importOriginal(
                from: provider(.image, url: file, name: name), password: password)
            defer { try? storage.deleteFile(path: item.encryptedPath) }
            XCTAssertFalse(item.fullFileName.contains("/"))
            XCTAssertEqual(item.fileExtension.lowercased(), ".png")
            try await assertOriginal(item, matches: data)
        }
    }

    func testMoviePreservesContainerAndBytes() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "folder-sample", withExtension: "mp4"))
        let source = try Data(contentsOf: file)
        let item = try await service.importOriginal(
            from: provider(.mpeg4Movie, url: file, name: "DemoTrip.mp4"), password: password)
        defer { try? storage.deleteFile(path: item.encryptedPath) }
        XCTAssertEqual(item.fullFileName, "DemoTrip.mp4")
        XCTAssertEqual(item.type, .video)
        XCTAssertNotNil(item.duration)
        let thumbnail = try XCTUnwrap(item.thumbnailData)
        XCTAssertTrue(item.thumbnailProtected && VaultThumbnail.isSealed(thumbnail))
        XCTAssertNotNil(UIImage(data: try VaultThumbnail.open(thumbnail, key: password)))
        try await assertOriginal(item, matches: source)
    }

    func testUnreadableProviderCleansStagedFileAndLeavesSourceIntact() async throws {
        let invalid = Data("No image data".utf8)
        let file = try sample(named: "sample.png", data: invalid)
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("SealedPocket-Import")
        func stagedFiles() -> Set<String> {
            let paths = (try? files.subpathsOfDirectory(atPath: root.path)) ?? []
            return Set(paths.filter { $0.contains("/") })
        }
        let before = stagedFiles()
        do {
            let item = try await service.importOriginal(
                from: provider(.png, url: file, name: "bad.png"), password: password)
            try? storage.deleteFile(path: item.encryptedPath)
            XCTFail("A missing original must not be replaced with a preview")
        } catch ImportError.originalUnavailable {}
        XCTAssertEqual(try Data(contentsOf: file), invalid)
        XCTAssertEqual(stagedFiles(), before)
    }

    func testMixedBatchReportsBadInputsAndKeepsLockedPDFAndUnknownFile() async throws {
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 60, height: 90))
            .pdfData { $0.beginPage() }
        let locked = try XCTUnwrap(PDFDocument(data: pdf)?.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: UUID().uuidString,
            PDFDocumentWriteOption.userPasswordOption: UUID().uuidString
        ]))
        let inputs = try [
            sample(named: "empty.pdf", data: Data()),
            sample(named: "locked.PDF", data: locked),
            sample(named: "broken.pdf", data: Data("broken".utf8)),
            sample(named: "binary", data: Data([4, 5, 6]))
        ]
        var failures: [Int] = []
        let result = try await service.importFiles(from: inputs, password: password, onFailure: { index, error in
            failures.append(index)
            XCTAssertFalse(error.localizedDescription.isEmpty)
        })
        defer { for item in result { try? storage.deleteFile(path: item.encryptedPath) } }
        XCTAssertEqual(failures, [0, 2])
        XCTAssertEqual(result.map(\.fullFileName), ["locked.PDF", "binary"])
        try await assertOriginal(try XCTUnwrap(result.first), matches: locked)
        try await assertOriginal(try XCTUnwrap(result.last), matches: Data([4, 5, 6]))
        XCTAssertTrue(inputs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testCancelledBatchCleansUncommittedEncryptedFiles() async throws {
        let file = try sample(named: "sample.bin", data: Data([1, 2, 3]))
        let existing = Set(storage.getAllEncryptedFiles())
        let task = Task {
            _ = try await service.importFiles(from: [file, file], password: password, progress: { progress in
                if progress.current == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        do {
            try await task.value
            XCTFail("Cancellation must not silently return partial results")
        } catch is CancellationError {}
        XCTAssertEqual(Set(storage.getAllEncryptedFiles()), existing)
    }

    func testReimportOfLegacyCiphertextPreservesOriginalBytesAndName() async throws {
        let previous = UUID().uuidString
        for (name, data) in [("票据.12.PNG", try image(.png)), ("README", Data([1, 2, 3]))] {
            let cipher = try EncryptionService.shared.encrypt(data: data, password: previous)
            let file = try sample(named: name + ".encrypted", data: cipher)
            let items = try await service.importEncryptedFileWithReencryption(
                url: file, originalPassword: previous, newPassword: password)
            defer { for item in items { try? storage.deleteFile(path: item.encryptedPath) } }
            let item = try XCTUnwrap(items.first)
            XCTAssertEqual(item.fullFileName, name)
            try await assertOriginal(item, matches: data)
            XCTAssertEqual(try Data(contentsOf: file), cipher)
        }
    }

    func testReimportOfMultiChunkVideoKeepsContainerAndBytes() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "folder-sample", withExtension: "mp4"))
        var movie = try Data(contentsOf: fixture)
        // A valid ISO-BMFF free box pushes the sample over the 4 MiB chunk boundary.
        movie.append(contentsOf: [0, 64, 0, 8])
        movie.append(Data("free".utf8))
        movie.append(Data(repeating: 0x5A, count: 4 * 1024 * 1024))
        let file = try sample(named: "Trip.12.MP4", data: movie)
        let cipher = file.appendingPathExtension("ENCRYPTED")
        let previous = UUID().uuidString
        try EncryptionService.shared.encryptFile(inputURL: file, to: cipher, password: previous)
        let items = try await service.importEncryptedFileWithReencryption(
            url: cipher, originalPassword: previous, newPassword: password)
        defer { for item in items { try? storage.deleteFile(path: item.encryptedPath) } }
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.fullFileName, "Trip.12.MP4")
        XCTAssertEqual(item.type, .video)
        XCTAssertNotNil(item.duration)
        try await assertOriginal(item, matches: movie)
    }

    func testTruncatedOrCorruptStreamsCannotBecomePartialOriginals() async throws {
        let file = try sample(named: "source", data: Data(repeating: 42, count: 300_000))
        let encrypted = file.appendingPathExtension("encrypted")
        let clear = file.appendingPathExtension("clear")
        let crypto = EncryptionService.shared
        try crypto.encryptFile(inputURL: file, to: encrypted, password: password, preferredChunkSize: 262_144)
        let full = try Data(contentsOf: encrypted)
        var oversized = full
        oversized.replaceSubrange(24..<28, with: [255, 255, 255, 255])
        var tampered = full
        tampered[tampered.count - 5] ^= 1
        for bad in [Data(full.prefix(5)), Data(full.dropLast(4)), Data(full.dropLast()),
                    full + Data([42]), oversized, tampered] {
            try bad.write(to: encrypted)
            XCTAssertThrowsError(try crypto.decryptFile(inputURL: encrypted, to: clear, password: password))
            XCTAssertFalse(FileManager.default.fileExists(atPath: clear.path))
        }
        let before = Set(storage.getAllEncryptedFiles())
        try full.dropLast(4).write(to: encrypted)
        do {
            let items = try await service.importEncryptedFileWithReencryption(
                url: encrypted, originalPassword: password, newPassword: UUID().uuidString)
            for item in items { try? storage.deleteFile(path: item.encryptedPath) }
            XCTFail("A truncated stream must not be imported")
        } catch is EncryptionError {}
        XCTAssertEqual(Set(storage.getAllEncryptedFiles()), before)
    }

    func testCancelledAndWrongPasswordStreamDecryptionLeaveNoPlaintext() throws {
        let source = try sample(named: "input", data: Data(repeating: 42, count: 300_000))
        let encrypted = source.appendingPathExtension("encrypted")
        let output = source.appendingPathExtension("output")
        let crypto = EncryptionService.shared
        try crypto.encryptFile(inputURL: source, to: encrypted, password: password, preferredChunkSize: 262_144)
        var checks = 0
        XCTAssertThrowsError(try crypto.decryptFile(inputURL: encrypted, to: output, password: password) {
            checks += 1
            return checks >= 2
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertThrowsError(try crypto.decryptFile(inputURL: encrypted, to: output, password: UUID().uuidString))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(
            atPath: source.deletingLastPathComponent().path).sorted(), ["input", "input.encrypted"])
    }
}
