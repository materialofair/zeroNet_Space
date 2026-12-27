import XCTest

/// Paired with FolderInteractionFixtureTests on fresh SealedPocket-Folders-* simulators.
@MainActor
final class FolderInteractionUITests: XCTestCase {
    private let app = XCUIApplication()
    private var device: String { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "" }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("SealedPocket-Folders-") == true)
    }

    private func start(chinese: Bool = true, large: Bool = false) {
        app.launchArguments = ["-AppleLanguages", chinese ? "(zh-Hans)" : "(en)", "-AppleLocale", chinese ? "zh_CN" : "en_US",
                               "-hasUnlockedUnlimited", "YES", "-DemoModeEnabled", "NO"]
        if large {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
                                    "-AppleInterfaceStyle", "Dark", "-UIUserInterfaceStyle", "Dark"]
        }
        app.launch()
        let field = app.secureTextFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        XCTAssertEqual(app.secureTextFields.count, 1, "Run the fixture first")
        field.tap()
        // On iPad, submitting in the same keystroke sequence as the input can
        // leave XCTest waiting on keyboard animations after the vault opens.
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        if pad { XCTAssertTrue(field.waitForStableHitTarget()) }
        field.typeText(device + (pad ? "" : "\n"))
        if pad {
            app.buttons[chinese ? "解锁" : "Unlock"].firstMatch.tapWhenStable()
        }
        XCTAssertTrue(app.buttons["folders.open.photo"].waitForExistence(timeout: 15))
    }

    private func tap(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[identifier].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8), identifier, file: file, line: line)
        button.tap()
    }

    private func capture(_ name: String) {
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private var photos: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vault.photo.'"))
    }

    private func navigate(_ module: String, chinese: Bool = false) {
        let tab: (String, Int)
        switch module {
        case "photo": tab = (chinese ? "相片" : "Photos", 0)
        case "video", "audio": tab = (chinese ? "影音" : "Media", 1)
        case "document": tab = (chinese ? "文件" : "Files", 2)
        default: tab = (chinese ? "笔记" : "Notes", 3)
        }
        let sidebar = app.buttons["vault.category.\(tab.1)"]
        let entry = sidebar.exists && sidebar.isHittable ? sidebar : app.buttons[tab.0].firstMatch
        if !entry.isSelected { entry.tap() }
        if module == "video" || module == "audio" {
            let video = chinese ? "视频" : "Videos"
            let audio = chinese ? "音频" : "Audio"
            let segment = app.segmentedControls.buttons[module == "video" ? video : audio]
            XCTAssertTrue(segment.waitForExistence(timeout: 5))
            if !segment.isSelected { segment.tap() }
        }
        XCTAssertTrue(app.buttons["folders.open.\(module)"].waitForExistence(timeout: 8))
    }

    func testFolderEntryAndBrowser() {
        start()
        let first = photos.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(first.isHittable)
        XCTAssertLessThan(first.frame.minY, app.frame.height * 0.6)
        capture("photos-home")
        tap("folders.open.photo")
        XCTAssertTrue(app.buttons["folders.create"].waitForExistence(timeout: 6))
        capture("photos-folders")
        tap("folders.branch.海边旅行")
        XCTAssertTrue(app.buttons["folders.row.第一天"].waitForExistence(timeout: 5))
        capture("photos-tree")
        tap("folders.row.第一天")
        XCTAssertTrue(app.buttons["folders.back"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["folders.open.photo"].label.contains("第一天"))
        tap("folders.back")
        XCTAssertTrue(app.buttons["folders.shortcut.第一天"].waitForExistence(timeout: 6))
        capture("photos-trip")
        tap("folders.back")
        XCTAssertTrue(first.waitForExistence(timeout: 6))
    }

    func testFolderControlsExposeDistinctLabelsAndReachableTargets() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Accessibility audits require iOS 17") }
        start()
        continueAfterFailure = true
        func control(_ id: String, named label: String, line: UInt = #line) -> XCUIElement {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 6), id, line: line)
            XCTAssertTrue(button.isHittable, id, line: line)
            XCTAssertTrue(button.label.contains(label), "\(id) — \(button.label)", line: line)
            let frame = button.frame
            XCTAssertGreaterThanOrEqual(min(frame.width, frame.height), 44, id, line: line)
            return button
        }
        _ = control("folders.quickCreate", named: "新建文件夹")
        let trip = control("folders.shortcut.海边旅行", named: "海边旅行")
        XCTAssertTrue((trip.value as? String)?.contains("个项目") == true)
        control("folders.open.photo", named: "文件夹").tap()
        _ = control("folders.row.海边旅行", named: "海边旅行")
        _ = control("folders.branch.海边旅行", named: "子文件夹")
        _ = control("folders.menu.海边旅行", named: "编辑文件夹")
        _ = control("folders.create", named: "新建文件夹")
        _ = control("folders.addItems", named: "移入项目")
        try app.performAccessibilityAudit(for: .sufficientElementDescription)
        tap("folders.branch.海边旅行")
        _ = control("folders.breadcrumb.root", named: "根目录")
        control("folders.up", named: "上一级").tap()
        tap("folders.row.海边旅行")
        _ = control("folders.back", named: "上一级")
        _ = control("folders.addExisting", named: "移入项目")
    }

    func testSwitchScopeAndUndoMoveToSameNamedSubfolder() {
        start()
        let rootCount = photos.count
        app.segmentedControls.buttons["全部"].tap()
        XCTAssertGreaterThan(photos.count, rootCount)
        tap("folders.shortcut.海边旅行")
        tap("folders.back")
        XCTAssertTrue(app.segmentedControls.buttons["全部"].isSelected)
        app.segmentedControls.buttons["未归档"].tap()
        XCTAssertEqual(photos.count, rootCount)
        tap("folders.select.photo")
        let source = photos.firstMatch.identifier
        tap(source)
        XCTAssertTrue(app.buttons[source].isSelected)
        capture("photos-selection")
        tap("folders.batchMove")
        let confirm = app.buttons["folders.confirmMove"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled)
        tap("folders.destination.root")
        XCTAssertFalse(confirm.isEnabled)
        let destination = app.buttons.matching(NSPredicate(format:
            "identifier == %@ AND label CONTAINS %@", "folders.destination.票据", "海边旅行")).firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        destination.tap()
        XCTAssertTrue(confirm.isEnabled)
        XCTAssertTrue(app.staticTexts["folders.destinationPath"].label.contains("海边旅行 / 票据"))
        capture("photos-destination")
        tap("folders.cancelMove")
        XCTAssertTrue(app.buttons[source].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons[source].isSelected)
        tap("folders.batchMove")
        destination.tap()
        confirm.tap()
        XCTAssertTrue(app.buttons["folders.undo"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons[source].exists)
        capture("photos-moved")
        tap("folders.undo")
        XCTAssertTrue(app.buttons[source].waitForExistence(timeout: 8))
        XCTAssertEqual(photos.count, rootCount)
    }

    func testViewThenUndoRestoresEachItemToItsOwnFolder() {
        start()
        app.segmentedControls.buttons["全部"].tap()
        let loose = photos.matching(NSPredicate(format: "value BEGINSWITH 'Coast 1,'")).firstMatch
        let filed = photos.matching(NSPredicate(format: "value BEGINSWITH 'Ferry'")).firstMatch
        XCTAssertTrue(loose.waitForExistence(timeout: 5))
        XCTAssertTrue(filed.waitForExistence(timeout: 5))
        let sources = [loose, filed].map { ($0.identifier, $0.value as? String) }
        XCTAssertTrue(sources[0].1?.contains("根目录") == true)
        XCTAssertTrue(sources[1].1?.contains("海边旅行") == true)
        tap("folders.select.photo")
        for (id, _) in sources { tap(id) }
        tap("folders.batchMove")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("家人")
        let target = app.buttons["folders.destination.家人"].firstMatch
        target.tapWhenStable()
        XCTAssertTrue(target.isSelected)
        let path = app.staticTexts["folders.destinationPath"].firstMatch
        XCTAssertTrue(path.waitForExistence(timeout: 5))
        XCTAssertEqual(path.label, "家人")
        app.buttons["folders.confirmMove"].firstMatch.tapWhenStable()
        tap("library.viewMoved")
        XCTAssertTrue(app.buttons["folders.open.photo"].label.contains("家人"))
        for (id, _) in sources { XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 5)) }
        tap("folders.undo")
        for (id, _) in sources { XCTAssertTrue(app.buttons[id].waitForNonExistence(timeout: 5)) }
        tap("folders.back")
        XCTAssertTrue(app.segmentedControls.buttons["全部"].isSelected)
        for (id, path) in sources {
            XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 6))
            XCTAssertEqual(app.buttons[id].value as? String, path)
        }
    }

    func testBatchMoveAcrossVideoAudioDocumentAndDiary() {
        start(chinese: false)
        for module in ["video", "audio", "document", "note"] {
            navigate(module)
            tap("folders.select.\(module)")
            let picks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'folders.pick.'"))
            XCTAssertTrue(picks.element(boundBy: 1).waitForExistence(timeout: 6), module)
            let original = picks.count
            let single = picks.firstMatch
            single.tap()
            XCTAssertTrue(single.isSelected)
            single.tap()
            XCTAssertFalse(single.isSelected)
            tap("folders.selectAll")
            XCTAssertTrue(single.isSelected)
            capture(module + "-selection")
            tap("folders.batchMove")
            tap("folders.destination.家人")
            tap("folders.confirmMove")
            XCTAssertTrue(app.buttons["folders.undo"].waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["folders.select.\(module)"].exists, module)
            if module == "video" { checkPlaybackInDestination() }
            tap("folders.undo")
            if module == "video" { tap("folders.back") }
            tap("folders.select.\(module)")
            XCTAssertEqual(picks.count, original)
            tap("folders.cancelSelection")
            XCTAssertTrue(app.buttons["folders.open.\(module)"].waitForExistence(timeout: 5))
        }
    }

    private func checkPlaybackInDestination() {
        tap("library.viewMoved")
        let path = app.buttons["folders.open.video"]
        XCTAssertTrue(path.waitForExistence(timeout: 5))
        XCTAssertTrue(path.label.contains("家人"))
        let clip = app.buttons.matching(NSPredicate(format: "value == %@", "Clip")).firstMatch
        XCTAssertTrue(clip.waitForExistence(timeout: 6))
        clip.tap()
        // The encrypted fixture is a one-second H.264 clip. Check the player,
        // not just the thumbnail or the title in the destination folder.
        XCTAssertTrue(app.buttons["More"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["00:01"].waitForExistence(timeout: 12))
        capture("video-loaded-in-folder")
        tap("xmark")
        XCTAssertTrue(app.buttons["folders.undo"].waitForExistence(timeout: 8))
        XCTAssertTrue(path.label.contains("家人"))
    }

    func testSwitchingLibrariesKeepsEachFolderUntilRelaunch() {
        start()
        let libraries = [("video", "海边旅行"), ("audio", "待读"), ("document", "海边旅行"), ("note", "待读")]
        for (module, folder) in libraries {
            navigate(module, chinese: true)
            let shortcut = app.buttons["folders.shortcut.\(folder)"].firstMatch
            XCTAssertTrue(shortcut.waitForExistence(timeout: 5), module)
            capture("\(module)-home")
            shortcut.tap()
            XCTAssertTrue(app.buttons["folders.back"].waitForExistence(timeout: 5), module)
            XCTAssertTrue(app.buttons["folders.open.\(module)"].label.contains(folder))
        }
        navigate("photo", chinese: true)
        XCTAssertFalse(app.buttons["folders.back"].exists)
        for (module, folder) in libraries {
            navigate(module, chinese: true)
            XCTAssertTrue(app.buttons["folders.open.\(module)"].label.contains(folder), module)
            XCTAssertTrue(app.buttons["folders.back"].exists, module)
            if module == "video" || module == "audio" { capture("\(module)-resumed") }
        }
        app.terminate()
        start()
        for (module, _) in libraries {
            navigate(module, chinese: true)
            XCTAssertFalse(app.buttons["folders.back"].exists, module)
        }
    }

    func testAudioPlaybackControlsClearWhenNavigatingAndSelecting() {
        start()
        navigate("audio", chinese: true)
        let slider = app.sliders["播放进度"].firstMatch
        let play = app.buttons["播放"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 6))
        play.tap()
        XCTAssertTrue(slider.waitForExistence(timeout: 10))
        tap("folders.shortcut.待读")
        XCTAssertTrue(slider.waitForNonExistence(timeout: 6))
        tap("folders.back")
        XCTAssertTrue(play.waitForExistence(timeout: 6))
        XCTAssertFalse(slider.exists)
        play.tap()
        XCTAssertTrue(slider.waitForExistence(timeout: 10))
        tap("folders.select.audio")
        tap("folders.cancelSelection")
        XCTAssertTrue(play.waitForExistence(timeout: 6))
        XCTAssertFalse(slider.exists)
    }

    func testMovingVideoFolderFromShortcutFollowsItsNewParent() {
        start()
        navigate("video", chinese: true)
        tap("folders.shortcut.海边旅行")
        let child = app.buttons["folders.shortcut.第一天"].firstMatch
        let path = app.buttons["folders.open.video"]
        for destination in ["家人", "海边旅行"] {
            XCTAssertTrue(child.waitForExistence(timeout: 5))
            child.press(forDuration: 1.1)
            tap("folders.move")
            let confirm = app.buttons["folders.confirmMove"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            XCTAssertFalse(confirm.isEnabled)
            XCTAssertFalse(app.buttons["folders.destination.第一天"].exists)
            tap("folders.destination." + destination)
            XCTAssertTrue(confirm.isEnabled)
            if destination == "家人" { capture("video-move-folder") }
            confirm.tap()
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
            XCTAssertTrue(path.label.contains("第一天"))
            XCTAssertTrue(path.label.contains(destination))
            if destination == "家人" { capture("video-relocated") }
            tap("folders.back")
            XCTAssertTrue(path.label.contains(destination))
            XCTAssertTrue(child.waitForExistence(timeout: 5))
        }
    }

    func testLongPressPinsNestedFolderAcrossLaunchesAndSearchShowsParents() {
        start()
        tap("folders.shortcut.海边旅行")
        let child = app.buttons["folders.shortcut.票据"].firstMatch
        XCTAssertTrue(child.waitForExistence(timeout: 5))
        child.press(forDuration: 1.1)
        tap("folders.pin")
        tap("folders.back")
        XCTAssertTrue(child.waitForExistence(timeout: 5))
        XCTAssertTrue(child.label.contains("海边旅行"))
        app.terminate()
        start()
        XCTAssertTrue(child.waitForExistence(timeout: 6))
        XCTAssertTrue(child.isHittable)
        capture("photos-pinned")
        child.press(forDuration: 1.1)
        tap("folders.pin")
        XCTAssertTrue(child.waitForNonExistence(timeout: 6))
        tap("folders.open.photo")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("票据")
        let tickets = app.buttons.matching(identifier: "folders.row.票据")
        XCTAssertTrue(tickets.element(boundBy: 1).waitForExistence(timeout: 5))
        XCTAssertEqual(tickets.count, 2)
        let labels = tickets.allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(labels.contains { $0.contains("海边旅行") })
        XCTAssertTrue(labels.contains { $0.contains("家人") })
        capture("photos-search")
        tickets.firstMatch.tap()
        XCTAssertTrue(app.buttons["folders.back"].waitForExistence(timeout: 6))
    }

    func testSwipeActionsPinAndRenameWithoutOpeningFolder() {
        start()
        tap("folders.open.photo")
        let trip = app.buttons["folders.row.海边旅行"]
        XCTAssertTrue(trip.waitForExistence(timeout: 5))
        func swipe(leading: Bool) {
            let left = trip.coordinate(withNormalizedOffset: .init(dx: 0.18, dy: 0.5))
            let right = trip.coordinate(withNormalizedOffset: .init(dx: 0.96, dy: 0.5))
            (leading ? left : right).press(forDuration: 0.08, thenDragTo: leading ? right : left,
                                          withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        swipe(leading: true)
        let pin = app.buttons["置顶"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        capture("swipe-pin")
        pin.tap()
        let pinned = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                        "folders.row.海边旅行", "已置顶")).firstMatch
        XCTAssertTrue(pinned.waitForExistence(timeout: 5))
        swipe(leading: true)
        tap("取消置顶")
        XCTAssertTrue(pinned.waitForNonExistence(timeout: 5))
        swipe(leading: false)
        tap("重命名文件夹")
        let field = app.textFields["folders.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "海边旅行")
        app.navigationBars["重命名文件夹"].buttons["取消"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(trip.exists)
        tap("folders.cancel")
        XCTAssertTrue(app.buttons["folders.quickCreate"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["folders.back"].exists)
    }

    func testLargeTextAndDarkMode() {
        let previous = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = previous }
        XCUIDevice.shared.appearance = .dark
        XCTAssertEqual(XCUIDevice.shared.appearance, .dark)
        start(large: true)
        XCTAssertTrue(app.buttons["folders.quickCreate"].isHittable)
        XCTAssertTrue(photos.firstMatch.isHittable)
        capture("large-home")
        tap("folders.open.photo")
        XCTAssertTrue(app.buttons["folders.create"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["folders.create"].isHittable)
        XCTAssertTrue(app.buttons["folders.addItems"].isHittable)
        capture("large-folders")
        tap("folders.branch.海边旅行")
        tap("folders.row.第一天")
        tap("folders.back")
    }

    private func nameFolder(_ name: String) {
        let field = app.textFields["folders.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText(name)
        // For an import the name editor sits over a filtered destination list.
        // Let both accessibility snapshots complete even on a busy iPad simulator.
        app.buttons["folders.save"].firstMatch.tapWhenStable(timeout: 20)
        XCTAssertTrue(field.waitForNonExistence(timeout: 6))
    }

    func testDuplicateNameKeepsDraftAndAllowsCorrection() throws {
        start()
        tap("folders.shortcut.家人")
        XCTAssertTrue(app.buttons["folders.back"].waitForExistence(timeout: 6))
        tap("folders.quickCreate")
        let field = app.textFields["folders.name"]
        let save = app.buttons["folders.save"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        XCTAssertFalse(save.isEnabled)
        field.tap()
        field.typeText("票据")
        let suggestion = app.buttons["folders.useName"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 6))
        XCTAssertTrue(suggestion.isHittable)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(field.value as? String, "票据")
        capture("name-conflict")
        let offered = suggestion.label
        suggestion.tap()
        XCTAssertTrue(suggestion.waitForNonExistence(timeout: 5))
        let corrected = try XCTUnwrap(field.value as? String)
        XCTAssertTrue(corrected.hasPrefix("票据 "))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(Int(corrected.dropFirst(3))), 2)
        XCTAssertTrue(offered.contains(corrected))
        XCTAssertTrue(save.isEnabled)
        save.tapWhenStable()
        XCTAssertTrue(field.waitForNonExistence(timeout: 6))
        let opened = app.buttons["folders.open.photo"]
        XCTAssertTrue(opened.label.contains(corrected), opened.label)
        XCTAssertTrue(opened.label.contains("家人"), opened.label)
        capture("name-corrected")
        tap("folders.back")
        XCTAssertTrue(app.buttons["folders.open.photo"].label.contains("家人"))
        XCTAssertTrue(app.buttons["folders.shortcut.票据"].exists)
    }

    func testQuickCreateAndCollectOnlyFilteredItems() {
        start(chinese: false)
        let name = "Sorted " + UUID().uuidString.prefix(5)
        tap("folders.quickCreate")
        nameFolder(String(name))
        let back = app.buttons["folders.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["folders.open.photo"].label.contains(name))
        capture("quick-empty")
        tap("folders.addExisting")
        let confirm = app.buttons["folders.confirmItems"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        XCTAssertFalse(confirm.isEnabled)
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("Coast 7")
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'folders.choice.'"))
        XCTAssertTrue(choices.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(choices.count, 1)
        tap("folders.chooseAll")
        XCTAssertTrue(confirm.isEnabled)
        capture("source-filter")
        confirm.tap()
        XCTAssertTrue(app.buttons["folders.undo"].waitForExistence(timeout: 6))
        XCTAssertEqual(photos.count, 1)
        tap("folders.undo")
        XCTAssertTrue(photos.firstMatch.waitForNonExistence(timeout: 6))
        back.tap()
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 6))
    }

    func testImportIntoNewSubfolderAndOpenExactReceipt() {
        start()
        tap("photos.import")
        tap("folders.import.photo")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("家人")
        let targetRow = app.buttons["folders.destination.家人"]
        XCTAssertTrue(targetRow.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["folders.confirmMove"].isEnabled)
        XCTAssertTrue(targetRow.isHittable)
        targetRow.tapWhenStable()
        XCTAssertTrue(app.staticTexts["folders.destinationPath"].waitForExistence(timeout: 6))
        XCTAssertTrue(targetRow.isSelected)
        XCTAssertTrue(app.buttons["folders.confirmMove"].isEnabled)
        capture("import-parent")
        tap("folders.newDestination")
        let child = "Trip " + String(UUID().uuidString.prefix(5))
        nameFolder(child)
        let path = app.staticTexts["folders.destinationPath"]
        XCTAssertTrue(path.waitForExistence(timeout: 5))
        XCTAssertTrue(path.label.contains("家人 / " + child))
        tap("folders.confirmMove")
        let target = app.buttons["folders.import.photo"]
        XCTAssertTrue(target.waitForExistence(timeout: 6))
        XCTAssertTrue(target.label.contains(child))
        capture("import-target")
        tap("import.photos")
        let pick = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 15))
        pick.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        let add = app.buttons.matching(NSPredicate(format: "label IN %@", ["Add", "Done", "添加", "完成"])).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        add.tap()
        XCTAssertTrue(app.staticTexts["import.result"].waitForExistence(timeout: 25))
        let open = app.buttons["import.destination.photo"]
        XCTAssertTrue(open.waitForExistence(timeout: 6))
        XCTAssertTrue(open.label.contains(child))
        open.tap()
        XCTAssertTrue(app.buttons["folders.back"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["folders.open.photo"].label.contains(child))
        XCTAssertEqual(photos.count, 1)
        tap("folders.back")
        XCTAssertTrue(app.buttons["folders.open.photo"].label.contains("家人"))
    }

    func testPersonalizedFolderPersistsAndCanBeReset() {
        start()
        let shortcut = app.buttons["folders.shortcut.海边旅行"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 5))
        shortcut.press(forDuration: 1.1)
        tap("folders.customize")
        tap("folders.tint.4")
        tap("folders.symbol.3")
        XCTAssertTrue(app.buttons["folders.symbol.3"].isSelected)
        capture("customize")
        tap("folders.styleSave")
        XCTAssertTrue(shortcut.waitForExistence(timeout: 6))
        capture("custom-home")
        app.terminate()
        start()
        tap("folders.open.photo")
        tap("folders.menu.海边旅行")
        tap("folders.customize")
        XCTAssertTrue(app.buttons["folders.symbol.3"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["folders.tint.4"].isSelected)
        XCTAssertTrue(app.buttons["folders.symbol.3"].isSelected)
        tap("folders.styleReset")
        XCTAssertTrue(app.buttons["folders.tint.0"].isSelected)
        XCTAssertTrue(app.buttons["folders.symbol.0"].isSelected)
        tap("folders.styleSave")
    }
}
