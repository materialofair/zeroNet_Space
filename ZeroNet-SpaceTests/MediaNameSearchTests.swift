import XCTest
@testable import ZeroNet_Space

@MainActor
final class MediaNameSearchTests: XCTestCase {
    private func sample(_ name: String, ext: String = ".pdf", type: MediaType = .document,
                        folder: UUID? = nil, size: Int64 = 1) -> MediaItem {
        let item = MediaItem(fileName: name, fileExtension: ext, fileSize: size,
                             type: type, encryptedPath: "test-only")
        item.folderID = folder
        return item
    }

    func testMovedItemsAreFoundFromRootWithoutLeakingIntoOrdinaryBrowsing() {
        let root = VaultFolder(name: "Travel", parentID: nil, module: .document)
        let nested = VaultFolder(name: "出差", parentID: root.id, module: .document)
        let other = VaultFolder(name: "Travel", parentID: nil, module: .photo)
        let items = (1...20).map { sample("凭证-\($0)", folder: $0.isMultiple(of: 2) ? nested.id : root.id) }
        var search = MediaNameSearch()
        XCTAssertTrue(search.results(in: items, type: .document, owner: true,
                                     foldersEnabled: true, folderID: nil).isEmpty)
        for item in items {
            search.text = "  " + item.fileName + ".PDF\n"
            let found = search.results(in: items, type: .document, owner: true,
                                       foldersEnabled: true, folderID: nil)
            XCTAssertEqual(found.map(\.id), [item.id])
        }
        let paths = search.paths(in: [nested, other, root], module: .document, enabled: true)
        XCTAssertEqual(paths, [root.id: "Travel", nested.id: "Travel / 出差"])
        XCTAssertTrue(search.paths(in: [root], module: .document, enabled: false).isEmpty)
    }

    func testFolderScopeDisambiguatesDuplicateNamesAndNeverExposesOtherLibraries() {
        let folder = UUID()
        let root = sample("Trip")
        let moved = sample("Trip", folder: folder)
        let photo = sample("Trip", ext: ".png", type: .photo, folder: folder)
        let audio = sample("Trip", ext: ".m4a", type: .audio)
        let legacyAudio = sample("Trip", ext: ".m4a")
        let items = [root, moved, photo, audio, legacyAudio]
        var search = MediaNameSearch(text: "trip")
        func matches(_ type: MediaType, _ selected: UUID?) -> [UUID] {
            search.results(in: items, type: type, owner: true, foldersEnabled: true,
                           folderID: selected).map(\.id)
        }
        XCTAssertEqual(matches(.document, nil), [root.id, moved.id])
        XCTAssertEqual(matches(.photo, nil), [photo.id])
        search.acrossFolders = false
        XCTAssertEqual(matches(.document, nil), [root.id])
        XCTAssertEqual(matches(.document, folder), [moved.id])
        XCTAssertTrue(matches(.photo, nil).isEmpty)
        search.text = "   "
        XCTAssertEqual(matches(.photo, folder), [photo.id])
        XCTAssertTrue(matches(.photo, nil).isEmpty)
    }

    func testFreeAccessIsFlatButGuestAndLockedSessionsReturnNothing() {
        let items = [sample("A"), sample("B", folder: UUID())]
        var search = MediaNameSearch()
        search.acrossFolders = false
        for term in ["", ".pdf"] {
            search.text = term
            XCTAssertEqual(search.results(in: items, type: .document, owner: true,
                                          foldersEnabled: false, folderID: nil).map(\.id), items.map(\.id))
            for enabled in [true, false] {
                XCTAssertTrue(search.results(in: items, type: .document, owner: false,
                                             foldersEnabled: enabled, folderID: nil).isEmpty)
            }
        }
    }

    func testMovedBannerUsesFullPathAndDoesNotFallbackToRootForMissingDestination() {
        let folder = VaultFolder(name: "Tax", parentID: nil, module: .document)
        let child = VaultFolder(name: "Travel", parentID: folder.id, module: .document)
        let index = VaultFolderIndex([folder, child], module: .document)
        XCTAssertEqual(index.path(to: child.id), "Tax / Travel")
        XCTAssertNil(index.path(to: UUID()))
        XCTAssertEqual(index.path(to: nil), String(localized: "folders.root"))
    }

    func testAllItemsKeepsVisiblePathsAndNeverExposesAnotherMediaType() {
        let work = VaultFolder(name: "Work", parentID: nil, module: .document)
        let items = [sample("Trip"), sample("Expenses", folder: work.id), sample("Trip", type: .photo)]
        let search = MediaNameSearch()
        let paths = search.paths(in: [work], module: .document, enabled: true, showAll: true)
        XCTAssertEqual(search.location(for: work.id, paths: paths), work.name)
        XCTAssertEqual(search.location(for: nil, paths: paths), String(localized: "folders.root"))
        XCTAssertEqual(search.results(in: items, type: .document, owner: true, foldersEnabled: true,
                                      folderID: nil, showAll: true).map(\.id), [items[0].id, items[1].id])
        XCTAssertTrue(search.paths(in: [work], module: .document, enabled: false, showAll: true).isEmpty)
    }

    func testExportCapturesOnlyFilteredPhotosAndNeverIncludesAnotherLibrary() throws {
        let trip = sample("Trip", ext: ".png", type: .photo)
        let nested = sample("Trip", ext: ".png", type: .photo, folder: UUID())
        let other = sample("Private", ext: ".png", type: .photo)
        let audio = sample("Trip", ext: ".m4a", type: .audio)
        let items = [trip, nested, other, audio]
        var search = MediaNameSearch(text: "trip")
        let visible = search.results(in: items, type: .photo, owner: true,
                                     foldersEnabled: true, folderID: nil)
        let filtered = try XCTUnwrap(MediaExportScope(visible, type: .photo))
        search.text = ""
        XCTAssertEqual(filtered.ids, [trip.id, nested.id])
        XCTAssertTrue(filtered.initialSelection.isEmpty)
        let root = search.results(in: items, type: .photo, owner: true,
                                  foldersEnabled: true, folderID: nil)
        XCTAssertEqual(MediaExportScope(root, type: .photo)?.ids, [trip.id, other.id])
        let selected = try XCTUnwrap(MediaExportScope([nested, audio], type: .photo, preselect: true))
        XCTAssertEqual(selected.ids, [nested.id])
        XCTAssertEqual(selected.initialSelection, [nested.id])
        XCTAssertNil(MediaExportScope([audio], type: .photo))

        let file = sample("Trip")
        let legacyAudio = sample("Trip", ext: ".mp3")
        let video = sample("Trip", ext: ".mov", type: .video)
        let library = items + [file, legacyAudio, video]
        let files = try XCTUnwrap(MediaExportScope(library, type: .document))
        XCTAssertEqual(files.ids, [file.id])
        XCTAssertTrue(files.initialSelection.isEmpty)
        XCTAssertEqual(MediaExportScope(library, type: .audio)?.ids, [audio.id, legacyAudio.id])
        XCTAssertEqual(MediaExportScope(library, type: .video)?.ids, [video.id])
    }

    func testPhotoSortAndColumnsRespectSettingsAndAccessibility() {
        let items = [sample("B", ext: ".PNG", type: .photo, size: 2),
                     sample("A", ext: ".png", type: .photo, size: 8)]
        items[1].createdAt = items[0].createdAt.addingTimeInterval(-60)
        let search = MediaNameSearch(text: ".png")
        for order in MediaItem.SortOrder.allCases {
            let results = search.results(in: items, type: .photo, owner: true, foldersEnabled: true,
                                         folderID: nil, sort: order)
            let reversed = [MediaItem.SortOrder.nameAZ, .dateOldest, .sizeLargest].contains(order)
            XCTAssertEqual(results.map(\.fileName), reversed ? ["A", "B"] : ["B", "A"])
        }
        let heic = sample("C", ext: ".heic", type: .photo)
        let byType = MediaNameSearch().results(in: items + [heic], type: .photo, owner: true,
                                               foldersEnabled: true, folderID: nil, sort: .typeGrouped)
        XCTAssertEqual(byType.map(\.fileName), ["C", "B", "A"])
        for columns in 2...4 {
            XCTAssertEqual(PhotosView.gridColumns(preferred: columns, width: 375, accessibility: false), columns)
        }
        XCTAssertLessThan(PhotosView.gridColumns(preferred: 4, width: 375, accessibility: true), 4)
    }
}
