import PDFKit
import SwiftData
import UIKit
import XCTest
@testable import ZeroNet_Space

@MainActor
final class PDFReaderTests: XCTestCase {
    func testJumpInputMustIdentifyAnExistingPage() {
        for input in ["", "0", "-1", "7", "2.5", "3a", "999999999999999999999999999999"] {
            XCTAssertNil(PDFReaderView.pageNumber(from: input, pageCount: 6), input)
        }
        XCTAssertNil(PDFReaderView.pageNumber(from: "1", pageCount: 0))
        XCTAssertEqual(PDFReaderView.pageNumber(from: " １２ ", pageCount: 12), 12)
        XCTAssertEqual(PDFReaderView.pageNumber(from: "1", pageCount: 6), 1)
        XCTAssertEqual(PDFReaderView.pageNumber(from: "6", pageCount: 6), 6)
    }

    func testStartupCleanupRemovesAbandonedPDFsAndPreservesCurrentReaderAndExports() throws {
        let files = FileManager.default
        let storage = FileStorageService.shared
        let password = "PDF cleanup fixture"
        let data = makePDF(pages: 1)
        let encrypted = try storage.saveEncrypted(data: EncryptionService.shared.encrypt(data: data, password: password))
        defer { try? storage.deleteFile(path: encrypted) }
        let current = try storage.createDecryptedTempFile(path: encrypted, password: password, preferredExtension: ".PDF")
        let session = current.deletingLastPathComponent()
        let readerRoot = session.deletingLastPathComponent()
        XCTAssertEqual(readerRoot.lastPathComponent, "SealedPocket-PDFReader")
        let abandoned = readerRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let export = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer {
            for url in [current, abandoned, export] { try? files.removeItem(at: url) }
        }
        try files.createDirectory(at: abandoned, withIntermediateDirectories: true)
        try data.write(to: abandoned.appendingPathComponent("stale.pdf"))
        try data.write(to: export)

        storage.removePreviousPDFSessions()
        storage.removePreviousPDFSessions()
        XCTAssertFalse(files.fileExists(atPath: abandoned.path))
        XCTAssertEqual(try Data(contentsOf: current), data)
        XCTAssertEqual(try Data(contentsOf: export), data)
    }

    /// Seed only the explicitly named simulators so UI tests can open real, encrypted files
    /// across app launches. Re-running the fixture preserves existing test documents.
    func testPrepareReaderUIVault() throws {
        try XCTSkipUnless(["SealedPocket-PDF14", "SealedPocket-PDF14-iPad"].contains(
            ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        ))
        let keychain = KeychainService.shared
        let login = "AudioUITest-7391"
        let password: String
        if keychain.isPasswordSet() {
            try XCTSkipUnless(keychain.verifyPassword(login), "This test requires the synthetic reader vault")
            password = try keychain.retrieveDataPassword(using: login)
        } else {
            password = try keychain.savePassword(login)
        }

        let schema = Schema([MediaItem.self, SecretNote.self, VaultFolder.self])
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = db.mainContext
        let multi = makePDF(pages: 6)
        let single = makePDF(pages: 1)
        let locked = try XCTUnwrap(PDFDocument(data: single)?.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "test-owner", PDFDocumentWriteOption.userPasswordOption: "test-document-password"
        ]))
        XCTAssertEqual(PDFDocument(data: locked)?.isLocked, true)

        let fixtureFiles = [
            ("Reader test chapters", multi), ("Reader test single", single),
            ("Reader test locked", locked), ("Reader test damaged", Data("Incomplete PDF fixture".utf8))
        ]
        let existing = Set(try context.fetch(FetchDescriptor<MediaItem>()).map(\.fileName))
        for (name, data) in fixtureFiles where !existing.contains(name) {
            let path: String
            let storage = FileStorageService.shared
            if name == "Reader test chapters" {
                // A pre-existing single-blob vault record with no folder assignment.
                path = try storage.saveEncrypted(data: EncryptionService.shared.encrypt(data: data, password: password))
            } else {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
                defer { try? FileManager.default.removeItem(at: temp) }
                try data.write(to: temp)
                path = try storage.saveEncryptedFile(from: temp, password: password)
            }
            context.insert(MediaItem(fileName: name, fileExtension: ".pdf", fileSize: Int64(data.count),
                                     type: .document, encryptedPath: path))
        }
        if try context.fetch(FetchDescriptor<VaultFolder>()).allSatisfy({ $0.name != "Reader test inbox" }) {
            context.insert(VaultFolder(name: "Reader test inbox", parentID: nil, module: .document))
        }
        try context.save()
    }

    private func makePDF(pages: Int) -> Data {
        let bounds = CGRect(x: 0, y: 0, width: 430, height: 680)
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { renderer in
            for page in 1...pages {
                renderer.beginPage()
                ("Reading chapter \(page)" as NSString).draw(at: CGPoint(x: 24, y: 32), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 26, weight: .semibold)
                ])
                for line in 1...12 {
                    ("Page \(page), paragraph \(line). A line to read at different zoom levels." as NSString)
                        .draw(at: CGPoint(x: 24, y: 80 + line * 40), withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
                }
            }
        }
    }
}
