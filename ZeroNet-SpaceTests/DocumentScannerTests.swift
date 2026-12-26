import PDFKit
import SwiftData
import UIKit
import XCTest
@testable import ZeroNet_Space

@MainActor
final class DocumentScannerTests: XCTestCase {
    private func page(_ text: String, landscape: Bool = true) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let rect = CGRect(x: 0, y: 0, width: landscape ? 1_500 : 1_000, height: landscape ? 900 : 1_400)
        return UIGraphicsImageRenderer(bounds: rect, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(rect)
            (text as NSString).draw(at: CGPoint(x: 75, y: 300), withAttributes: [
                .font: UIFont.systemFont(ofSize: 145, weight: .medium), .foregroundColor: UIColor.black
            ])
        }
    }

    private func draft(_ root: URL) throws -> CameraDraft {
        try CameraDraft(pageCount: 2, root: root) { index in
            index == 0 ? page("Market", landscape: false) : page("Invoice 7316")
        }
    }

    func testProtectedMultiPageSingleSlotImportAndOptInPageRecognition() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        var copy: CameraDraft? = try draft(fixture.root)
        let file = try XCTUnwrap(copy?.file)
        let original = try Data(contentsOf: file)
        let pdf = try XCTUnwrap(PDFDocument(data: original))
        XCTAssertEqual(pdf.pageCount, 2)
        let first = try XCTUnwrap(pdf.page(at: 0)?.bounds(for: .mediaBox))
        let second = try XCTUnwrap(pdf.page(at: 1)?.bounds(for: .mediaBox))
        XCTAssertLessThan(first.width, first.height)
        XCTAssertGreaterThan(second.width, second.height)
        XCTAssertTrue((pdf.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let items = try await MediaImportService.shared.importFiles(from: [file], password: fixture.password)
        defer { for item in items { try? FileStorageService.shared.deleteFile(path: item.encryptedPath) } }
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertTrue(item.isPDFDocument)
        let context = fixture.store.mainContext
        context.insert(item)
        try context.save()
        XCTAssertEqual(try ImportQuota(in: context).used, 1)
        copy = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let indexFile = fixture.root.appendingPathComponent("local.index")
        let index = VaultLookup(file: indexFile)
        let input = VaultLookup.Media(id: item.id, kind: .pdf, path: item.encryptedPath,
                                      size: item.fileSize, name: item.fullFileName)
        let pdfData = try await index.pdfData(path: item.encryptedPath, password: fixture.password, size: item.fileSize)
        XCTAssertEqual(pdfData, original)
        let before = try await index.media(input, password: fixture.password, cached: nil)
        XCTAssertTrue(before.pages.isEmpty)
        let scanned = try await index.media(input, password: fixture.password, cached: before, scans: true)
        XCTAssertFalse(scanned.partial)
        let hits = try VaultLookup.matches("7316", in: [scanned])
        XCTAssertEqual(hits.first?.page, 2, "\(scanned.pages)")
        XCTAssertEqual(try VaultLookup.matches("Market", in: [scanned]).first?.page, 1)
        try await index.save(.init(entries: [scanned], paused: false, scanEnabled: true), password: fixture.password)
        let cipher = try Data(contentsOf: indexFile)
        XCTAssertNil(cipher.range(of: Data("7316".utf8)))
        let opened = try await index.restore(password: fixture.password)
        XCTAssertEqual(opened?.scanEnabled, true)
        let reused = try await index.media(input, password: fixture.password, cached: opened?.entries.first,
                                           cachedOnly: true, scans: true)
        XCTAssertEqual(reused.stamp, scanned.stamp)
        let off = try await index.media(input, password: fixture.password, cached: reused)
        XCTAssertTrue(off.pages.isEmpty)
        XCTAssertNotEqual(off.stamp, scanned.stamp)
        XCTAssertEqual(off.stamp, before.stamp)
    }

    func testDiaryImageRequiresConsentAndUnreadablePhotoKeepsTypedWords() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let id = UUID()
        let date = Date()
        let image = try XCTUnwrap(page("Deposit 9284").jpegData(compressionQuality: 0.9))
        let doc = DiaryDocument(id: id, title: "Travel", runs: [
            .init(text: "Receipt kept"),
            .init(photo: .init(jpeg: image, width: 1_500, height: 900)),
            .init(photo: .init(jpeg: Data([1, 2]), width: 1, height: 1))
        ], updatedAt: date)
        let cipher = try DiaryStorage.shared.encrypt(doc, password: fixture.password)
        let input = VaultLookup.Diary(id: id, updated: date, title: "", content: "", cipher: cipher)
        let engine = fixture.resources.lookup
        let plain = try await engine.diary(input, password: fixture.password)
        XCTAssertTrue(try VaultLookup.matches("9284", in: [plain]).isEmpty)
        XCTAssertFalse(plain.partial)
        let enhanced = try await engine.diary(input, password: fixture.password, scans: true)
        XCTAssertTrue(enhanced.partial)
        XCTAssertNotEqual(enhanced.stamp, plain.stamp)
        XCTAssertEqual(try VaultLookup.matches("9284", in: [enhanced]).first?.id, id)
        XCTAssertEqual(try VaultLookup.matches("Receipt kept", in: [enhanced]).first?.id, id)
        let retained = LookupEntry(id: UUID(), kind: .diary, stamp: "fresh", name: "Visible", pages: [])
        try await engine.save(.init(entries: [enhanced, retained], paused: true, visualEnabled: true,
                                    scanEnabled: true), password: fixture.password)
        try await engine.removeEntries([id], password: fixture.password)
        let saved = try await engine.restore(password: fixture.password)
        XCTAssertEqual(saved?.entries.map(\.id), [retained.id])
        XCTAssertEqual(saved?.scanEnabled, true)
        XCTAssertEqual(saved?.visualEnabled, true)
        XCTAssertEqual(saved?.paused, true)
    }

    func testInvalidOrInterruptedScanReleasesDraftWithoutKeepingPartialPDF() throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let directory = fixture.root.appendingPathComponent("Incoming")
        for count in [0, CameraDraft.pageLimit + 1] {
            XCTAssertThrowsError(try CameraDraft(pageCount: count, root: directory) { _ in
                XCTFail("Invalid scan read a page")
                return UIImage()
            })
        }
        XCTAssertThrowsError(try CameraDraft(pageCount: 2, root: directory) { index in
            if index == 1 { throw CancellationError() }
            return page("First")
        }) { error in XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        XCTAssertThrowsError(try CameraDraft(folder: directory, name: "../outside") { _ in
            XCTFail("Invalid destination was used")
        })
    }

    func testPrepareSearchableScan() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Plus-Scans")
        let schema = RecoveryFixture.schema
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = db.mainContext
        let credentials = KeychainService.shared
        let login = "Fictional-bay-4821"
        if credentials.isPasswordSet() {
            try XCTSkipUnless(credentials.verifyPassword(login))
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<MediaItem>()), 1)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<SecretNote>()), 1)
            return
        }
        try XCTSkipUnless(try context.fetchCount(FetchDescriptor<MediaItem>()) == 0 &&
                          context.fetchCount(FetchDescriptor<SecretNote>()) == 0)
        let key = try credentials.savePassword(login)
        let pdf = try draft(URL.temporaryDirectory)
        let bytes = try Data(contentsOf: pdf.file)
        let path = try FileStorageService.shared.saveEncrypted(data: EncryptionService.shared.encrypt(data: bytes, password: key))
        let file = MediaItem(fileName: "Market visit", fileExtension: ".pdf", fileSize: Int64(bytes.count),
                             type: .document, encryptedPath: path)
        let image = try XCTUnwrap(page("Invoice 7316").jpegData(compressionQuality: 0.9))
        let note = SecretNote(title: "", content: "")
        let document = DiaryDocument(id: note.id, title: "Travel expenses", runs: [
            .init(text: "Claims"), .init(photo: .init(jpeg: image, width: 1_500, height: 900))
        ], updatedAt: note.modifiedAt)
        note.encryptedDiary = try DiaryStorage.shared.encrypt(document, password: key)
        context.insert(note)
        context.insert(file)
        try context.save()
    }
}
