import XCTest

@MainActor
final class VaultFolderUITests: XCTestCase {
    private let ownerPassword = "AudioUITest-7391"
    private let modules = ["photo", "video", "audio", "document", "note"]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testFreeAccountRequiresVIPInAllFiveModules() {
        let app = launch(vip: false)
        for module in modules {
            navigate(module, in: app)
            XCTAssertTrue(app.buttons["folders.open.\(module)"].label.contains("VIP"))
            XCTAssertFalse(app.buttons["folders.quickCreate"].exists)
            XCTAssertFalse(app.buttons["folders.addExisting"].exists)
            tap("folders.open.\(module)", in: app)
            XCTAssertTrue(app.staticTexts["vip.title"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["vip.restore"].exists)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.buttons["vip.purchase"].exists || app.buttons["vip.retry"].exists
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
            if app.buttons["vip.purchase"].exists {
                XCTAssertTrue(app.buttons["vip.purchase"].label.contains("·"))
            }
            XCTAssertFalse(app.buttons["folders.create"].exists)
            tap("vip.close", in: app)
            XCTAssertTrue(app.staticTexts["vip.title"].waitForNonExistence(timeout: 5))
        }
        tab("Settings", index: 4, in: app)
        let benefit = app.staticTexts["settings.vipFolders"].firstMatch
        XCTAssertTrue(benefit.waitForExistence(timeout: 5))
        XCTAssertTrue(benefit.label.contains("VIP") && benefit.label.contains("folders"), benefit.label)
    }

    func testFiveLibrariesCreateIndependentSameNamedFolders() {
        let app = launch(vip: true)
        let name = "Collection " + suffix()
        for module in modules {
            navigate(module, in: app)
            tap("folders.open.\(module)", in: app)
            XCTAssertFalse(app.buttons["folders.row.\(name)"].exists)
            createFolder(name, in: app)
            tap("folders.done", in: app)
            XCTAssertTrue(app.buttons["folders.open.\(module)"].label.contains(name))
            tap("folders.addExisting", in: app)
            XCTAssertTrue(app.buttons["folders.confirmItems"].waitForExistence(timeout: 5))
            tap("Cancel", in: app)
        }
        tab("Settings", index: 4, in: app)
        let benefit = app.staticTexts["settings.vipFolders"].firstMatch
        XCTAssertTrue(benefit.waitForExistence(timeout: 5))
        XCTAssertTrue(benefit.label.contains("VIP") && benefit.label.contains("folders"), benefit.label)
    }

    func testMoveExistingRootNoteImmediatelyAfterCreatingFolder() {
        let app = launch(vip: true)
        let entry = "Existing " + suffix(), folder = "Archive " + suffix()
        navigate("note", in: app)
        tap("diary.new", in: app)
        let title = app.descendants(matching: .any)["diary.title"].firstMatch
        title.tap()
        title.typeText(entry)
        tap("diary.editDone", in: app)
        tap("BackButton", in: app)
        XCTAssertTrue(note(entry, in: app).waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        login(app, with: ownerPassword)
        navigate("note", in: app)
        tap("folders.open.note", in: app)
        createFolder(folder, in: app)
        tap("folders.addItems", in: app)
        let choice = note(entry, in: app)
        XCTAssertTrue(choice.waitForExistence(timeout: 8))
        choice.tap()
        tap("folders.confirmItems", in: app)
        XCTAssertTrue(app.buttons["folders.undo"].waitForExistence(timeout: 5))
        XCTAssertTrue(note(entry, in: app).waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        login(app, with: ownerPassword)
        navigate("note", in: app)
        XCTAssertFalse(note(entry, in: app).exists)
        tap("folders.open.note", in: app)
        tap("folders.row.\(folder)", in: app)
        XCTAssertTrue(note(entry, in: app).waitForExistence(timeout: 8))
    }

    func testMoveRenameNestNotesAndRecoverOnRelaunchAndDowngrade() {
        let app = launch(vip: true)
        let tag = suffix(), source = "Inbox " + tag, renamed = "Trips " + tag
        let parent = "Archive " + tag, entry = "Diary " + tag
        navigate("note", in: app)
        tap("folders.open.note", in: app)
        createFolder(source, in: app)
        tap("folders.up", in: app)
        createFolder(parent, in: app)
        tap("folders.up", in: app)
        tap("folders.menu.\(source)", in: app)
        tap("folders.rename", in: app)
        let field = app.textFields["folders.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: source.count) + renamed)
        app.buttons["folders.save"].firstMatch.tapWhenStable()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        tap("folders.menu.\(renamed)", in: app)
        tap("folders.move", in: app)
        XCTAssertFalse(app.buttons["folders.destination.\(renamed)"].exists)
        tap("folders.destination.\(parent)", in: app)
        tap("folders.confirmMove", in: app)
        XCTAssertTrue(app.navigationBars[parent].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["folders.row.\(renamed)"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["folders.row.\(renamed)"].isHittable)
        tap("folders.row.\(renamed)", in: app)
        tap("diary.new", in: app)
        let title = app.descendants(matching: .any)["diary.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText(entry)
        tap("diary.editDone", in: app)
        tap("BackButton", in: app)
        XCTAssertTrue(note(entry, in: app).waitForExistence(timeout: 8), app.debugDescription)

        // Move the note back to the root using the row action.
        note(entry, in: app).swipeRight()
        tap("Move to Folder", in: app)
        tap("folders.destination.root", in: app)
        tap("folders.confirmMove", in: app)
        XCTAssertTrue(note(entry, in: app).waitForNonExistence(timeout: 5))
        tap("folders.open.note", in: app)
        tap("folders.up", in: app)
        tap("folders.up", in: app)
        tap("folders.done", in: app)
        XCTAssertTrue(note(entry, in: app).waitForExistence(timeout: 8))

        // Choose a nested destination directly from the root library.
        tap("folders.open.note", in: app)
        tap("folders.branch.\(parent)", in: app)
        tap("folders.menu.\(renamed)", in: app)
        tap("folders.collect", in: app)
        let choice = note(entry, in: app)
        XCTAssertTrue(choice.waitForExistence(timeout: 8))
        choice.tap()
        tap("folders.confirmItems", in: app)
        XCTAssertTrue(app.buttons["folders.undo"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["folders.open.note"].label.contains(renamed))
        XCTAssertTrue(note(entry, in: app).waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        login(app, with: ownerPassword)
        navigate("note", in: app)
        XCTAssertFalse(note(entry, in: app).exists)
        tap("folders.open.note", in: app)
        tap("folders.branch.\(parent)", in: app)
        tap("folders.row.\(renamed)", in: app)
        XCTAssertTrue(note(entry, in: app).waitForExistence(timeout: 8))

        // Expiration of the entitlement must preserve access to the note itself.
        app.terminate()
        let free = launch(vip: false)
        navigate("note", in: free)
        XCTAssertTrue(note(entry, in: free).waitForExistence(timeout: 8))
        tap("folders.open.note", in: free)
        XCTAssertTrue(free.staticTexts["vip.title"].waitForExistence(timeout: 5))

        free.terminate()
        let restored = launch(vip: true)
        navigate("note", in: restored)
        tap("folders.open.note", in: restored)
        tap("folders.branch.\(parent)", in: restored)
        tap("folders.menu.\(renamed)", in: restored)
        tap("folders.delete", in: restored)
        // The destructive confirmation is distinct from the folder's menu action.
        tap("Delete", in: restored)
        XCTAssertTrue(restored.buttons["folders.row.\(renamed)"].waitForNonExistence(timeout: 5))
        tap("folders.done", in: restored)
        XCTAssertTrue(restored.buttons["folders.open.note"].label.contains(parent))
        XCTAssertTrue(note(entry, in: restored).waitForExistence(timeout: 8), restored.debugDescription)
    }

    func testGuestCannotSeeOwnerFolderControlsOrNames() {
        let app = launch(vip: true, demo: true)
        let privateName = "Private " + suffix()
        navigate("note", in: app)
        tap("folders.open.note", in: app)
        createFolder(privateName, in: app)
        tap("folders.done", in: app)
        tab("Settings", index: 4, in: app)
        let row = app.cells.containing(.staticText, identifier: "Guest Mode").firstMatch
        for _ in 0..<8 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isHittable, app.debugDescription)
        let setup = row.buttons["Set Up"]
        if setup.exists { setup.tap() } else { row.buttons["Change Password"].tap() }
        let first = app.secureTextFields["6-8 digits"], confirm = app.secureTextFields["Confirm Guest Password"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.tap()
        first.typeText("830196")
        confirm.tap()
        confirm.typeText("830196")
        tap("Save", in: app)
        XCTAssertTrue(first.waitForNonExistence(timeout: 8))
        app.terminate()
        app.launch()
        login(app, with: "830196")
        for module in modules {
            navigate(module, in: app)
            XCTAssertFalse(app.buttons["folders.open.\(module)"].exists)
            XCTAssertFalse(app.staticTexts[privateName].exists)
            XCTAssertFalse(app.buttons["library.pickPhotos"].exists)
            XCTAssertFalse(app.buttons["library.pickFiles"].exists)
            XCTAssertFalse(app.buttons["diary.emptyNew"].exists)
        }
        XCTAssertFalse(app.buttons["diary.new"].exists)
    }

    func testCancellingDiaryDeletionKeepsTheEntry() {
        let app = launch(vip: false)
        navigate("note", in: app)
        let entry = "Delete check " + suffix()
        tap("diary.new", in: app)
        let title = app.descendants(matching: .any)["diary.title"].firstMatch
        title.tap()
        title.typeText(entry)
        tap("diary.editDone", in: app)
        tap("BackButton", in: app)

        let row = note(entry, in: app)
        for action in ["Cancel", "Delete"] {
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            row.swipeLeft()
            tap("diary.deleteRequest", in: app)
            let alert = app.alerts["Delete this entry?"]
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            alert.buttons[action].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    }

    func testImportTwoPhotosIntoFolderAndMoveSelectionToRoot() throws {
        let app = launch(vip: true)
        let folder = "Photos " + suffix()
        navigate("photo", in: app)
        tap("folders.open.photo", in: app)
        createFolder(folder, in: app)
        tap("folders.done", in: app)
        let emptyFolder = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Folder is Empty", "No items here"])).firstMatch
        XCTAssertTrue(emptyFolder.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["library.pickFiles"].exists)
        tap("library.pickPhotos", in: app)
        let photos = app.images.matching(identifier: "PXGGridLayout-Info")
        XCTAssertTrue(photos.element(boundBy: 1).waitForExistence(timeout: 12), app.debugDescription)
        for index in 0..<2 {
            photos.element(boundBy: index).coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        }
        let add = app.buttons.matching(NSPredicate(format: "label IN %@", ["Add", "Done", "添加", "完成"])).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let success = app.staticTexts["import.result"]
        XCTAssertTrue(success.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(success.label.contains("2"))
        tap("import.done", in: app)

        let grid = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "vault.photo."))
        XCTAssertTrue(grid.element(boundBy: 1).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(grid.count, 2)
        let imported = try grid.allElementsBoundByIndex.map { tile in
            (id: tile.identifier, name: try XCTUnwrap(tile.value as? String))
        }
        tap("Select", in: app)
        tap("Select All", in: app)
        XCTAssertTrue(app.staticTexts["Selected 2 items"].exists, app.debugDescription)
        tap("folders.batchMove", in: app)
        let photoID = String(imported[0].id.dropFirst("vault.photo.".count))
        tap("folders.preview." + photoID, in: app)
        XCTAssertTrue(app.descendants(matching: .any)["folders.preview.content"].firstMatch.waitForExistence(timeout: 10))
        tap("folders.preview.close", in: app)
        tap("folders.destination.root", in: app)
        tap("folders.confirmMove", in: app)
        XCTAssertTrue(app.staticTexts["No items here"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["folders.emptyCollect"].exists)
        XCTAssertTrue(app.buttons["folders.open.photo"].label.contains(folder))
        XCTAssertEqual(grid.count, 0)
        XCTAssertTrue(app.buttons["library.viewMoved"].exists)
        XCTAssertTrue(app.buttons["library.searchAll"].exists)

        tap("library.viewMoved", in: app)
        for photo in imported {
            tap(photo.id, in: app)
            XCTAssertTrue(app.staticTexts[photo.name].waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(app.activityIndicators.firstMatch.waitForNonExistence(timeout: 8))
            XCTAssertFalse(app.buttons["Retry"].exists, app.debugDescription)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Root photo preview " + photo.id
            screenshot.lifetime = .keepAlways
            self.add(screenshot)
            tap("xmark", in: app)
        }

        tap("folders.open.photo", in: app)
        tap("folders.row.\(folder)", in: app)
        tap("folders.emptyCollect", in: app)
        let row = app.buttons["folders.choice." + photoID]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let confirm = app.buttons["folders.confirmItems"]
        XCTAssertFalse(confirm.isEnabled)
        row.tap()
        XCTAssertTrue(confirm.isEnabled)
        tap("folders.preview." + photoID, in: app)
        XCTAssertTrue(app.descendants(matching: .any)["folders.preview.content"].firstMatch.waitForExistence(timeout: 10))
        tap("folders.preview.close", in: app)
        XCTAssertTrue(row.isSelected)
        XCTAssertTrue(app.navigationBars[folder].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Move picker with photo thumbnails and selection"
        screenshot.lifetime = .keepAlways
        self.add(screenshot)
        confirm.tap()
        XCTAssertTrue(app.buttons[imported[0].id].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons[imported[1].id].exists)

        let search = app.searchFields.firstMatch
        if !search.isHittable { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(imported[1].name)
        let rootPhoto = app.buttons[imported[1].id]
        XCTAssertTrue(rootPhoto.waitForExistence(timeout: 5))
        XCTAssertTrue((rootPhoto.value as? String)?.contains("Root folder") == true)
        tap("This folder", in: app)
        XCTAssertTrue(rootPhoto.waitForNonExistence(timeout: 5))
        tap("All folders", in: app)
        XCTAssertTrue(rootPhoto.waitForExistence(timeout: 5))
    }

    private func launch(vip: Bool, demo: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-hasUnlockedUnlimited", vip ? "YES" : "NO",
                               "-DemoModeEnabled", demo ? "YES" : "NO"]
        app.launch()
        login(app, with: ownerPassword)
        return app
    }

    private func login(_ app: XCUIApplication, with password: String) {
        let field = app.secureTextFields["Enter password"]
        XCTAssertTrue(field.waitForExistence(timeout: 12), app.debugDescription)
        let confirm = app.secureTextFields["Re-enter password"]
        let fresh = confirm.exists
        field.tap()
        field.typeText(fresh ? password : password + "\n")
        if fresh {
            confirm.tap()
            confirm.typeText(password + "\n")
        }
        XCTAssertTrue(app.buttons["Photos"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
    }

    private func navigate(_ module: String, in app: XCUIApplication) {
        switch module {
        case "photo": tab("Photos", index: 0, in: app)
        case "video", "audio":
            tab("Media", index: 1, in: app)
            let segment = app.segmentedControls.buttons[module == "video" ? "Videos" : "Audio"]
            XCTAssertTrue(segment.waitForExistence(timeout: 5), app.debugDescription)
            segment.tap()
        case "document": tab("Files", index: 2, in: app)
        default: tab("Notes", index: 3, in: app)
        }
    }

    private func tab(_ name: String, index: Int, in app: XCUIApplication) {
        let sidebar = app.buttons["vault.category.\(index)"]
        if sidebar.exists && sidebar.isHittable { sidebar.tap() }
        else { app.buttons[name].firstMatch.tap() }
    }

    private func createFolder(_ name: String, in app: XCUIApplication) {
        tap("folders.create", in: app)
        let field = app.textFields["folders.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(name)
        app.buttons["folders.save"].firstMatch.tapWhenStable()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5), app.debugDescription)
    }

    private func note(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    private func tap(_ id: String, in app: XCUIApplication) {
        let button = app.buttons[id].firstMatch
        // Repeated runs leave other synthetic folders in the sorted, lazily loaded list.
        let directoryRow = ["folders.row.", "folders.menu.", "folders.branch.", "folders.destination."]
            .contains(where: id.hasPrefix)
        if directoryRow && !button.waitForExistence(timeout: 1.5) {
            let list = app.collectionViews.firstMatch
            if list.exists {
                for _ in 0..<3 where !button.exists { list.swipeUp() }
                for _ in 0..<4 where !button.exists { list.swipeDown() }
            }
        }
        XCTAssertTrue(button.waitForExistence(timeout: 6), "Missing \(id)\n\(app.debugDescription)")
        button.tap()
    }

    private func suffix() -> String { String(UUID().uuidString.prefix(6)) }
}
