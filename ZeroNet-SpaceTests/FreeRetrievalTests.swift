import XCTest
import UniformTypeIdentifiers
@testable import ZeroNet_Space

@MainActor
final class FreeRetrievalTests: XCTestCase {
    func testFreeMixedExportDoesNotOverwriteSameNamedFilesOrEscapeItsDirectory() async throws {
        let settings = AppSettings.shared
        let originalVIP = settings.isVIP
        settings.isVIP = false
        let storage = FileStorageService.shared
        let password = UUID().uuidString
        let payloads = [Data([1, 2, 3]), Data([4, 5, 6]), Data([7, 8, 9]), Data([10, 11]), Data([12])]
        let names = ["Receipt", "Receipt", "Receipt (2)", "receipt", "../Sample"]
        var items: [MediaItem] = []
        defer {
            settings.isVIP = originalVIP
            for item in items { try? storage.deleteFile(path: item.encryptedPath) }
        }
        for (index, data) in payloads.enumerated() {
            let encrypted = try EncryptionService.shared.encrypt(data: data, password: password)
            let path = try storage.saveEncrypted(data: encrypted)
            let audio = index == 4
            items.append(MediaItem(fileName: names[index], fileExtension: audio ? ".m4a" : ".pdf",
                                   fileSize: Int64(data.count), type: audio ? .audio : .document,
                                   encryptedPath: path))
        }
        let service = ExportService()
        let result = await withCheckedContinuation { continuation in
            service.exportItems(items, password: password) { continuation.resume(returning: $0) }
        }
        let urls = try result.get()
        defer { service.cleanupExportedFiles(urls) }
        XCTAssertEqual(urls.count, payloads.count)
        XCTAssertEqual(Set(urls.map { $0.lastPathComponent.lowercased() }).count, payloads.count)
        let directory = try XCTUnwrap(urls.first?.deletingLastPathComponent())
        XCTAssertEqual(directory.deletingLastPathComponent().lastPathComponent, "ZeroNetExport")
        XCTAssertEqual(urls.first?.lastPathComponent, "Receipt.pdf")
        XCTAssertEqual(urls.last?.pathExtension, "m4a")
        XCTAssertFalse(try XCTUnwrap(urls.last).lastPathComponent.hasPrefix("."))
        ExportService.cleanupAbandonedExports()
        for (url, bytes) in zip(urls, payloads) {
            XCTAssertEqual(url.standardizedFileURL.deletingLastPathComponent(), directory.standardizedFileURL)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        service.cleanupExportedFiles(urls)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testTruncatedMediaIsNeverReportedAsACompleteExport() async throws {
        let password = UUID().uuidString
        let bytes = Data(repeating: 42, count: 256 * 1024)
        let storage = FileStorageService.shared
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: fixture)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let path = try storage.saveEncryptedFile(from: fixture, password: password)
        defer { try? storage.deleteFile(path: path) }
        // Each encrypted chunk can be intact while the last complete chunk is missing.
        let item = MediaItem(fileName: "example", fileExtension: ".mov", fileSize: Int64(bytes.count + 42),
                             type: .video, encryptedPath: path)
        let service = ExportService()
        let result = await withCheckedContinuation { continuation in
            service.exportItems([item], password: password) { continuation.resume(returning: $0) }
        }
        if case .success(let urls) = result {
            service.cleanupExportedFiles(urls)
            XCTFail("A known size mismatch must never produce a partial share")
        }

        // Older records may lack a byte count. They still need a retrieval path.
        item.fileSize = 0
        let legacy = await withCheckedContinuation { continuation in
            service.exportItems([item], password: password) { continuation.resume(returning: $0) }
        }
        let urls = try legacy.get()
        defer { service.cleanupExportedFiles(urls) }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(urls.first)), bytes)
    }

    func testExternalEncryptedSourceDoesNotLeakThroughAnExport() async throws {
        let password = UUID().uuidString
        let data = Data([1, 2, 3])
        let cipher = try EncryptionService.shared.encrypt(data: data, password: password)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try cipher.write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let item = MediaItem(fileName: "sample", fileExtension: ".m4a", fileSize: Int64(data.count),
                             type: .audio, encryptedPath: outside.path)
        let service = ExportService()
        let result = await withCheckedContinuation { continuation in
            service.exportItems([item], password: password) { continuation.resume(returning: $0) }
        }
        if case .success(let urls) = result {
            service.cleanupExportedFiles(urls)
            XCTFail("Only encrypted files within app media storage may be retrieved")
        }
        XCTAssertEqual(try Data(contentsOf: outside), cipher)
    }

    func testCancellationWhileQueuedStillCallsBackWithoutExposingData() async {
        let queue = DispatchQueue(label: "synthetic-export-queued")
        queue.suspend()
        let service = ExportService(exportQueue: queue)
        let done = expectation(description: "cancelled before work started")
        let item = MediaItem(fileName: "sample", fileExtension: ".m4a", fileSize: 1, type: .audio,
                             encryptedPath: UUID().uuidString)
        service.exportItems([item], password: UUID().uuidString) { result in
            guard case .failure(.cancelled) = result else {
                XCTFail("A cancelled export must never deliver data")
                done.fulfill()
                return
            }
            done.fulfill()
        }
        service.cancelCurrentExport()
        queue.resume()
        await fulfillment(of: [done], timeout: 5)
    }

    func testPlainDiaryExportProvidesUTF8TitleBodyAndStoredAttachmentsInOrder() async throws {
        let first = Data([0xff, 0xd8, 1, 0xff, 0xd9])
        let second = Data([0xff, 0xd8, 2, 0xff, 0xd9])
        let document = DiaryDocument(id: UUID(), title: "虚构 🌿", runs: [
            .init(text: "A\n", bold: true), .init(photo: .init(jpeg: first, width: 1, height: 1)),
            .init(text: "示例", italic: true), .init(photo: .init(jpeg: second, width: 1, height: 1))
        ], updatedAt: Date())
        let providers = DiaryPDFShareSheet.fileProviders(for: document)
        XCTAssertEqual(providers.count, 3)
        XCTAssertEqual(Set(providers.compactMap(\.suggestedName)).count, 3)
        let expected = [Data("虚构 🌿\n\nA\n示例".utf8), first, second]
        for (index, provider) in providers.enumerated() {
            let type: UTType = index == 0 ? .utf8PlainText : .jpeg
            let bytes = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                    if let data { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                }
            }
            XCTAssertEqual(bytes, expected[index])
        }
    }

    func testPhotoOnlyDiaryDoesNotCreateAnEmptyTextFile() {
        let document = DiaryDocument(id: UUID(), title: "", runs: [
            .init(photo: .init(jpeg: Data([1, 2]), width: 1, height: 1))
        ], updatedAt: Date())
        let providers = DiaryPDFShareSheet.fileProviders(for: document)
        XCTAssertEqual(providers.count, 1)
        XCTAssertEqual(providers.first?.registeredTypeIdentifiers, [UTType.jpeg.identifier])
    }
}
