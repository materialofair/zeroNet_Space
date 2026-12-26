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

    /// Run after testRestoreOnAnotherDevice. Prove that the real saved file
    /// survives a new keychain, a database reopen and actual media decoding.
    func testReadMediaAcrossDevices() async throws {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        try XCTSkipUnless(["SealedPocket-20-Receiver", "SealedPocket-20-Welcome", "SealedPocket-20-Protection"].contains(device))
        let receiving = device != "SealedPocket-20-Protection"
        let key = try KeychainService.shared.retrieveDataPassword(using: receiving ? receiver : "Sample-Protection-20")
        let schema = RecoveryFixture.schema
        let model = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = model.mainContext
        let media = try context.fetch(FetchDescriptor<MediaItem>())
        let folders = try context.fetch(FetchDescriptor<VaultFolder>())
        let notes = try context.fetch(FetchDescriptor<SecretNote>())
        XCTAssertEqual(folders.map(\.name), ["Winter trip"])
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
                if receiving { XCTAssertTrue(item.thumbnailProtected && VaultThumbnail.isSealed(preview)) }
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
        let owner = "Sample-Protection-20"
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
        try credentials.saveGuestPassword("47209513")
        let folder = VaultFolder(name: "Winter trip", parentID: nil, module: .photo)
        context.insert(folder)
        let rect = CGRect(x: 0, y: 0, width: 340, height: 215)
        let card = UIGraphicsImageRenderer(bounds: rect).pngData { renderer in
            UIColor.systemTeal.setFill()
            renderer.fill(rect)
            ("TRAIN 2042" as NSString).draw(at: CGPoint(x: 22, y: 70), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 39), .foregroundColor: UIColor.white
            ])
        }
        let pdf = UIGraphicsPDFRenderer(bounds: rect).pdfData { renderer in
            renderer.beginPage()
            ("Travel itinerary" as NSString).draw(at: CGPoint(x: 20, y: 70),
                                                  withAttributes: [.font: UIFont.systemFont(ofSize: 26)])
        }
        let video = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "folder-sample", withExtension: "mp4"))
        let audio = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: audio) }
        try autoreleasepool {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 11_025))
            buffer.frameLength = 11_025
            let samples = try XCTUnwrap(buffer.floatChannelData?[0])
            samples.initialize(repeating: 0, count: Int(buffer.frameLength))
            let file = try AVAudioFile(forWriting: audio, settings: format.settings)
            try file.write(from: buffer)
        }

        let samples: [(MediaType, String, String, Data)] = [
            (.photo, "Rail ticket", ".png", card), (.photo, "Ticket copy", ".png", card),
            (.document, "Itinerary", ".pdf", pdf), (.video, "Clip", ".mp4", try Data(contentsOf: video)),
            (.audio, "Voice memo", ".wav", try Data(contentsOf: audio))
        ]
        for (index, sample) in samples.enumerated() {
            let (type, name, ext, data) = sample
            let file = try FileStorageService.shared.saveEncrypted(data: EncryptionService.shared.encrypt(data: data, password: key))
            let media = MediaItem(fileName: name, fileExtension: ext, fileSize: Int64(data.count), type: type,
                                  encryptedPath: file, thumbnailData: type == .photo ? card : nil,
                                  createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(index * 120)))
            if index == 1 { media.folderID = folder.id }
            context.insert(media)
        }
        let note = SecretNote(title: "", content: "")
        let document = DiaryDocument(id: note.id, title: "Mountain journal",
                                     runs: [.init(text: "The early train", bold: true)],
                                     updatedAt: note.modifiedAt)
        note.encryptedDiary = try DiaryStorage.shared.encrypt(document, password: key)
        context.insert(note)
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MediaItem>()), 5)
    }
}
