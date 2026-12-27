import AVFoundation
import CryptoKit
import PDFKit
import SwiftData
import UIKit
import XCTest
@testable import ZeroNet_Space

/// Only touches explicitly named disposable simulators. Never resets an existing vault.
@MainActor
final class VaultProtectionFixtureTests: XCTestCase {
    private let receiver = "Sample-Receiver-20"

    func testPrepareTwoRemainingSlots() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-20-Limit")
        let credentials = KeychainService.shared
        let schema = RecoveryFixture.schema
        let model = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = model.mainContext
        context.autosaveEnabled = false
        try XCTSkipUnless(!credentials.isPasswordSet() && (try ImportQuota(in: context).used) == 0,
                          "Only seed a fresh disposable simulator")
        let key = try credentials.savePassword(receiver)
        for index in 0..<(AppConstants.freeImportLimit - 2) {
            let data = Data("Synthetic record \(index)".utf8)
            let sealed = try EncryptionService.shared.encrypt(data: data, password: key)
            let path = try FileStorageService.shared.saveEncrypted(data: sealed)
            context.insert(MediaItem(fileName: "Local \(index)", fileExtension: ".txt", fileSize: Int64(data.count),
                                     type: .document, encryptedPath: path))
        }
        try context.save()
        XCTAssertEqual(try ImportQuota(in: context).remaining, 2)
    }

    func testReadPartialRestoreAtLimit() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-20-Limit")
        let schema = RecoveryFixture.schema
        let model = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = model.mainContext
        let key = try KeychainService.shared.retrieveDataPassword(using: receiver)
        XCTAssertEqual(try ImportQuota(in: context).used, AppConstants.freeImportLimit)
        let media = try context.fetch(FetchDescriptor<MediaItem>())
        let newItems = media.filter { !$0.fileName.hasPrefix("Local ") }
        XCTAssertEqual(Set(newItems.map(\.fullFileName)), ["Clip.mp4", "Voice memo.wav"])
        for item in media {
            let url = FileStorageService.shared.getFileURL(for: item.encryptedPath)
            try EncryptionService.shared.readOriginal(url, password: key, size: item.fileSize) { _ in }
        }
        let notes = try context.fetch(FetchDescriptor<SecretNote>())
        XCTAssertEqual(notes.count, 1)
        let diary = try DiarySource(XCTUnwrap(notes.first)).read(using: DiaryStorage.shared, key: key)
        XCTAssertEqual(diary.title, "Mountain journal")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VaultFolder>()), 0)
    }

    func testPrepareEmptyReceivingVault() throws {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        try XCTSkipUnless(["SealedPocket-20-Receiver", "SealedPocket-20-Welcome"].contains(device))
        let credentials = KeychainService.shared
        let schema = RecoveryFixture.schema
        let model = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        XCTAssertEqual(try model.mainContext.fetchCount(FetchDescriptor<MediaItem>()), 0)
        XCTAssertEqual(try model.mainContext.fetchCount(FetchDescriptor<SecretNote>()), 0)
        XCTAssertEqual(try model.mainContext.fetchCount(FetchDescriptor<VaultFolder>()), 0)
        if !credentials.isPasswordSet() { _ = try credentials.savePassword(receiver) }
        XCTAssertTrue(credentials.verifyPassword(receiver))
    }

    /// Reopen and decode the recovered media after a restore or an in-place upgrade.
    /// Devices on the pre-folder path must retain every item in the root library.
    func testReadMediaAcrossDevices() async throws {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        let receiving = ["SealedPocket-20-Receiver", "SealedPocket-20-Welcome"].contains(device)
        let beforeFolders = device == "SealedPocket-20-PreFolders"
        try XCTSkipUnless(receiving || beforeFolders || device == "SealedPocket-20-Protection")
        let key = try KeychainService.shared.retrieveDataPassword(using: receiving ? receiver : ProtectionVaultSample.owner)
        let schema = RecoveryFixture.schema
        let model = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = model.mainContext
        let media = try context.fetch(FetchDescriptor<MediaItem>())
        let folders = try context.fetch(FetchDescriptor<VaultFolder>())
        let notes = try context.fetch(FetchDescriptor<SecretNote>())
        XCTAssertEqual(folders.map(\.name), beforeFolders ? [] : ["Winter trip"])
        if beforeFolders { XCTAssertNil(notes.first?.folderID) }
        XCTAssertEqual(notes.count, 1)
        let doc = try DiarySource(XCTUnwrap(notes.first)).read(using: DiaryStorage.shared, key: key)
        XCTAssertEqual(doc.title, "Mountain journal")
        XCTAssertEqual(doc.runs.first?.text, "The early train")
        XCTAssertEqual(doc.runs.first?.bold, true)
        XCTAssertEqual(media.count, 5)
        XCTAssertEqual(Set(media.map(\.fullFileName)), ["Rail ticket.png", "Ticket copy.png", "Clip.mp4",
                                                        "Itinerary.pdf", "Voice memo.wav"])
        let storage = FileStorageService.shared
        var originalHashes = [String: String]()
        for item in media {
            XCTAssertEqual(item.folderID, item.fileName == "Ticket copy" ? folders.first?.id : nil)
            let data = try await storage.loadDecryptedDataAsync(path: item.encryptedPath,
                                                               password: key, preferredExtension: item.fileExtension)
            XCTAssertEqual(data.count, Int(item.fileSize))
            originalHashes[item.id.uuidString] = Data(SHA256.hash(data: data)).base64EncodedString()
            switch item.type {
            case .photo:
                XCTAssertNotNil(UIImage(data: data))
                let preview = try XCTUnwrap(item.thumbnailData)
                if receiving || beforeFolders {
                    XCTAssertTrue(item.thumbnailProtected && VaultThumbnail.isSealed(preview))
                }
                XCTAssertNotNil(UIImage(data: try VaultThumbnail.open(preview, key: key)))
            case .document:
                let pdf = try XCTUnwrap(PDFDocument(data: data))
                XCTAssertEqual(pdf.pageCount, 1)
                let content = try XCTUnwrap(pdf.page(at: 0)?.string)
                XCTAssertEqual(content.filter { !$0.isWhitespace }, "Travelitinerary", content)
            case .audio, .video:
                let url = try await storage.createDecryptedTempFileAsync(path: item.encryptedPath,
                                                                         password: key, preferredExtension: item.fileExtension)
                defer { try? FileManager.default.removeItem(at: url) }
                let asset = AVURLAsset(url: url)
                let playable = try await asset.load(.isPlayable)
                let length = try await asset.load(.duration)
                XCTAssertTrue(playable)
                XCTAssertGreaterThan(length.seconds, 0)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let receipt = XCTAttachment(data: try encoder.encode(originalHashes), uniformTypeIdentifier: "public.json")
        receipt.name = "synthetic-media-hashes"
        receipt.lifetime = .keepAlways
        add(receipt)
    }

    func testPrepareProtectionVault() throws {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        try XCTSkipUnless(["SealedPocket-20-Protection", "SealedPocket-Protection20-iPad"].contains(device))
        let owner = ProtectionVaultSample.owner
        let credentials = KeychainService.shared
        let configured = credentials.isPasswordSet()
        try XCTSkipUnless(!configured || credentials.verifyPassword(owner))
        let schema = RecoveryFixture.schema
        let model = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = model.mainContext
        context.autosaveEnabled = false
        let files = try context.fetchCount(FetchDescriptor<MediaItem>())
        let notes = try context.fetchCount(FetchDescriptor<SecretNote>())
        let deleted = try context.fetchCount(FetchDescriptor<VaultTrashItem>())
        if files + notes + deleted != 0 {
            try XCTSkipUnless(configured && files + notes + deleted == 6, "Requires an isolated UI fixture")
            return
        }
        let key = try configured ? credentials.retrieveDataPassword(using: owner) : credentials.savePassword(owner)
        try credentials.saveGuestPassword(ProtectionVaultSample.guest)
        let folder = VaultFolder(name: "Winter trip", parentID: nil, module: .photo)
        context.insert(folder)
        try ProtectionVaultSample.insert(into: context, key: key) { copy in
            copy.folderID = folder.id
        }
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MediaItem>()), 5)
    }
}
