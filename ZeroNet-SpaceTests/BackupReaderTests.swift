import Foundation
import SwiftData
import UIKit
import XCTest
@testable import ZeroNet_Space

/// Generates only synthetic records through the production Swift archive
/// writer. The browser tests consume these attachments without an app login.
@MainActor
final class BackupReaderTests: XCTestCase {
    func testOfflineReaderIsEmbeddedInTheApp() throws {
        let url = try XCTUnwrap(BackupReaderExport.resource)
        XCTAssertEqual(url.lastPathComponent, "SealedPocket-Reader.html")
        let contents = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(contents.contains("connect-src 'none'"))
        XCTAssertFalse(contents.contains("unsafe-inline"))
        XCTAssertFalse(contents.contains("unsafe-eval"))
        XCTAssertFalse(contents.contains("<script src="))
        XCTAssertFalse(contents.contains("SyntheticReader"))
    }

    func testPortableReaderFixture() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let context = fixture.store.mainContext
        let parent = VaultFolder(name: "Coast", parentID: nil, module: .photo)
        let album = VaultFolder(name: "Sunday", parentID: parent.id, module: .photo)
        context.insert(parent)
        context.insert(album)
        let png = try VisualLookupTests.image(.systemOrange)
        let still = fixture.root.appendingPathComponent("Amber.png")
        try png.write(to: still)
        let movie = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "folder-sample", withExtension: "mp4"))
        let pair = try LivePhotoPair(still: still, movie: movie)
        let path = try fixture.resources.files.saveLivePhoto(pair, password: fixture.password)
        let live = MediaItem(fileName: "Amber", fileExtension: LivePhotoPair.marker,
                             fileSize: pair.byteCount, type: .photo, encryptedPath: path)
        live.folderID = album.id
        context.insert(live)
        let regular = try fixture.media(name: "Amber", data: png, folder: album.id)
        regular.fileExtension = ".png"
        let original = Data(repeating: 0x4C, count: 1_024 * 1_024 + 57)
        let file = try fixture.media(.document, name: "Route", data: original, stream: true)
        file.fileExtension = ".bin"
        let raw = try fixture.media(.document, name: "<b>Label<b>",
                                    data: Data("<img src='https://invalid.invalid/p'>".utf8))
        raw.fileExtension = ".html"
        let note = SecretNote(title: "", content: "")
        let document = DiaryDocument(id: note.id, title: "Sea <postcard>",
                                     runs: [.init(text: "Keep the original."), .init(photo: .init(jpeg: png, width: 600, height: 360))],
                                     updatedAt: note.modifiedAt)
        note.encryptedDiary = try fixture.resources.diary.encrypt(document, password: fixture.password)
        context.insert(note)
        try context.save()
        let password = "SyntheticReader-海岸-2042"
        let edition = FolderEdition(device: UUID(), sequence: 1, sharesAdditions: true)
        let (url, archive) = try await fixture.library.makeBackup(password: password, edition: edition)
        defer { BackupStorage.discard(url) }
        XCTAssertEqual(archive.manifest.entries.count, 5)
        XCTAssertEqual(archive.manifest.folders.count, 2)
        XCTAssertEqual(archive.manifest.edition, edition)
        let package = XCTAttachment(contentsOfFile: url)
        package.name = "ReaderFixture.spbackup"
        package.lifetime = .keepAlways
        add(package)
        let resource = XCTAttachment(contentsOfFile: still)
        resource.name = "ReaderAmber.png"
        resource.lifetime = .keepAlways
        add(resource)
    }
}
