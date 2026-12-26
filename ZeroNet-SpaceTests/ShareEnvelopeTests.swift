import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

final class ShareEnvelopeTests: XCTestCase {
    private func temporary() throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testOnlyReceiverCanOpenNameAndMultiChunkContentsAndNeverOverwrite() throws {
        let dir = try temporary()
        let input = dir.appendingPathComponent("original")
        let sealed = dir.appendingPathComponent("synthetic.sealed")
        let name = "Fictional — sample 2026.txt"
        let data = Data(repeating: 87, count: 2 * 1_024 * 1_024 + 193)
        try data.write(to: input)
        let key = ShareEnvelope.PrivateKey()
        let id = UUID()
        try ShareEnvelope.seal(input, name: name, id: id, for: key.publicKey.rawRepresentation, to: sealed) { false }
        let cipher = try Data(contentsOf: sealed)
        XCTAssertNil(cipher.range(of: Data(name.utf8)))
        XCTAssertNil(cipher.range(of: data.prefix(256)))
        XCTAssertNil(cipher.range(of: key.rawRepresentation))
        XCTAssertThrowsError(try ShareEnvelope.open(sealed, id: id, key: .init()))
        XCTAssertThrowsError(try ShareEnvelope.open(sealed, id: UUID(), key: key))
        let receipt = try ShareEnvelope.open(sealed, id: id, key: key)
        XCTAssertEqual(receipt.bytes, data.count)
        XCTAssertEqual(receipt.name, name)
        let file = dir.appendingPathComponent(name)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        _ = try ShareEnvelope.open(sealed, id: id, key: key, into: dir, expected: receipt)
        XCTAssertEqual(try Data(contentsOf: file), data)
        try Data([81]).write(to: file)
        XCTAssertThrowsError(try ShareEnvelope.open(sealed, id: id, key: key, into: dir))
        XCTAssertEqual(try Data(contentsOf: file), Data([81]))
    }

    func testDamagedContentChangedReceiptAndTruncationLeaveNoPlaintext() throws {
        let dir = try temporary()
        let input = dir.appendingPathComponent("original")
        let sealed = dir.appendingPathComponent("synthetic.sealed")
        let file = dir.appendingPathComponent("Travel.png")
        let key = ShareEnvelope.PrivateKey()
        try Data(repeating: 36, count: 1_048_598).write(to: input)
        let id = UUID()
        try ShareEnvelope.seal(input, name: "Travel.png", id: id, for: key.publicKey.rawRepresentation, to: sealed) { false }
        let receipt = try ShareEnvelope.open(sealed, id: id, key: key)
        let old = ShareEnvelope.Receipt(id: id, name: "Other.png", bytes: receipt.bytes, sent: receipt.sent)
        XCTAssertThrowsError(try ShareEnvelope.open(sealed, id: id, key: key, into: dir, expected: old))
        let cipher = try Data(contentsOf: sealed)
        var damaged = cipher
        damaged[damaged.endIndex - 20] ^= 1
        for bad in [damaged, Data(cipher.dropLast()), Data(cipher.prefix(70)), cipher + Data([45])] {
            try bad.write(to: sealed)
            XCTAssertThrowsError(try ShareEnvelope.open(sealed, id: id, key: key, into: dir, expected: receipt))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testRejectPathsLinksEmptyOversizeAndCancellation() throws {
        let dir = try temporary()
        let input = dir.appendingPathComponent("original")
        let sealed = dir.appendingPathComponent("entry")
        let link = dir.appendingPathComponent("symlink")
        let key = ShareEnvelope.PrivateKey().publicKey.rawRepresentation
        func send(_ file: URL, _ name: String) throws {
            try ShareEnvelope.seal(file, name: name, id: UUID(), for: key, to: sealed) { false }
        }
        try Data().write(to: input)
        XCTAssertThrowsError(try send(input, "empty"))
        try Data(repeating: 77, count: 610_891).write(to: input)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: input)
        XCTAssertThrowsError(try send(link, "link"))
        for name in ["", " ", "../outside", ".hidden", "a/b", "a:b", "a\\b", "a\nb", "a\0b", String(repeating: "光", count: 84)] {
            XCTAssertThrowsError(try send(input, name))
        }
        var cycles = 0
        XCTAssertThrowsError(try ShareEnvelope.seal(input, name: "Travel", id: UUID(), for: key, to: sealed) {
            cycles += 1
            return cycles > 1
        })
        XCTAssertEqual(cycles, 2)
        let sparse = try FileHandle(forWritingTo: input)
        try sparse.truncate(atOffset: UInt64(ShareEnvelope.maximumFile + 1))
        try sparse.close()
        XCTAssertThrowsError(try send(input, "oversize"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealed.path))
    }

    func testPublicationIsAtomicAndDisableRejectsInFlightBatchEvenAfterReenable() throws {
        let dir = try temporary()
        let inbox = ShareInbox(root: dir.appendingPathComponent("group", isDirectory: true))
        XCTAssertNil(try inbox.receiver())
        XCTAssertThrowsError(try inbox.begin())
        let recipient = ShareEnvelope.PrivateKey()
        let key = recipient.publicKey.rawRepresentation
        try inbox.enable(key)
        let input = dir.appendingPathComponent("original")
        try Data("SealedPocket synthetic payload".utf8).write(to: input)
        let first = try inbox.begin()
        try first.add(file: input, name: "A.txt", cancelled: { false })
        XCTAssertThrowsError(try inbox.publish(first, expected: 2))
        XCTAssertTrue(try inbox.entries().isEmpty)
        try first.add(file: input, name: "B.txt", cancelled: { false })
        try inbox.publish(first, expected: 2)
        let sent = try inbox.entries()
        XCTAssertEqual(sent.count, 2)
        let second = try inbox.begin()
        try second.add(file: input, name: "C.txt", cancelled: { false })
        try inbox.disable()
        XCTAssertThrowsError(try inbox.begin())
        try inbox.enable(key)
        XCTAssertThrowsError(try inbox.publish(second, expected: 1))
        try inbox.removeAbandoned(now: Date().addingTimeInterval(86_410))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.directory.path))
        XCTAssertEqual(Set(try inbox.entries()), Set(sent))
        try inbox.disable()
        let names = try sent.map { try ShareEnvelope.open(inbox.url(for: $0), id: $0.id, key: recipient).name }
        XCTAssertEqual(Set(names), ["A.txt", "B.txt"])
        for entry in sent { try inbox.remove(entry) }
        XCTAssertTrue(try inbox.entries().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
    }

    func testBatchSizeAndStagingCleanupAreIsolated() throws {
        let dir = try temporary()
        let inbox = ShareInbox(root: dir.appendingPathComponent("group", isDirectory: true))
        try inbox.enable(ShareEnvelope.PrivateKey().publicKey.rawRepresentation)
        let input = dir.appendingPathComponent("original")
        try Data([1, 3]).write(to: input)
        let first = try inbox.begin()
        let second = try inbox.begin()
        for index in 1...10 { try first.add(file: input, name: "\(index).txt", cancelled: { false }) }
        XCTAssertThrowsError(try first.add(file: input, name: "overflow.txt", cancelled: { false }))
        try inbox.publish(first, expected: 10)
        try inbox.removeAbandoned()
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.directory.path))
        inbox.abandon(second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.directory.path))
        XCTAssertEqual(try inbox.entries().count, 10)
    }

    @MainActor
    func testExtensionIsEmbeddedAndPrivateStoreNeverUsesGroup() throws {
        let ext = try XCTUnwrap(Bundle.main.builtInPlugInsURL?.appendingPathComponent("SealedPocketShare.appex"))
        let bundle = try XCTUnwrap(Bundle(url: ext))
        let settings = try XCTUnwrap(bundle.infoDictionary?["NSExtension"] as? [String: Any])
        XCTAssertEqual(settings["NSExtensionPointIdentifier"] as? String, "com.apple.share-services")
        XCTAssertEqual(bundle.bundleIdentifier, Bundle.main.bundleIdentifier.map { $0 + ".Share" })
        for field in ["CFBundleShortVersionString", "CFBundleVersion"] {
            XCTAssertEqual(bundle.infoDictionary?[field] as? String, Bundle.main.infoDictionary?[field] as? String)
        }
        for language in ["en", "zh-Hans", "zh-Hant", "fr", "ja", "es", "pt-BR", "id", "de", "pl"] {
            let url = ext.appendingPathComponent(language + ".lproj/Localizable.strings")
            let strings = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url),
                                                                                 format: nil) as? [String: String])
            XCTAssertGreaterThanOrEqual(strings.count, 17)
            for key in ["inbox.title", "receive.accept", "receive.sent", "receive.next", "receive.motion", "inbox.disabled"] {
                XCTAssertFalse(try XCTUnwrap(strings[key]).isEmpty)
            }
            XCTAssertTrue(try XCTUnwrap(strings["receive.count"]).contains("%d"))
        }
        let config = ModelConfiguration.privateVault(schema: RecoveryFixture.schema)
        let store = config.url.resolvingSymlinksInPath()
        XCTAssertEqual(store.path, URL.applicationSupportDirectory.appendingPathComponent("default.store")
            .resolvingSymlinksInPath().path)
        #if targetEnvironment(simulator)
        let group = try ShareInbox.system().root.deletingLastPathComponent().resolvingSymlinksInPath()
        XCTAssertFalse(store.path.hasPrefix(group.path + "/"))
        XCTAssertFalse(FileStorageService.shared.getStorageDirectory().resolvingSymlinksInPath().path.hasPrefix(group.path))
        #endif
    }
}
