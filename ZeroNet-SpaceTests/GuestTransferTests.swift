import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class GuestTransferTests: XCTestCase {
    func testCopyChangesKeyAndPreservesBytesInBothFormats() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("source")
        let copy = folder.appendingPathComponent("copy")
        let sourceKey = UUID().uuidString, targetKey = UUID().uuidString
        let crypto = EncryptionService.shared
        let data = Data(repeating: 113, count: 782_145)
        try data.write(to: original)
        for chunked in [false, true] {
            let input = folder.appendingPathComponent(chunked ? "stream" : "single")
            if chunked {
                try crypto.encryptFile(inputURL: original, to: input, password: sourceKey, preferredChunkSize: 262144)
            } else {
                try crypto.encrypt(data: data, password: sourceKey).write(to: input)
            }
            let before = try Data(contentsOf: input)
            XCTAssertThrowsError(try crypto.copyEncrypted(input, to: copy, from: sourceKey, using: targetKey, size: Int64(data.count + 1)))
            XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
            try crypto.copyEncrypted(input, to: copy, from: sourceKey, using: targetKey, size: Int64(data.count))
            XCTAssertEqual(try crypto.readForSearch(copy, password: targetKey, limit: data.count), data)
            XCTAssertThrowsError(try crypto.readForSearch(copy, password: sourceKey, limit: data.count))
            XCTAssertEqual(try Data(contentsOf: input), before)
            try FileManager.default.removeItem(at: copy)
        }
    }
}
