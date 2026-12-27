import SwiftData
import UIKit
import XCTest
@testable import ZeroNet_Space

@MainActor
final class LivePhotoPairTests: XCTestCase {
    private func sample() throws -> LivePhotoPair {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let still = folder.appendingPathComponent("Blue.png")
        let movie = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "folder-sample", withExtension: "mp4"))
        try VisualLookupTests.image(.systemBlue).write(to: still)
        return try LivePhotoPair(still: still, movie: movie)
    }

    func testImportReadSearchExportAndCloseKeepBothOriginals() async throws {
        let pair = try sample()
        let key = UUID().uuidString
        let item = try await MediaImportService.shared.importLivePair(still: pair.still, movie: pair.movie,
                                                                      suggested: "Blue.png", password: key)
        let files = FileStorageService.shared
        defer { try? files.deleteFile(path: item.encryptedPath) }
        XCTAssertTrue(item.isLivePhoto)
        XCTAssertEqual(item.fullFileName, "Blue")
        XCTAssertEqual(item.type, .photo)
        XCTAssertEqual(item.fileSize, pair.byteCount)
        XCTAssertEqual(item.width, 600)
        XCTAssertTrue(item.thumbnailProtected)
        XCTAssertNotNil(item.thumbnailData)
        let source = files.getFileURL(for: item.encryptedPath)
        let data = try Data(contentsOf: pair.still)
        let movie = try Data(contentsOf: pair.movie)
        XCTAssertNil(try Data(contentsOf: source).range(of: data))
        XCTAssertNil(try Data(contentsOf: source).range(of: movie))
        XCTAssertEqual(try LivePhotoPair.preview(source, password: key, size: item.fileSize), data)
        XCTAssertThrowsError(try LivePhotoPair.preview(source, password: UUID().uuidString, size: item.fileSize))
        XCTAssertThrowsError(try LivePhotoPair.preview(source, password: key, size: item.fileSize - 1))
        let image = try await MediaLoaderService.shared.loadImage(from: item, password: key)
        XCTAssertGreaterThan(image.size.width, 1)
        let lookup = VaultLookup.Media(id: item.id, kind: .photo, path: item.encryptedPath, size: item.fileSize,
                                       name: item.fullFileName, live: true)
        let (hits, skipped) = try await VaultLookup.shared.similar(to: lookup, among: [], password: key, progress: { _ in })
        XCTAssertTrue(hits.isEmpty)
        XCTAssertEqual(skipped, 0)
        let service = ExportService()
        let result = await withCheckedContinuation { continuation in
            service.exportItems([item, item], password: key) { continuation.resume(returning: $0) }
        }
        let urls = try result.get()
        defer { service.cleanupExportedFiles(urls) }
        XCTAssertEqual(urls.map(\.lastPathComponent), ["Blue.png", "Blue.mov", "Blue (2).png", "Blue (2).mov"])
        XCTAssertEqual(try urls.map { try Data(contentsOf: $0) }, [data, movie, data, movie])
        let root = pair.still.deletingLastPathComponent()
        var player: LivePhotoFiles? = try LivePhotoFiles(root: root, source: source, password: key, size: item.fileSize)
        let url = try XCTUnwrap(player?.movie)
        XCTAssertEqual(try Data(contentsOf: url), movie)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(player?.photo)), data)
        player = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls[1].path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pair.still.path))
    }

    func testRestoreUsesOneSlotAndFullVaultMayRetrieveStillAndMotionSeparately() async throws {
        let source = try RecoveryFixture(), receiver = try RecoveryFixture()
        defer { source.clean(); receiver.clean() }
        let pair = try sample()
        let path = try source.resources.files.saveLivePhoto(pair, password: source.password)
        let item = MediaItem(fileName: "Blue", fileExtension: LivePhotoPair.marker,
                             fileSize: pair.byteCount, type: .photo, encryptedPath: path)
        source.store.mainContext.insert(item)
        try source.store.mainContext.save()
        let password = UUID().uuidString
        let (url, preview) = try await source.library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        XCTAssertTrue(try XCTUnwrap(preview.manifest.entries.first).isLivePhoto)
        XCTAssertEqual(preview.manifest.entries.count, 1)
        let restored = try await receiver.library.restoreBackup(url, password: password, preview: preview, selected: [item.id])
        XCTAssertEqual(restored, 1)
        XCTAssertEqual(try ImportQuota(in: receiver.store.mainContext).used, 1)
        let restoredPath = try XCTUnwrap(receiver.library.inventory().paths[item.id])
        let restoredURL = receiver.resources.files.getFileURL(for: restoredPath)
        let image = try Data(contentsOf: pair.still)
        let movie = try Data(contentsOf: pair.movie)
        XCTAssertEqual(try LivePhotoPair.preview(restoredURL, password: receiver.password, size: pair.byteCount), image)
        for _ in 1..<AppConstants.freeImportLimit { try receiver.media() }
        let result = try await receiver.library.retrieveBackup(url, password: password, preview: preview, selected: [item.id])
        defer { result.discard() }
        XCTAssertEqual(result.urls.map(\.lastPathComponent), ["Blue.png", "Blue.mov"])
        XCTAssertEqual(result.exportURL, result.directory)
        XCTAssertEqual(try result.urls.map { try Data(contentsOf: $0) }, [image, movie])
        XCTAssertEqual(try ImportQuota(in: receiver.store.mainContext).used, 75)
        let contents = try FileManager.default.contentsOfDirectory(atPath: result.directory.path)
        XCTAssertEqual(Set(contents), ["Blue.png", "Blue.mov"])
    }

    func testInvalidResourcesCannotPublishOrOverwriteAndPairsKeepTheirStems() async throws {
        let pair = try sample()
        let folder = pair.still.deletingLastPathComponent()
        let url = folder.appendingPathComponent("input")
        let existing = folder.appendingPathComponent("Still.mov")
        try Data([2]).write(to: existing)
        var package = Data()
        try pair.write { package.append($0) }
        var used = ExportService.Names()
        for data in [Data(), Data(package.prefix(10)), Data(package.dropLast()), package + Data([3]),
                     Data(package.prefix(8)) + Data(repeating: 255, count: 8) + Data(package.dropFirst(16))] {
            try data.write(to: url)
            XCTAssertThrowsError(try LivePhotoPair.extract(url, named: "Still", in: folder, used: &used))
        }
        try package.write(to: url)
        var calls = 0
        XCTAssertThrowsError(try LivePhotoPair.extract(url, named: "Interrupted", in: folder, used: &used) {
            calls += 1
            return calls > 1
        })
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Interrupted.png").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Interrupted.mov").path))
        let values = try LivePhotoPair.extract(url, named: "Still", in: folder, used: &used)
        XCTAssertEqual(values.photo.lastPathComponent, "Still (2).png")
        XCTAssertEqual(values.movie.lastPathComponent, "Still (2).mov")
        XCTAssertEqual(try Data(contentsOf: existing), Data([2]))
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: pair.movie)
        XCTAssertThrowsError(try LivePhotoPair(still: pair.still, movie: link))
        do {
            let invalid = try await MediaImportService.shared.importLivePair(still: pair.still, movie: existing,
                                                                              suggested: nil, password: "synthetic")
            try? FileStorageService.shared.deleteFile(path: invalid.encryptedPath)
            XCTFail("No still-only fallback")
        } catch LivePhotoPair.Problem.incomplete {}
    }

    /// Seed the system picker with scripts/GenerateLivePhotoFixture.swift on an empty test device.
    func testReopenPhotoKitImportAndRetrieveMatchingPairFromBackup() async throws {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]
        try XCTSkipUnless(device == "SealedPocket-Plus-Live" || device == "SealedPocket-Plus-Pair")
        let expected = URL.documentsDirectory.appendingPathComponent("ExpectedLive", isDirectory: true)
        let source = try ["Horizon.jpg", "Horizon.mov"].map { try Data(contentsOf: expected.appendingPathComponent($0)) }
        let schema = RecoveryFixture.schema
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let key = try KeychainService.shared.retrieveDataPassword(using: "Fictional-bay-4821")
        let library = OwnerLibrary(container: db, resources: .owner) { key }
        let vault = try library.inventory()
        XCTAssertEqual(vault.manifest.entries.count, 1)
        let row = try XCTUnwrap(vault.manifest.entries.first)
        XCTAssertTrue(row.isLivePhoto)
        let password = UUID().uuidString
        let (url, verified) = try await library.makeBackup(password: password)
        defer { BackupStorage.discard(url) }
        let result = try await library.retrieveBackup(url, password: password, preview: verified, selected: [row.id])
        defer { result.discard() }
        XCTAssertEqual(result.urls.map(\.pathExtension), ["jpg", "mov"])
        XCTAssertEqual(try result.urls.map { try Data(contentsOf: $0) }, source)
        let receiver = try RecoveryFixture()
        defer { receiver.clean() }
        let count = try await receiver.library.restoreBackup(url, password: password, preview: verified, selected: [row.id])
        XCTAssertEqual(count, 1)
        let restored = try XCTUnwrap(receiver.library.inventory().paths[row.id])
        let files = try LivePhotoFiles(root: receiver.root, source: receiver.resources.files.getFileURL(for: restored),
                                       password: receiver.password, size: row.size)
        XCTAssertEqual(try [files.photo, files.movie].map { try Data(contentsOf: $0) }, source)
        XCTAssertEqual(try ImportQuota(in: receiver.store.mainContext).used, 1)
    }

    func testStreamingHandlesSplitHeaderAndMultipleMovieChunks() throws {
        let pair = try sample()
        let folder = pair.still.deletingLastPathComponent()
        let source = folder.appendingPathComponent("large.mov")
        let movie = Data(repeating: 17, count: 5_242_917)
        try movie.write(to: source)
        let larger = try LivePhotoPair(still: pair.still, movie: source)
        let encrypted = folder.appendingPathComponent("chunks")
        let password = UUID().uuidString
        try EncryptionService.shared.storeOriginal(to: encrypted, password: password, size: larger.byteCount) { emit in
            try larger.write { data in
                try emit(data.prefix(2))
                try emit(data.dropFirst(2))
            }
        }
        let image = try Data(contentsOf: pair.still)
        XCTAssertEqual(try LivePhotoPair.preview(encrypted, password: password, size: larger.byteCount), image)
        let resources = try LivePhotoFiles(root: folder, source: encrypted, password: password, size: larger.byteCount)
        XCTAssertEqual(try Data(contentsOf: resources.movie), movie)
        let corrupt = try FileHandle(forWritingTo: encrypted)
        let end = try corrupt.seekToEnd()
        try corrupt.truncate(atOffset: end - 64)
        try corrupt.close()
        XCTAssertThrowsError(try LivePhotoPair.preview(encrypted, password: password, size: larger.byteCount))
    }
}
