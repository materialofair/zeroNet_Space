
import Foundation
import SwiftData
import UIKit
import Vision
import XCTest
@testable import ZeroNet_Space

@MainActor
final class VisualLookupTests: XCTestCase {
    static func image(_ color: UIColor, offset: CGFloat = 0) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 480), format: format)
        return renderer.pngData { draw in
            color.setFill()
            draw.fill(CGRect(x: 0, y: 0, width: 600, height: 480))
            UIColor.white.setFill()
            draw.cgContext.fillEllipse(in: CGRect(x: 310 + offset, y: 50, width: 154, height: 154))
            UIColor.black.withAlphaComponent(0.25).setFill()
            draw.cgContext.beginPath()
            draw.cgContext.move(to: CGPoint(x: 0, y: 440))
            draw.cgContext.addLine(to: CGPoint(x: 223, y: 137))
            draw.cgContext.addLine(to: CGPoint(x: 600, y: 411))
            draw.cgContext.addLine(to: CGPoint(x: 600, y: 480))
            draw.cgContext.addLine(to: CGPoint(x: 0, y: 480))
            draw.cgContext.closePath()
            draw.cgContext.fillPath()
        }
    }

    func testVisionSupport() async throws {
        let data = try Self.image(.systemBlue)
        let image = try XCTUnwrap(UIImage(data: data)?.cgImage)
        let words = try VNClassifyImageRequest().supportedIdentifiers()
        XCTAssertTrue(Set(["beach", "cityscape", "sunset_sunrise", "people"]).isSubset(of: words))
        let result = try VisualAnalysis.analyze(image)
        XCTAssertFalse(result.incomplete)
        XCTAssertTrue(result.topics.contains(.blue))
        XCTAssertFalse(result.topics.contains(.portrait))
        _ = try VisualAnalysis.feature(data)
        XCTAssertThrowsError(try VisualAnalysis.feature(Data([1, 2, 3])))
    }

    func testCombinedConceptsAndExactTextOutrankVisualEstimates() throws {
        let scene = VisualAnalysis(labels: ["beach", "sky", "person", "adult", "child"], faces: 3)
        let photo = LookupEntry(id: UUID(), kind: .photo, stamp: "", name: "A", pages: [], visual: scene)
        let note = LookupEntry(id: UUID(), kind: .diary, stamp: "", name: "海边合照",
                               pages: [.init(page: nil, text: "Our pictures")])
        let receipt = LookupEntry(id: UUID(), kind: .pdf, stamp: "", name: "B",
                                  pages: [.init(page: 1, text: "海边合照")])
        XCTAssertEqual(try VaultLookup.matches("海边合照", in: [photo, note, receipt]).map(\.id),
                       [note.id, receipt.id, photo.id])
        for term in ["people on the beach", "海邊合照", "有人的海边照片", "group beach", "beach"] {
            XCTAssertEqual(try VaultLookup.matches(term, in: [photo]).first?.rank, 3, term)
        }
        for term in ["海边单人", "snow beach", "没有人", "黑猫", "adult", "child", "groupzzz", "unknown cat"] {
            XCTAssertTrue(try VaultLookup.matches(term, in: [photo]).isEmpty, term)
        }
        XCTAssertTrue(try XCTUnwrap(VisualQuery("pets")).matches([.dog]))
        XCTAssertFalse(try XCTUnwrap(VisualQuery("pets")).matches([.bird]))
        for topic in VisualTopic.allCases {
            XCTAssertTrue(try XCTUnwrap(VisualQuery(topic.title)).matches([topic]))
        }
    }

    func testLegacyCacheRequiresConsentAndEncryptedTagsAreRemovedOnDeletion() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let engine = fixture.resources.lookup
        let item = try fixture.media(name: "Summer", data: Self.image(.systemBlue))
        let source = VaultLookup.Media(id: item.id, kind: .photo, path: item.encryptedPath,
                                       size: item.fileSize, name: item.fullFileName)
        let legacy = try await engine.media(source, password: fixture.password, cached: nil)
        XCTAssertNil(legacy.visual)
        try await engine.save(.init(entries: [legacy], paused: false), password: fixture.password)
        let old = try await engine.restore(password: fixture.password)
        XCTAssertNil(old?.visualEnabled)
        let entry = try await engine.media(source, password: fixture.password, cached: legacy, visual: true)
        XCTAssertTrue(try XCTUnwrap(entry.visual).topics.contains(.blue))
        XCTAssertEqual(try VaultLookup.matches("蓝色", in: [entry]).map(\.id), [item.id])
        try await engine.save(.init(entries: [entry], paused: true, visualEnabled: true), password: fixture.password)
        let bytes = try Data(contentsOf: fixture.resources.indexURL)
        for term in ["blue", "Summer", "visualEnabled"] { XCTAssertNil(bytes.range(of: Data(term.utf8))) }
        let noConsent = try await engine.media(source, password: fixture.password, cached: entry)
        XCTAssertNil(noConsent.visual)
        try await engine.removeEntries([item.id], password: fixture.password)
        let deleted = try await engine.restore(password: fixture.password)
        XCTAssertEqual(deleted?.visualEnabled, true)
        XCTAssertEqual(deleted?.paused, true)
        XCTAssertEqual(deleted?.entries.count, 0)
        try await engine.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.resources.indexURL.path))
    }

    func testSimilarityLeavesNoFilesOrIndexAndSkipsCorruptPhotos() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let data = try Self.image(.systemBlue)
        let reference = try VisualAnalysis.feature(data)
        let same = try reference.distance(to: VisualAnalysis.feature(data))
        let similar = try reference.distance(to: VisualAnalysis.feature(Self.image(.systemBlue, offset: 10)))
        let different = try reference.distance(to: VisualAnalysis.feature(Self.image(.systemRed, offset: -196)))
        XCTAssertLessThan(same, similar)
        XCTAssertLessThan(similar, different)
        let media = try [data, Self.image(.systemRed, offset: -196), data, Data([0xFA])].map {
            let item = try fixture.media(data: $0)
            return VaultLookup.Media(id: item.id, kind: .photo, path: item.encryptedPath,
                                     size: item.fileSize, name: item.fullFileName)
        }
        let original = try fixture.library.inventory().paths
        let (hits, skipped) = try await fixture.resources.lookup.similar(
            to: media[0], among: media, password: fixture.password, progress: { _ in }
        )
        XCTAssertEqual(hits.map(\.id), [media[2].id, media[1].id])
        XCTAssertEqual(skipped, 1)
        XCTAssertEqual(try fixture.library.inventory().paths, original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.resources.indexURL.path))
    }

    func testPrepareVisualLibrary() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Plus-Scenes")
        let schema = RecoveryFixture.schema
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration.privateVault(schema: schema)])
        let context = db.mainContext
        let service = KeychainService.shared
        let login = "Fictional-bay-4821"
        if service.isPasswordSet() {
            try XCTSkipUnless(service.verifyPassword(login))
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<MediaItem>()), 3)
            return
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MediaItem>()), 0)
        let key = try service.savePassword(login)
        for (name, color, offset) in [("East", UIColor.systemBlue, CGFloat(0)),
                                      ("West", .systemBlue, 10), ("North", .systemRed, -180)] {
            let data = try Self.image(color, offset: offset)
            let path = try FileStorageService.shared.saveEncrypted(data: EncryptionService.shared.encrypt(data: data,
                                                                                                          password: key))
            let preview = try VaultThumbnail.seal(data, key: key)
            let item = MediaItem(fileName: name, fileExtension: ".png", fileSize: Int64(data.count),
                                 type: .photo, encryptedPath: path, thumbnailData: preview)
            context.insert(item)
        }
        try context.save()
    }
}
