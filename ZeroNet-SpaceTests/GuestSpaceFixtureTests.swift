import PDFKit
import SwiftData
import XCTest
@testable import ZeroNet_Space

/// Never open an existing user store. The synthetic companion to GuestSpacesUITests is disposable.
@MainActor
final class GuestSpaceFixtureTests: XCTestCase {
    private var device: String? { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] }
    private var calculator: Bool { device == "SealedPocket-Pro-Calculator-Duo" }
    private var login: String { calculator ? "18452963" : "Pocket7391" }
    private var members: [(String, String)] { [("Alpha", "94621561"), ("Beta", calculator ? "02619573" : "82619573")] }

    private func signIn(_ credential: String, with auth: AuthenticationViewModel) async throws {
        auth.password = credential
        auth.login()
        for _ in 0..<500 where !auth.isAuthenticated && auth.isProcessing {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard auth.isAuthenticated else { throw GuestCredentialError.unavailable }
    }

    private func prepare() async throws -> (AuthenticationViewModel, ModelContainer) {
        try XCTSkipUnless(calculator || device == "SealedPocket-Pro-Sandbox-Duo")
        let auth = AuthenticationViewModel()
        let keys = KeychainService.shared
        if keys.isPasswordSet() {
            try XCTSkipUnless(keys.verifyPassword(login), "Use an empty synthetic simulator")
        } else {
            try keys.savePassword(login)
        }
        try await signIn(login, with: auth)
        let key = try XCTUnwrap(auth.sessionPassword)
        AppSettings.shared.isVIP = true
        if calculator {
            try keys.saveDisguisePassword(login)
            try keys.saveGuestPassword("164358")
            UserDefaults.standard.set(true, forKey: AppConstants.UserDefaultsKeys.disguiseModeEnabled)
        }
        let schema = Schema([MediaItem.self, SecretNote.self, VaultFolder.self])
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = db.mainContext
        let store = GuestCredentials.shared
        let media = try context.fetch(FetchDescriptor<MediaItem>())
        if media.isEmpty {
            for name in ["Travel policy", "Hidden policy"] {
                let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 470, height: 640)).pdfData { renderer in
                    renderer.beginPage()
                    (name as NSString).draw(at: CGPoint(x: 28, y: 48), withAttributes: [.font: UIFont.systemFont(ofSize: 28)])
                }
                let path = try FileStorageService.shared.saveEncrypted(data: EncryptionService.shared.encrypt(data: data, password: key))
                context.insert(MediaItem(fileName: name, fileExtension: ".pdf", fileSize: Int64(data.count),
                                         type: .document, encryptedPath: path))
            }
            let note = SecretNote(title: "", content: "")
            let doc = DiaryDocument(id: note.id, title: "Owner diary", runs: [.init(text: "An imaginary trip")], updatedAt: note.modifiedAt)
            note.encryptedDiary = try DiaryStorage.shared.encrypt(doc, password: key)
            context.insert(note)
            try context.save()
        }
        let records = try GuestTransfer.inventory(in: context, auth: auth)
        let ids = Set(records.filter { $0.name == "Travel policy.pdf" || $0.name == "Owner diary" }.map(\.id))
        XCTAssertEqual(ids.count, 2)
        for (name, pin) in members where try !store.profiles().contains(where: { $0.name == name }) {
            let guest = GuestProfile(id: UUID(), name: name, enabled: true, allowImport: name == "Alpha", allowShare: name == "Alpha")
            try store.create(guest, pin: pin, ownerKey: key)
            try await GuestTransfer.assign(ids, to: guest, in: context, auth: auth)
        }
        return (auth, db)
    }

    func testPrepareSyntheticGuestSpaces() async throws {
        let (auth, _) = try await prepare()
        defer { auth.logout() }
        for profile in try GuestCredentials.shared.profiles() where members.contains(where: { $0.0 == profile.name }) {
            let rows = try GuestTransfer.inventory(profile, auth: auth)
            XCTAssertEqual(Set(rows.map(\.name)), ["Owner diary", "Travel policy.pdf"])
            let summary = try GuestTransfer.summary(profile, auth: auth)
            XCTAssertEqual(summary.assigned, 2)
            XCTAssertGreaterThan(summary.bytes, 0)
        }
    }
}

extension GuestSpaceFixtureTests {
    /// Use a separate owner store and two disposable profiles for this test. Do not change the UI seed.
    func testTwoIndependentSpacesAllLibrariesRevocationAndRecovery() async throws {
        let (auth, _) = try await prepare()
        let keys = GuestCredentials.shared
        let owner = try XCTUnwrap(auth.sessionPassword)
        let ownerStorage = FileStorageService.shared
        let a = GuestProfile(id: UUID(), name: "Test A", enabled: true, allowImport: true, allowShare: true)
        let b = GuestProfile(id: UUID(), name: "Test B", enabled: true, allowImport: false, allowShare: false)
        let pins = ["68931482", "59481263"]
        let schema = Schema([MediaItem.self, SecretNote.self, VaultFolder.self])
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = db.mainContext
        var ownerPaths = [String]()
        defer {
            auth.logout()
            for path in ownerPaths { try? ownerStorage.deleteFile(path: path) }
        }
        let secret = VaultFolder(name: "Invisible folder", parentID: nil, module: .photo)
        context.insert(secret)
        var ids = Set<UUID>()
        var samples = [String: Data]()
        for type in MediaType.allCases {
            let bytes = Data(("Fictional " + type.rawValue).utf8)
            let path = try ownerStorage.saveEncrypted(data: EncryptionService.shared.encrypt(data: bytes, password: owner))
            ownerPaths.append(path)
            let item = MediaItem(fileName: type.rawValue, fileExtension: ".bin",
                                 fileSize: Int64(bytes.count), type: type, encryptedPath: path)
            if type == .photo {
                item.folderID = secret.id
                item.thumbnailData = try VaultThumbnail.seal(Data("Preview".utf8), key: owner)
                item.thumbnailProtected = true
            }
            context.insert(item)
            ids.insert(item.id)
            samples[item.fileName] = bytes
        }
        let note = SecretNote(title: "", content: "")
        let doc = DiaryDocument(id: note.id, title: "Before", runs: [.init(text: "Fictional")], updatedAt: note.modifiedAt)
        note.encryptedDiary = try DiaryStorage.shared.encrypt(doc, password: owner)
        context.insert(note)
        ids.insert(note.id)
        try context.save()
        for (profile, pin) in zip([a,b], pins) {
            try keys.create(profile, pin: pin, ownerKey: owner)
            if profile.id == a.id {
                // A damaged diary is processed after the media. The entire batch must roll back.
                let valid = note.encryptedDiary
                note.encryptedDiary = Data([1, 2, 3])
                try context.save()
                do {
                    try await GuestTransfer.assign(ids, to: profile, in: context, auth: auth)
                    XCTFail("No partial copies may be published")
                } catch {
                    XCTAssertTrue(try GuestTransfer.inventory(profile, auth: auth).isEmpty)
                    XCTAssertTrue(try GuestWorkspace.store(profile.id).resources.files.getAllEncryptedFiles().isEmpty)
                }
                note.encryptedDiary = valid
                try context.save()
            }
            try await GuestTransfer.assign(ids, to: profile, in: context, auth: auth)
            try await GuestTransfer.assign(ids, to: profile, in: context, auth: auth)
            let rows = try GuestTransfer.inventory(profile, auth: auth)
            XCTAssertEqual(rows.count, 5)
            XCTAssertEqual(Set(rows.compactMap(\.sourceID)), ids)
            XCTAssertTrue(rows.allSatisfy { !ids.contains($0.id) && $0.path.isEmpty })
        }
        let oldGeneration = auth.presentationGeneration
        let oldIndex = VaultLookup.cacheURL
        let aRows = try GuestTransfer.inventory(a, auth: auth)
        let aNote = try XCTUnwrap(aRows.first { $0.module == .note })
        let ownerColumns = AppSettings.shared.gridColumns
        auth.logout()
        try await signIn(pins[0], with: auth)
        let keyA = try XCTUnwrap(auth.sessionPassword)
        XCTAssertFalse(auth.canPresentSensitiveResult(oldGeneration))
        XCTAssertThrowsError(try GuestTransfer.inventory(in: context, auth: auth))
        XCTAssertThrowsError(try keys.profiles())
        XCTAssertThrowsError(try VaultFolderStore(context: context).create(name: "Blocked", parentID: nil, module: .note))
        let indexA = VaultLookup.cacheURL
        XCTAssertNotEqual(oldIndex, indexA)
        let wsA = try XCTUnwrap(GuestWorkspace.active)
        let ctxA = wsA.container.mainContext
        let folder = try VaultFolderStore(context: ctxA).create(name: "A folder", parentID: nil, module: .photo)
        let files = try ctxA.fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(files.count, 4)
        for file in files {
            let url = FileStorageService.shared.getFileURL(for: file.encryptedPath)
            XCTAssertEqual(try EncryptionService.shared.readForSearch(url, password: keyA, limit: 512), samples[file.fileName])
            XCTAssertThrowsError(try EncryptionService.shared.readForSearch(url, password: owner, limit: 512))
        }
        let photo = try XCTUnwrap(files.first { $0.type == .photo })
        let thumbnail = try XCTUnwrap(photo.thumbnailData)
        XCTAssertEqual(try VaultThumbnail.open(thumbnail, key: keyA), Data("Preview".utf8))
        XCTAssertThrowsError(try VaultThumbnail.open(thumbnail, key: owner))
        try VaultFolderStore(context: ctxA).move(media: [photo], notes: [], module: .photo, to: folder.id)
        let movie = try XCTUnwrap(files.first { $0.type == .video })
        let videoPath = movie.encryptedPath
        ctxA.delete(movie)
        try ctxA.save()
        try FileStorageService.shared.deleteFile(path: videoPath)
        let edit = DiaryDocument(id: aNote.id, title: "A edited", runs: [.init(text: "Unique A text")],
                                 updatedAt: doc.updatedAt.addingTimeInterval(10))
        let cipher = try DiaryStorage.shared.encrypt(edit, password: keyA)
        try DiaryStorage.shared.commit(edit, encrypted: cipher, container: wsA.container, expectedModifiedAt: doc.updatedAt)
        try DiaryStorage.shared.writeRecovery(cipher, id: edit.recoveryID)
        func indexed(_ active: ModelContext, rejecting other: ModelContext) async throws -> VaultLookupModel {
            let model = VaultLookupModel()
            model.bind(auth)
            model.start(in: other, rebuild: true)
            XCTAssertEqual(model.state, .start)
            model.start(in: active, rebuild: true)
            for _ in 0..<1000 where model.state != .ready { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(model.state, .ready)
            XCTAssertNil(model.issue)
            return model
        }
        let searchA = try await indexed(ctxA, rejecting: context)
        let hit = try XCTUnwrap(VaultLookup.matches("Unique A text", in: searchA.entries).first)
        XCTAssertEqual(hit.id, aNote.id)
        AppSettings.shared.gridColumns = 4
        auth.logout()
        try await signIn(pins[1], with: auth)
        XCTAssertNotEqual(VaultLookup.cacheURL, indexA)
        XCTAssertFalse(GuestModeManager.shared.canShare || GuestModeManager.shared.canImport)
        XCTAssertFalse(GuestWorkspace.permits(wsA.container))
        let wsB = try XCTUnwrap(GuestWorkspace.active)
        let searchB = try await indexed(wsB.container.mainContext, rejecting: ctxA)
        XCTAssertTrue(try VaultLookup.matches("Unique A text", in: searchB.entries).isEmpty)
        XCTAssertEqual(try VaultLookup.matches("Fictional", in: searchB.entries).count, 1)
        do {
            _ = try await searchA.preview(hit)
            XCTFail("A previous session must not reopen a search result")
        } catch {}
        let bFiles = try wsB.container.mainContext.fetch(FetchDescriptor<MediaItem>())
        XCTAssertEqual(bFiles.count, 4)
        XCTAssertFalse(FileStorageService.shared.fileExists(path: wsA.resources.files.getFileURL(for: photo.encryptedPath).path))
        XCTAssertTrue(try DiaryStorage.shared.recoveries(password: XCTUnwrap(auth.sessionPassword)).isEmpty)
        XCTAssertEqual(try wsB.container.mainContext.fetchCount(FetchDescriptor<VaultFolder>()), 0)
        var denied = false
        ExportService.shared.exportItems(bFiles, password: try XCTUnwrap(auth.sessionPassword)) { result in
            if case .failure = result { denied = true }
        }
        XCTAssertTrue(denied)
        auth.logout()
        try await signIn(login, with: auth)
        XCTAssertEqual(AppSettings.shared.gridColumns, ownerColumns)
        let changed = try GuestTransfer.inventory(a, auth: auth)
        XCTAssertEqual(changed.count, 4)
        XCTAssertTrue(changed.contains { $0.name == "A edited" && $0.modified })
        XCTAssertEqual(try GuestTransfer.previewDiary(aNote.id, in: a, auth: auth).title, edit.title)
        XCTAssertThrowsError(try GuestTransfer.previewDiary(aNote.id, in: b, auth: auth))
        XCTAssertFalse(try GuestTransfer.inventory(b, auth: auth).contains { $0.modified })
        let inspected = try GuestTransfer.previewMedia(photo.id, in: a, auth: auth)
        XCTAssertThrowsError(try GuestTransfer.previewMedia(photo.id, in: b, auth: auth))
        let previewURL = try await GuestTransfer.previewFile(inspected, in: a, auth: auth)
        defer { try? FileManager.default.removeItem(at: previewURL) }
        XCTAssertEqual(try Data(contentsOf: previewURL), samples[photo.fileName])
        XCTAssertTrue(changed.contains { $0.path == "A folder" })
        XCTAssertTrue(try GuestTransfer.inventory(b, auth: auth).contains { $0.name == "Before" })
        XCTAssertEqual(try GuestTransfer.inventory(in: context, auth: auth).count, 5)
        XCTAssertTrue(ownerPaths.allSatisfy { ownerStorage.fileExists(path: $0) })
        var unfinished = edit
        unfinished.title = "Recovered edits"
        unfinished.recoveryID = UUID()
        let recovery = wsA.resources.diary
        try recovery.writeRecovery(recovery.encrypt(unfinished, password: keyA), id: unfinished.recoveryID)
        do {
            try await GuestTransfer.revoke([aNote.id], from: a, auth: auth)
            XCTFail("A pending edit must block removal")
        } catch is GuestTransfer.PendingDiary {}
        XCTAssertEqual(try recovery.recoveries(password: keyA).count, 2)
        try recovery.removeRecovery(unfinished.recoveryID)
        unfinished.id = UUID()
        try recovery.writeRecovery(recovery.encrypt(unfinished, password: keyA), id: unfinished.recoveryID)
        do {
            try await GuestTransfer.delete(a, auth: auth)
            XCTFail("An unsaved new entry must block removal")
        } catch is GuestTransfer.PendingDiary {}
        XCTAssertNotNil(try keys.unlock(pin: pins[0]))
        XCTAssertTrue(try GuestTransfer.inventory(a, auth: auth).contains { $0.id == unfinished.id })
        try recovery.removeRecovery(unfinished.recoveryID)
        try await GuestTransfer.keep([aNote.id], from: a, in: context, auth: auth)
        XCTAssertTrue(try GuestTransfer.inventory(in: context, auth: auth).contains { $0.name == "A edited" })
        try await GuestTransfer.revoke([aNote.id], from: a, auth: auth)
        XCTAssertTrue(try wsA.resources.diary.recoveries(password: keyA).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: indexA.path))
        XCTAssertEqual(try GuestTransfer.inventory(a, auth: auth).count, 3)
        XCTAssertEqual(try GuestTransfer.inventory(b, auth: auth).count, 5)
        XCTAssertThrowsError(try GuestWorkspace.retire(a.id) { throw CocoaError(.fileWriteNoPermission) })
        XCTAssertEqual(try GuestTransfer.inventory(a, auth: auth).count, 3)
        for profile in [a,b] {
            try await GuestTransfer.delete(profile, auth: auth)
            XCTAssertFalse(FileManager.default.fileExists(atPath: GuestWorkspace.directory(profile.id).path))
        }
        XCTAssertTrue(ownerPaths.allSatisfy { ownerStorage.fileExists(path: $0) })
    }
}
