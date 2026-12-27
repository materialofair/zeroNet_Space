import XCTest
@testable import ZeroNet_Space

@MainActor
final class VaultFolderIndexTests: XCTestCase {
    func testBrowsingPositionsTrackTheirOwnTopLevelFilter() {
        var video = FolderPosition()
        var audio = FolderPosition()
        let trip = UUID(), playlist = UUID()
        video.section = .all
        video.section = .folder(trip)
        audio.section = .folder(playlist)
        XCTAssertEqual(video.root, .all)
        XCTAssertEqual(audio.root, .folder(nil))
        XCTAssertEqual(video.section, .folder(trip))
        video.section = .folder(nil)
        XCTAssertEqual(video.root, .folder(nil))
        XCTAssertEqual(audio.section, .folder(playlist))
    }

    func testPinsAndAppearanceAreDeviceLocalAndIsolatedBySpace() throws {
        let suite = "FolderPreferences-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID(), guest = UUID()
        let choices = FolderAppearance(tint: .violet, symbol: .travel)
        let settings = AppSettings(defaults: defaults)
        settings.setPinned(true, folderID: id)
        settings.setAppearance(choices, folderID: id)
        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.appearance(for: id), choices)
        XCTAssertEqual(restored.pinnedFolderIDs, [id])
        restored.selectDisplayPreferences(guest)
        XCTAssertTrue(restored.pinnedFolderIDs.isEmpty)
        XCTAssertEqual(restored.appearance(for: id), FolderAppearance())
        let separate = FolderAppearance(tint: .blue, symbol: .home)
        restored.setAppearance(separate, folderID: id)
        restored.selectDisplayPreferences(nil)
        XCTAssertEqual(restored.appearance(for: id), choices)
        restored.setPinned(false, folderID: id)
        restored.setAppearance(FolderAppearance(), folderID: id)
        XCTAssertTrue(AppSettings(defaults: defaults).pinnedFolderIDs.isEmpty)
        XCTAssertNil(defaults.object(forKey: AppConstants.UserDefaultsKeys.folderAppearances))
        restored.selectDisplayPreferences(guest)
        XCTAssertEqual(restored.appearance(for: id), separate)
        restored.resetToDefaults()
        XCTAssertEqual(restored.appearance(for: id), FolderAppearance())
    }

    func testInvalidStoredStylesAreIgnored() {
        XCTAssertNil(FolderAppearance(value: []))
        XCTAssertNil(FolderAppearance(value: [1, 2, 0]))
        XCTAssertNil(FolderAppearance(value: [100, 1]))
        XCTAssertNil(FolderAppearance(value: [1, -1]))
        for tint in FolderAppearance.Tint.allCases {
            for symbol in FolderAppearance.Symbol.allCases {
                let style = FolderAppearance(tint: tint, symbol: symbol)
                XCTAssertEqual(FolderAppearance(value: style.value), style)
            }
        }
    }

    func testNaturalOrderNestedPinsAndSameNamedResultsAreModuleLocal() {
        let two = VaultFolder(name: "Project 2", parentID: nil, module: .photo)
        let ten = VaultFolder(name: "Project 10", parentID: nil, module: .photo)
        let first = VaultFolder(name: "A / B", parentID: two.id, module: .photo)
        let other = VaultFolder(name: "A / B", parentID: ten.id, module: .photo)
        let foreign = VaultFolder(name: "Private", parentID: nil, module: .note)
        let list = [ten, other, first, two, foreign]
        let index = VaultFolderIndex(list, module: .photo, pinned: [other.id, foreign.id])
        XCTAssertEqual(index.children(of: nil).map(\.id), [two.id, ten.id])
        XCTAssertEqual(index.shortcuts(at: nil).map(\.id), [other.id, two.id, ten.id])
        XCTAssertEqual(index.destinations(matching: "A / b").map(\.id), [other.id, first.id])
        XCTAssertEqual(index.shortcuts(at: ten.id).map(\.id), [other.id])
        XCTAssertEqual(index.matches("A / b").map(\.id), [first.id, other.id])
        XCTAssertEqual(index.matches("project 10 B").map(\.id), [other.id])
        XCTAssertEqual(index.path(to: first.id), "Project 2 / A / B")
        XCTAssertNil(index.path(to: foreign.id))
        XCTAssertEqual(VaultFolderIndex(list, module: .photo, excluding: ten.id).ordered.map(\.id), [two.id, first.id])
    }

    func testCountsUseActualTypeAndAggregateNestedItemsWithoutChangingRootSemantics() {
        let root = VaultFolder(name: "Folder", parentID: nil, module: .audio)
        let child = VaultFolder(name: "Subfolder", parentID: root.id, module: .audio)
        func item(_ ext: String, _ id: UUID?) -> MediaItem {
            let row = MediaItem(fileName: "Demo", fileExtension: ext, fileSize: 1, type: .document, encryptedPath: "demo")
            row.folderID = id
            return row
        }
        let items = [item(".wav", nil), item(".mp3", root.id), item(".m4a", child.id), item(".pdf", nil)]
        let index = VaultFolderIndex([child, root], module: .audio, media: items)
        XCTAssertEqual(index.count(in: nil), 3)
        XCTAssertEqual(index.unfiledCount, 1)
        XCTAssertEqual(index.count(in: root.id), 2)
        XCTAssertEqual(index.count(in: child.id), 1)
        XCTAssertTrue(FolderSection.all.includes(child.id))
        XCTAssertFalse(FolderSection.folder(nil).includes(child.id))
        XCTAssertTrue(FolderSection.folder(nil).includes(nil))
        XCTAssertFalse(FolderSection.folder(root.id).includes(child.id))
        XCTAssertNil(FolderSection.all.folderID)
    }

    func testSuggestedNameRespectsScopeCaseAndTheFolderBeingRenamed() {
        let trip = VaultFolder(name: "Trip", parentID: nil, module: .photo)
        let original = VaultFolder(name: "Receipts", parentID: trip.id, module: .photo)
        let second = VaultFolder(name: "RECEIPTS 2", parentID: trip.id, module: .photo)
        let fourth = VaultFolder(name: "Receipts 4", parentID: trip.id, module: .photo)
        let otherParent = VaultFolder(name: "Receipts 3", parentID: nil, module: .photo)
        let otherModule = VaultFolder(name: "Receipts 3", parentID: trip.id, module: .video)
        let index = VaultFolderIndex([trip, original, second, fourth, otherParent, otherModule], module: .photo)
        XCTAssertNil(index.suggestedName(for: " ", at: trip.id))
        XCTAssertNil(index.suggestedName(for: "Receipts", at: nil))
        XCTAssertNil(index.suggestedName(for: "receipts", at: trip.id, excluding: original.id))
        XCTAssertEqual(index.suggestedName(for: "  Receipts\n", at: trip.id), "Receipts 3")
        XCTAssertEqual(index.suggestedName(for: "receipts", at: trip.id, excluding: second.id), "receipts 2")
        XCTAssertNil(index.suggestedName(for: "Receipts 3", at: trip.id))
        XCTAssertEqual(original.name, "Receipts")
    }

    func testMissingParentsAndCyclesCannotBeSelectedOrLeakIntoSearch() {
        let first = VaultFolder(name: "A", parentID: nil, module: .video)
        let second = VaultFolder(name: "B", parentID: first.id, module: .video)
        first.parentID = second.id
        let orphan = VaultFolder(name: "C", parentID: UUID(), module: .video)
        let index = VaultFolderIndex([first, second, orphan], module: .video, pinned: [second.id])
        XCTAssertTrue(index.ordered.isEmpty)
        XCTAssertTrue(index.shortcuts(at: nil).isEmpty)
        XCTAssertTrue(index.matches("B").isEmpty)
    }

    func testAmbiguousDirectoriesStayOutOfTargetsWithoutHidingTheirItemsFromAll() {
        let root = VaultFolder(name: "Original", parentID: nil, module: .video)
        let duplicate = VaultFolder(name: "Other", parentID: nil, module: .video)
        duplicate.id = root.id
        let child = VaultFolder(name: "Child", parentID: root.id, module: .video)
        let broken = VaultFolder(name: "Orphan", parentID: UUID(), module: .video)
        let rows = [root, duplicate, child, broken]
        let items = [root.id, child.id, broken.id, nil].map { folderID in
            let item = MediaItem(fileName: "Demo", fileExtension: ".mp4", fileSize: 1,
                                 type: .video, encryptedPath: "demo")
            item.folderID = folderID
            return item
        }
        let index = VaultFolderIndex(rows, module: .video, pinned: [root.id], media: items)
        XCTAssertTrue(index.shortcuts(at: nil).isEmpty)
        XCTAssertTrue(index.destinations(matching: "").isEmpty)
        XCTAssertNil(index.path(to: child.id))
        XCTAssertTrue(index.canFilter)
        XCTAssertFalse(VaultFolderIndex([], module: .video).canFilter)
        XCTAssertEqual(index.unfiledCount, 1)
        XCTAssertEqual(index.count(in: nil), items.count)
    }

    func testTenThousandItemsInSameNamedBranchesKeepDistinctCountsAndTargets() {
        let parents = (1...20).map { VaultFolder(name: "Year \($0)", parentID: nil, module: .photo) }
        var children: [VaultFolder] = []
        var media: [MediaItem] = []
        for year in parents {
            for number in 1...50 {
                let folder = VaultFolder(name: "Collection \(number)", parentID: year.id, module: .photo)
                children.append(folder)
                for _ in 0..<10 {
                    let item = MediaItem(fileName: "Photo", fileExtension: ".png", fileSize: 1,
                                         type: .photo, encryptedPath: "fixture")
                    item.folderID = folder.id
                    media.append(item)
                }
            }
        }
        let last = children[999]
        let index = VaultFolderIndex(children + parents, module: .photo, pinned: [last.id], media: media)
        XCTAssertEqual(index.count(in: nil), 10_000)
        XCTAssertEqual(index.unfiledCount, 0)
        XCTAssertTrue(parents.allSatisfy { index.count(in: $0.id) == 500 })
        XCTAssertTrue(children.allSatisfy { index.count(in: $0.id) == 10 })
        XCTAssertEqual(index.shortcuts(at: nil).first?.id, last.id)
        XCTAssertEqual(index.matches("Collection 50").count, 20)
        XCTAssertEqual(index.matches("Year 20 / Collection 50").map(\.id), [last.id])
    }
}
