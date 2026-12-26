import AVFoundation
import SwiftData
import UIKit
import XCTest
@testable import ZeroNet_Space

/// Shared with the 1.3.11 upgrade test. Use only APIs present before folders and trash.
@MainActor
final class ProtectionVaultSample {
    private init() {}

    static let owner = "Sample-Protection-20"
    static let guest = "47209513"

    static func insert(into context: ModelContext, key: String, placeDuplicatePhoto: (MediaItem) -> Void) throws {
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
            if index == 1 { placeDuplicatePhoto(media) }
            context.insert(media)
        }
        let note = SecretNote(title: "", content: "")
        let document = DiaryDocument(id: note.id, title: "Mountain journal",
                                     runs: [.init(text: "The early train", bold: true)],
                                     updatedAt: note.modifiedAt)
        note.encryptedDiary = try DiaryStorage.shared.encrypt(document, password: key)
        context.insert(note)
    }
}
