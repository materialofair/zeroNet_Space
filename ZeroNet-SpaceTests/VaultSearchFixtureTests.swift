import PDFKit
import SwiftData
import UIKit
import XCTest
@testable import ZeroNet_Space

/// The companion UI tests use only this disposable simulator and its synthetic documents.
@MainActor
final class VaultSearchFixtureTests: XCTestCase {
    func testPrepareSearchVault() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Search-Duo")
        let keychain = KeychainService.shared
        let login = "LookupTest-8613"
        let configured = keychain.isPasswordSet()
        try XCTSkipUnless(!configured || keychain.verifyPassword(login), "Requires the synthetic search vault")

        let schema = Schema([MediaItem.self, SecretNote.self, VaultFolder.self])
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = db.mainContext
        context.autosaveEnabled = false
        let mediaCount = try context.fetchCount(FetchDescriptor<MediaItem>())
        let folderCount = try context.fetchCount(FetchDescriptor<VaultFolder>())
        let noteCount = try context.fetchCount(FetchDescriptor<SecretNote>())
        if mediaCount + folderCount + noteCount > 0 {
            try XCTSkipUnless(configured && mediaCount == 2 && folderCount == 2 && noteCount == 1,
                              "Use a fresh search simulator")
            let existing = try context.fetch(FetchDescriptor<MediaItem>())
            XCTAssertEqual(Set(existing.map(\.fullFileName)), ["Counter receipt.png", "Travel policy.pdf"])
            return
        }
        let key: String
        if configured {
            key = try keychain.retrieveDataPassword(using: login)
        } else {
            key = try keychain.savePassword(login)
        }
        let travel = VaultFolder(name: "Travel", parentID: nil, module: .document)
        let claims = VaultFolder(name: "Claims", parentID: travel.id, module: .document)
        context.insert(travel)
        context.insert(claims)

        let note = SecretNote(title: "", content: "")
        let diary = DiaryDocument(id: note.id, title: "Travel diary", runs: [
            .init(text: "At the counter, I wrote down Reference "), .init(text: "7316", bold: true)
        ], updatedAt: note.modifiedAt)
        note.encryptedDiary = try DiaryStorage.shared.encrypt(diary, password: key)
        context.insert(note)

        let pdf = makePDF()
        let document = try XCTUnwrap(PDFDocument(data: pdf))
        XCTAssertEqual(document.pageCount, 3)
        for page in 0..<3 {
            let text = try XCTUnwrap(document.page(at: page)?.string)
            XCTAssertEqual(text.contains("Reference 7316"), page == 1)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try pdf.write(to: url, options: .completeFileProtection)
        let storage = FileStorageService.shared
        var paths = [String]()
        do {
            let pdfPath = try storage.saveEncryptedFile(from: url, password: key, expectedBytes: pdf.count)
            paths.append(pdfPath)
            let file = MediaItem(fileName: "Travel policy", fileExtension: ".pdf",
                                 fileSize: Int64(pdf.count), type: .document, encryptedPath: pdfPath)
            file.folderID = claims.id
            context.insert(file)
            let card = makeCard()
            let photoPath = try storage.saveEncrypted(data: EncryptionService.shared.encrypt(data: card, password: key))
            paths.append(photoPath)
            context.insert(MediaItem(fileName: "Counter receipt", fileExtension: ".png",
                                     fileSize: Int64(card.count), type: .photo, encryptedPath: photoPath,
                                     width: 1600, height: 820))
            try context.save()
        } catch {
            context.rollback()
            for path in paths { try? storage.deleteFile(path: path) }
            throw error
        }
    }

    private func makeCard() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: 1600, height: 820)
        return UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(bounds)
            ("Reference 7316" as NSString).draw(at: CGPoint(x: 145, y: 305), withAttributes: [
                .font: UIFont.systemFont(ofSize: 166, weight: .medium), .foregroundColor: UIColor.black
            ])
        }
    }

    private func makePDF() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 430, height: 720)).pdfData { renderer in
            for text in ["Travel policy", "Reference 7316", "Claim details"] {
                renderer.beginPage()
                (text as NSString).draw(at: CGPoint(x: 32, y: 66), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 36, weight: .semibold), .foregroundColor: UIColor.black
                ])
            }
        }
    }
}

extension VaultSearchFixtureTests {
    /// Separately exercise a real owner session against an in-memory library, never the UI fixture's index.
    func testSearchLifecycleAcrossMixedSourcesAndRevocation() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Search-Duo")
        try testPrepareSearchVault()
        let auth = AuthenticationViewModel()
        let originalVIP = AppSettings.shared.isVIP
        let mode = GuestModeManager.shared.currentMode
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = VaultLookup(file: path)
        let storage = FileStorageService.shared
        var created = [String]()
        let model = VaultLookupModel(worker: engine)
        defer {
            model.revoke()
            auth.logout()
            AppSettings.shared.isVIP = originalVIP
            GuestModeManager.shared.setAuthenticationMode(mode)
            for file in created { try? storage.deleteFile(path: file) }
            try? FileManager.default.removeItem(at: path)
        }
        auth.password = "LookupTest-8613"
        auth.login()
        for _ in 0..<500 where !auth.isAuthenticated { try await Task.sleep(for: .milliseconds(10)) }
        let key = try XCTUnwrap(auth.sessionPassword)
        let schema = Schema([MediaItem.self, VaultFolder.self, SecretNote.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        let db = container.mainContext
        let travel = VaultFolder(name: "Travel", parentID: nil, module: .note)
        db.insert(travel)
        var notes = [SecretNote]()
        for index in 0..<98 {
            let note = SecretNote(title: "", content: "")
            let document = DiaryDocument(id: note.id, title: "Fictional diary \(index)",
                                         runs: [.init(text: "凭证编号 "), .init(text: "SP-\(8100 + index)", bold: true)],
                                         updatedAt: note.modifiedAt)
            note.encryptedDiary = try DiaryStorage.shared.encrypt(document, password: key)
            db.insert(note)
            notes.append(note)
        }
        for (type, ext, bytes) in [(MediaType.photo, ".png", makeCard()), (.document, ".pdf", makePDF())] {
            let file = try storage.saveEncrypted(data: EncryptionService.shared.encrypt(data: bytes, password: key))
            created.append(file)
            db.insert(MediaItem(fileName: "Mixed", fileExtension: ext, fileSize: Int64(bytes.count), type: type,
                                encryptedPath: file))
        }
        try db.save()
        model.bind(auth)
        AppSettings.shared.isVIP = false
        model.start(in: db, rebuild: true)
        XCTAssertEqual(model.state, .start)
        XCTAssertEqual(model.total, 0)
        AppSettings.shared.isVIP = true
        model.start(in: db, rebuild: true)
        model.revoke()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.total, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))

        func wait(_ expected: VaultLookupModel.State) async throws {
            for _ in 0..<1500 where model.state != expected { try await Task.sleep(for: .milliseconds(15)) }
            XCTAssertEqual(model.state, expected)
        }
        model.bind(auth)
        model.start(in: db, rebuild: true)
        for _ in 0..<1000 where model.completed < 3 { try await Task.sleep(for: .milliseconds(10)) }
        model.pause()
        try await wait(.paused)
        let processed = model.completed
        XCTAssertGreaterThanOrEqual(processed, 3)
        XCTAssertLessThan(processed, 100)
        model.reset()
        model.start(in: db)
        try await wait(.paused)
        XCTAssertEqual(model.completed, processed)
        XCTAssertEqual(try VaultLookup.matches("7316", in: model.entries).count, 2)
        model.resume()
        try await wait(.ready)
        XCTAssertEqual(model.completed, 100)
        XCTAssertEqual(model.skipped, 0)
        XCTAssertNil(model.issue)
        let cases = (0..<18).map { ("SP-\(8100 + $0)", notes[$0].id) }
        for (query, id) in cases {
            let displayed = VaultLookup.sections(try VaultLookup.matches(query, in: model.entries)).flatMap { $0 }
            XCTAssertTrue(displayed.prefix(3).contains { $0.id == id })
        }
        let photo = try VaultLookup.matches("Reference", in: model.entries)
        XCTAssertTrue(photo.prefix(3).contains { $0.kind == .photo })
        let pdf = try VaultLookup.matches("7316", in: model.entries)
        XCTAssertTrue(pdf.prefix(3).contains { $0.kind == .pdf && $0.page == 2 })

        notes[0].folderID = travel.id
        notes[1].modifiedAt = notes[1].modifiedAt.addingTimeInterval(5)
        let changed = DiaryDocument(id: notes[1].id, title: "Changed", runs: [.init(text: "Revised content")],
                                    updatedAt: notes[1].modifiedAt)
        notes[1].encryptedDiary = try DiaryStorage.shared.encrypt(changed, password: key)
        db.delete(notes[2])
        try db.save()
        model.start(in: db)
        try await wait(.ready)
        XCTAssertEqual(model.completed, 99)
        XCTAssertEqual(model.folder(for: notes[0].id), "Travel")
        XCTAssertTrue(try VaultLookup.matches("SP-8101", in: model.entries).isEmpty)
        XCTAssertTrue(try VaultLookup.matches("SP-8102", in: model.entries).isEmpty)
        XCTAssertEqual(try VaultLookup.matches("Revised", in: model.entries).first?.id, changed.id)
        model.query = "SP-"
        model.search()
        GuestModeManager.shared.setAuthenticationMode(.guest)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(model.groups.isEmpty)
        GuestModeManager.shared.setAuthenticationMode(.owner)
        model.clear()
        try await wait(.start)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        XCTAssertEqual(try db.fetchCount(FetchDescriptor<SecretNote>()), 97)
        XCTAssertTrue(created.allSatisfy { storage.fileExists(path: $0) })
        model.start(in: db, rebuild: true)
        try await Task.sleep(for: .milliseconds(35))
        auth.logout()
        model.revoke()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.total, 0)
        XCTAssertTrue(model.entries.isEmpty && model.groups.isEmpty && model.query.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }
}
