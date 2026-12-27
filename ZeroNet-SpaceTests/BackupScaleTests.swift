import Foundation
import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class BackupScaleTests: XCTestCase {
    // Shared with the offline reader tests for synthetic fixtures only.
    private let fixturePassword = "SyntheticTrip2042"

    func testFastRecordsDoNotRedrawTheFormPerFileButSlowRecordsAndPhaseChangesStillAppear() {
        var time = ContinuousClock.now
        var displayed = [Int]()
        let update = BackupProgress.forDisplay(now: { time }) { displayed.append($0.completed) }
        for i in 0..<10_000 {
            update(.init(phase: .checking, completed: i, total: 10_000))
        }
        update(.init(phase: .checking, completed: 10_000, total: 10_000))
        update(.init(phase: .restoring, completed: 1, total: 10_000))
        time = time.advanced(by: .milliseconds(100))
        update(.init(phase: .restoring, completed: 2, total: 10_000))
        update(.init(phase: .restoring, completed: 0, total: 10))
        XCTAssertEqual(displayed, [0, 10_000, 1, 2, 0])
    }

    func testTenThousandSameNameReservationsKeepExistingAndCaseVariantFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let existing = folder.appendingPathComponent("Ticket (2).jpg")
        let bytes = Data([1, 3, 5])
        try bytes.write(to: existing)
        var names = ExportService.Names()
        func reserve(_ name: String) throws -> String {
            let url = try ExportService.destination(named: name, in: folder, used: &names)
            XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, folder.standardizedFileURL)
            return url.lastPathComponent
        }
        XCTAssertEqual(try reserve("Ticket.jpg"), "Ticket.jpg")
        XCTAssertEqual(try reserve("Ticket.jpg"), "Ticket (3).jpg")
        XCTAssertEqual(try reserve("TICKET.JPG"), "TICKET (4).JPG")
        XCTAssertEqual(try reserve("Ticket (5).jpg"), "Ticket (5).jpg")
        for n in 6...10_002 {
            XCTAssertEqual(try reserve("Ticket.jpg"), "Ticket (\(n)).jpg")
        }
        XCTAssertEqual(try Data(contentsOf: existing), bytes)
        let long = String(repeating: "行程", count: 120)
        let first = try reserve(long + "a.pdf")
        let second = try reserve(long + "b.pdf")
        XCTAssertLessThanOrEqual(first.utf8.count, 255)
        XCTAssertLessThanOrEqual(second.utf8.count, 255)
        XCTAssertTrue(second.hasSuffix(" (2).pdf"))
        XCTAssertNotEqual(first, second)
        XCTAssertThrowsError(try reserve(".."))
    }

    func testFolderCollisionDisablesRestorationButNotVerifiedOriginalsOrOwnerChecks() async throws {
        let source = try RecoveryFixture(), target = try RecoveryFixture()
        defer { source.clean(); target.clean() }
        let folder = VaultFolder(name: "Ticket", parentID: nil, module: .document)
        source.store.mainContext.insert(folder)
        let bytes = Data("Coffee".utf8)
        let archived = try source.media(.document, name: "Receipt", data: bytes, folder: folder.id)
        let local = try target.media(name: "Local")
        local.id = folder.id
        try target.store.mainContext.save()
        let secret = UUID().uuidString
        let (url, _) = try await source.library.makeBackup(password: secret)
        defer { BackupStorage.discard(url) }
        let preview = try await target.library.verifyBackup(url, password: secret)
        XCTAssertThrowsError(try target.library.availability(for: preview))
        XCTAssertNil(try target.library.restoreOptions(for: preview))
        let matches = BackupFilter().matches(in: preview)
        XCTAssertEqual(matches.map(\.id), [archived.id])
        let files = try await target.library.retrieveBackup(url, password: secret, preview: preview, selected: [archived.id])
        defer { files.discard() }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.urls.first)), bytes)
        XCTAssertEqual(try target.library.writer().fetch(FetchDescriptor<MediaItem>()).map(\.id), [local.id])
        target.unlocked = false
        XCTAssertThrowsError(try target.library.restoreOptions(for: preview))
    }

    func testTenThousandIndexedPassagesKeepTheLastMatchAndItsPage() throws {
        let entries = (1...10_000).map { n in
            LookupEntry(id: UUID(), kind: .pdf, stamp: "scale", name: "Sample \(n)",
                        pages: [.init(page: 4, text: n == 10_000 ? "乌镇 · River café" : "Seaside fare")])
        }
        XCTAssertLessThan(entries.reduce(0) { $0 + $1.size }, VaultLookup.textBudget)
        let hits = try VaultLookup.matches("River CAFE", in: entries)
        XCTAssertEqual(hits.map(\.id), [entries[9_999].id])
        XCTAssertEqual(hits.first?.page, 4)
        XCTAssertEqual(try VaultLookup.matches("乌镇", in: entries).map(\.id), [entries[9_999].id])
        XCTAssertEqual(try VaultLookup.matches("Sample", in: entries).count, 10_000)
    }

    /// A single original just beyond the desktop ZIP budget must still be
    /// recoverable. Keep the large attachment off ordinary CI runs.
    func testStreamOriginalLargerThanZIPLimit() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Plus-Scale")
        let source = try RecoveryFixture(), target = try RecoveryFixture()
        defer { source.clean(); target.clean() }

        let blockSize = 1_024 * 1_024
        let size = 256 * blockSize + 509
        let original = source.root.appendingPathComponent("BeyondZIP.bin")
        try Data().write(to: original)
        do {
            let writer = try FileHandle(forWritingTo: original)
            defer { try? writer.close() }
            for byte in UInt8.min...UInt8.max {
                try writer.write(contentsOf: Data(repeating: byte, count: blockSize))
            }
            try writer.write(contentsOf: Data(repeating: 0xa9, count: 509))
        }
        let path = try source.resources.files.saveEncryptedFile(from: original, password: source.password, expectedBytes: size)
        let item = MediaItem(fileName: "BeyondZIP", fileExtension: ".bin", fileSize: Int64(size),
                             type: .document, encryptedPath: path)
        source.store.mainContext.insert(item)
        try source.store.mainContext.save()

        let (url, _) = try await source.library.makeBackup(password: fixturePassword)
        defer { BackupStorage.discard(url) }
        let preview = try await target.library.verifyBackup(url, password: fixturePassword)
        let files = try await target.library.retrieveBackup(url, password: fixturePassword,
                                                            preview: preview, selected: [item.id])
        defer { files.discard() }
        XCTAssertEqual(files.urls.count, 1)
        let saved = try XCTUnwrap(files.urls.first)
        XCTAssertEqual(saved.lastPathComponent, original.lastPathComponent)
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: original.path, andPath: saved.path))
        XCTAssertTrue(try target.library.inventory().manifest.entries.isEmpty)

        let attachment = XCTAttachment(contentsOfFile: url)
        attachment.name = "StreamFixture.spbackup"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Deliberately slow. Only run on a disposable device. Serializes actual
    /// encrypted frames using one repeated payload and a distinct last item.
    func testVerifySearchAndExtractTenThousandRecordsWithRepeatedNames() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Plus-Scale")
        let source = try RecoveryFixture(), target = try RecoveryFixture()
        defer { source.clean(); target.clean() }
        let wasVIP = AppSettings.shared.isVIP
        defer { AppSettings.shared.isVIP = wasVIP }
        AppSettings.shared.isVIP = false
        let common = Data("Train ticket\n".utf8), final = Data("Last train · 海岸 · 10000\n".utf8)
        let repeated = try source.media(.document, name: "Ticket", data: common)
        let last = try source.media(.document, name: "Coast-10000", data: final)
        let count = 10_000
        let entries = (1...count).map { i -> VaultEntry in
            let record = i == count ? last : repeated
            let item = MediaItem(fileName: record.fileName, fileExtension: ".txt", fileSize: record.fileSize,
                                 type: .document, encryptedPath: record.encryptedPath)
            return VaultEntry(item)
        }
        let manifest = BackupManifest(created: Date(), folders: [], entries: entries, expectedThumbnails: 0)
        let url = try BackupStorage.newFile()
        defer { BackupStorage.discard(url) }
        let password = fixturePassword
        let writer = try BackupWriter(url: url, password: password, manifest: manifest)
        let firstPath = source.resources.files.getFileURL(for: repeated.encryptedPath)
        let lastPath = source.resources.files.getFileURL(for: last.encryptedPath)
        let key = source.password
        for (i, entry) in entries.enumerated() {
            try await writer.appendMedia(i == count - 1 ? lastPath : firstPath, size: entry.size, thumbnail: nil, key: key)
        }
        let fingerprint = try await writer.finish()
        let preview = try await target.library.verifyBackup(url, password: password)
        XCTAssertEqual(preview.fingerprint, fingerprint)
        XCTAssertEqual(BackupFilter().matches(in: preview).count, count)
        let matches = BackupFilter(text: "Coast-10000").matches(in: preview)
        XCTAssertEqual(matches.map(\.id), [entries[count - 1].id])
        let options = try XCTUnwrap(target.library.restoreOptions(for: preview))
        let fitting = options.fittingSelection(options.eligible, in: manifest)
        XCTAssertEqual(fitting, Set(entries.prefix(75).map(\.id)))
        let files = try await target.library.retrieveBackup(url, password: password, preview: preview, selected: options.eligible)
        defer { files.discard() }
        XCTAssertEqual(files.urls.count, count)
        XCTAssertEqual(Set(files.urls.map(\.lastPathComponent)).count, count)
        for (i, file) in files.urls.enumerated() {
            XCTAssertEqual(try Data(contentsOf: file), i == count - 1 ? final : common)
        }
        XCTAssertEqual(try ImportQuota(in: target.library.writer()).used, 0)
        let attachment = XCTAttachment(contentsOfFile: url)
        attachment.name = "ScaleFixture.spbackup"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
