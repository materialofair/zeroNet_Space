import PDFKit
import XCTest
@testable import ZeroNet_Space

final class VaultLookupTests: XCTestCase {
    func testHundredItemsTwentyQueriesAndRealPageNumbers() throws {
        let entries = (0..<100).map { index in
            LookupEntry(id: UUID(), kind: .pdf, stamp: "\(index)", name: "Document",
                        pages: [.init(page: 2, text: "档案编号 SP-\(7100 + index) Café")])
        }
        for index in stride(from: 0, to: 100, by: 5) {
            let hits = try VaultLookup.matches(" sp-\(7100 + index) ", in: entries)
            XCTAssertEqual(hits.first?.id, entries[index].id)
            XCTAssertEqual(hits.first?.page, 2)
        }
        XCTAssertEqual(try VaultLookup.matches("ＣＡＦＥ", in: entries).count, 100)
        XCTAssertTrue(try VaultLookup.matches(" \n ", in: entries).isEmpty)
    }

    func testSearchReadsBothCipherFormatsWithoutMakingPlaintextFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let password = UUID().uuidString
        let crypto = EncryptionService.shared
        let bytes = Data(repeating: 17, count: 300_000)
        let raw = dir.appendingPathComponent("source")
        let stream = dir.appendingPathComponent("stream")
        let simple = dir.appendingPathComponent("simple")
        try bytes.write(to: raw)
        try crypto.encryptFile(inputURL: raw, to: stream, password: password, preferredChunkSize: 1024)
        try crypto.encrypt(data: bytes, password: password).write(to: simple)
        try FileManager.default.removeItem(at: raw)
        for file in [simple, stream] {
            XCTAssertEqual(try crypto.readForSearch(file, password: password, limit: bytes.count), bytes)
            XCTAssertThrowsError(try crypto.readForSearch(file, password: password, limit: bytes.count - 1))
            XCTAssertThrowsError(try crypto.readForSearch(file, password: "wrong", limit: bytes.count))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 2)
    }
}

extension VaultLookupTests {
    func testExactDiaryTitleAbovePartialMatchesAndFirstMatchingPage() throws {
        let title = "Travel policy"
        var entries = (0..<8).map { index in
            LookupEntry(id: UUID(), kind: .photo, stamp: "", name: "Card \(index)",
                        pages: [.init(page: nil, text: "My Travel policy")])
        }
        entries.append(.init(id: UUID(), kind: .pdf, stamp: "", name: "Travel policy.pdf", pages: [
            .init(page: 1, text: "Preface"), .init(page: 2, text: "Travel policy"),
            .init(page: 3, text: "Travel policy continued")
        ]))
        entries.append(.init(id: UUID(), kind: .diary, stamp: "", name: title, pages: [.init(page: nil, text: "")]))
        let hits = try VaultLookup.matches(title, in: entries)
        let displayed = VaultLookup.sections(hits).flatMap { $0 }
        XCTAssertEqual(displayed.map(\.id), hits.map(\.id))
        XCTAssertEqual(displayed.first?.kind, .diary)
        XCTAssertEqual(displayed[1].page, 2)
        XCTAssertEqual(displayed.count, 10)
    }

    func testEncryptedArchiveCorruptionAndClear() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = VaultLookup(file: url)
        let password = UUID().uuidString
        let entry = LookupEntry(id: UUID(), kind: .diary, stamp: "", name: "Unpublished title",
                                pages: [.init(page: nil, text: "Private number 7316")])
        try await engine.save(.init(entries: [entry], paused: true), password: password)
        var saved = try Data(contentsOf: url)
        for text in [entry.name, "7316", entry.id.uuidString] {
            XCTAssertNil(saved.range(of: Data(text.utf8)))
        }
        let opened = try await engine.restore(password: password)
        XCTAssertEqual(opened?.entries.first?.id, entry.id)
        XCTAssertEqual(opened?.paused, true)
        do {
            _ = try await engine.restore(password: "wrong")
            XCTFail("Wrong key must fail")
        } catch {}
        saved[saved.count - 1] ^= 1
        try saved.write(to: url)
        do {
            _ = try await engine.restore(password: password)
            XCTFail("Corrupt cache must fail closed")
        } catch {}
        try await engine.clear()
        let missing = try await engine.restore(password: password)
        XCTAssertNil(missing)
    }

    func testPDFRejectsLockedAndDamagedFilesAndCachesNoText() throws {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).pdfData { renderer in
            renderer.beginPage()
        }
        let locked = try XCTUnwrap(PDFDocument(data: data)?.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "fixture", PDFDocumentWriteOption.userPasswordOption: "fixture"
        ]))
        for bytes in [locked, Data("bad".utf8)] {
            XCTAssertThrowsError(try VaultLookup.pdf(bytes, id: UUID(), name: "unavailable.pdf", stamp: ""))
        }
        let empty = try VaultLookup.pdf(data, id: UUID(), name: "empty.pdf", stamp: "")
        XCTAssertTrue(empty.pages.isEmpty)
        XCTAssertTrue(try VaultLookup.matches("empty", in: [empty]).isEmpty)
    }
}
