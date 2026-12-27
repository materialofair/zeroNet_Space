import XCTest

/// Exercises empty, disposable devices only. The hardware prompt is kept
/// separate from the unit tests that substitute a controlled credential store.
@MainActor
final class OwnerConvenienceUITests: XCTestCase {
    let app = XCUIApplication()
    let example = "Fictional-bay-4821"
    private var deviceName: String { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "" }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(deviceName.hasPrefix("SealedPocket-Plus-"))
    }

    func launch(_ chinese: Bool = false, vip: Bool = false) {
        let flag = vip ? "YES" : "NO"
        app.launchArguments = ["-AppleLanguages", chinese ? "(zh-Hans)" : "(en)", "-AppleLocale", chinese ? "zh_CN" : "en_US",
                               "-hasUnlockedUnlimited", flag, "-DemoModeEnabled", flag]
        app.launch()
        let field = app.secureTextFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        let fresh = app.secureTextFields.count == 2
        field.tapWhenStable()
        field.typeText(fresh ? example : example + "\n")
        if fresh {
            let confirm = app.secureTextFields.element(boundBy: 1)
            confirm.tapWhenStable()
            confirm.typeText(example + "\n")
        }
        XCTAssertTrue(app.buttons[chinese ? "设置" : "Settings"].firstMatch.waitForExistence(timeout: 12))
    }

    func tap(_ id: String) {
        let button = app.buttons[id].firstMatch
        for _ in 0..<4 {
            if button.waitForExistence(timeout: 1.5), button.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(button.isHittable, app.debugDescription)
        button.tap()
    }

    func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "iPhone-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func ownerCheck() {
        let password = app.secureTextFields["spaces.ownerPassword"].firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 8))
        password.tap()
        password.typeText(example + "\n")
    }

    func testSystemPhotosRequiresShareInboxOptIn() throws {
        try XCTSkipUnless(deviceName == "SealedPocket-Plus-Share")
        let host = systemPhoto()
        openExtension(in: host)
        XCTAssertTrue(host.staticTexts["receive.message"].firstMatch.waitForExistence(timeout: 10), host.debugDescription)
        XCTAssertFalse(host.buttons["receive.accept"].firstMatch.exists)
        captureSystem("inbox-disabled")
        host.buttons["receive.close"].firstMatch.tap()
        host.terminate()
    }

    func testReceiveFromSystemPhotosWhileLockedAndChooseAfterUnlock() throws {
        try XCTSkipUnless(deviceName == "SealedPocket-Plus-Share")
        launch(true)
        openInbox(enable: true)
        app.terminate()
        sendToInbox(systemPhoto())
        acceptIncoming(1, saved: 1)
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vault.photo.'"))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        tiles.firstMatch.tap()
        XCTAssertTrue(app.images["vault.photo.loaded"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        capture("inbox-photo")
    }

    func testReceiveSystemPhotoIntoNewFolderAndReopenIt() throws {
        try XCTSkipUnless(deviceName == "SealedPocket-Plus-Share")
        launch(true, vip: true)
        openInbox(enable: true)
        app.terminate()
        sendToInbox(systemPhoto())
        let folder = "Inbox " + String(UUID().uuidString.prefix(6))
        acceptIncoming(1, saved: 1, creatingFolder: folder)
        app.terminate()
        launch(true, vip: true)
        tap("folders.shortcut.\(folder)")
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vault.photo.'"))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(tiles.count, 1)
        XCTAssertTrue(app.buttons["folders.open.photo"].label.contains(folder))
        capture("inbox-in-folder")
        tiles.firstMatch.tap()
        XCTAssertTrue(app.images["vault.photo.loaded"].firstMatch.waitForExistence(timeout: 10))
        app.terminate()
        launch(true, vip: true)
        openInbox(enable: false)
    }

    func testReceiveFromFilesWhileLockedAndPauseInboxWithExistingCopy() throws {
        try XCTSkipUnless(deviceName == "SealedPocket-Plus-Share")
        launch(true)
        openInbox(enable: true)
        app.terminate()
        sendToInbox(systemPDF())
        launch(true)
        openInbox(enable: false)
        let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'inbox.item.'"))
        XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(pending.firstMatch.label.contains("TravelDemo"), app.debugDescription)
        pending.firstMatch.tap()
        tap("inbox.discard")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        app.alerts.firstMatch.buttons["取消"].tap()
        XCTAssertTrue(pending.firstMatch.exists)
        app.terminate()
        acceptIncoming(1, saved: 1)
    }

    func testOwnerRecheckAndPasswordFallbackOnUnenrolledDevice() throws {
        try XCTSkipUnless(deviceName == "SealedPocket-Plus-Biometry")
        launch(true)
        tap("设置")
        tap("bio.open")
        let field = app.secureTextFields["spaces.ownerPassword"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["bio.enable"].exists)
        field.tap()
        field.typeText("Fictional-Wrong-19\n")
        XCTAssertTrue(app.buttons["spaces.verify"].wait(for: \.isEnabled, toEqual: false, timeout: 6))
        XCTAssertFalse(app.buttons["bio.enable"].exists)
        ownerCheck()
        XCTAssertTrue(app.buttons["bio.enable"].waitForExistence(timeout: 10))
        capture("bio-settings")
        tap("bio.enable")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["bio.enabled"].exists)
        alert.buttons.firstMatch.tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bio.unlock"].exists)
        let password = app.secureTextFields.firstMatch
        password.tap()
        password.typeText(example)
        tap("解锁")
        XCTAssertTrue(app.buttons["设置"].firstMatch.waitForExistence(timeout: 10))
    }

    func testScanIndexIsOptionalFindsCorrectPageAndDiaryImageAndCanBeRevoked() throws {
        try XCTSkipUnless(deviceName == "SealedPocket-Plus-Scans")
        launch(true, vip: true)
        tap("lookup.open")
        let consent = app.switches["scan.consent"].firstMatch
        if !consent.waitForExistence(timeout: 3) {
            tap("lookup.manage")
            tap("lookup.clear")
            tap("lookup.confirmClear")
        }
        XCTAssertTrue(consent.waitForExistence(timeout: 8))
        XCTAssertEqual(consent.value as? String, "0")
        XCTAssertEqual(app.switches["visual.consent"].firstMatch.value as? String, "0")
        consent.coordinate(withNormalizedOffset: .init(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(consent.value as? String, "1")
        capture("scans-consent")
        tap("lookup.enable")
        let ready = app.staticTexts["lookup.ready"].firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 90), app.debugDescription)
        let field = app.textFields["lookup.field"].firstMatch
        field.tap()
        field.typeText("7316\n")
        let pdf = app.buttons["lookup.result.pdf"].firstMatch
        let note = app.buttons["lookup.result.diary"].firstMatch
        XCTAssertTrue(pdf.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        capture("scans-results")
        tap("lookup.result.pdf")
        let page = app.buttons["pdf.pageIndicator"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 12))
        XCTAssertTrue(page.wait(for: \.label, toEqual: "2 / 2", timeout: 10))
        capture("scans-jump")
        tap("lookup.previewClose")
        tap("lookup.result.diary")
        XCTAssertTrue(app.descendants(matching: .any)["diary.body"].firstMatch.waitForExistence(timeout: 12))
        capture("scans-diary")
        tap("lookup.previewClose")
        tap("lookup.close")
        app.terminate()
        launch(true, vip: true)
        tap("lookup.open")
        XCTAssertTrue(ready.waitForExistence(timeout: 25))
        field.tap()
        field.typeText("7316\n")
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        XCTAssertTrue(pdf.waitForExistence(timeout: 10))
        tap("lookup.manage")
        tap("scan.manage")
        tap("scan.confirm")
        XCTAssertTrue(ready.waitForExistence(timeout: 30))
        field.tap()
        field.typeText("7316\n")
        let noMatches = app.descendants(matching: .any)["lookup.noResults"].firstMatch
        XCTAssertTrue(noMatches.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(note.exists)
        XCTAssertFalse(pdf.exists)
        capture("scans-revoked")
        tap("lookup.manage")
        tap("lookup.clear")
        tap("lookup.confirmClear")
        XCTAssertTrue(consent.waitForExistence(timeout: 8))
        XCTAssertEqual(consent.value as? String, "0")
    }

    func testVisualSearchConsentColorSimilarityAndRevocation() throws {
        try XCTSkipUnless(deviceName == "SealedPocket-Plus-Scenes")
        launch(true, vip: true)
        tap("lookup.open")
        let consent = app.switches["visual.consent"].firstMatch
        if !consent.waitForExistence(timeout: 3) {
            tap("lookup.manage")
            tap("lookup.clear")
            tap("lookup.confirmClear")
        }
        XCTAssertTrue(consent.waitForExistence(timeout: 8))
        XCTAssertEqual(consent.value as? String, "0")
        consent.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(consent.value as? String, "1")
        capture("visual-consent")
        tap("lookup.enable")
        XCTAssertTrue(app.buttons["visual.compare"].waitForExistence(timeout: 60), app.debugDescription)
        capture("visual-topics")
        let field = app.textFields["lookup.field"].firstMatch
        field.tap()
        field.typeText("blue\n")
        let results = app.buttons.matching(identifier: "lookup.result.photo")
        XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.firstMatch.label.contains("蓝色"))
        capture("visual-color")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "\n")
        tap("visual.compare")
        let anchor = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'visual.anchor.' AND label CONTAINS 'East'")).firstMatch
        XCTAssertTrue(anchor.waitForExistence(timeout: 7), app.debugDescription)
        capture("visual-reference")
        anchor.tap()
        XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 45), app.debugDescription)
        XCTAssertTrue(results.firstMatch.label.contains("West"), results.firstMatch.label)
        XCTAssertEqual(results.count, 2)
        capture("visual-similar")
        tap("visual.close")
        tap("lookup.close")
        app.terminate()
        launch(true, vip: true)
        tap("lookup.open")
        XCTAssertTrue(app.buttons["visual.compare"].waitForExistence(timeout: 25))
        tap("lookup.manage")
        tap("visual.manage")
        tap("visual.confirm")
        XCTAssertTrue(field.waitForExistence(timeout: 45))
        XCTAssertFalse(app.buttons["visual.compare"].exists)
        tap("lookup.manage")
        tap("lookup.clear")
        tap("lookup.confirmClear")
        XCTAssertTrue(consent.waitForExistence(timeout: 8))
        XCTAssertEqual(consent.value as? String, "0")
    }

    /// Place PairStill.jpg and PairMotion.mov from GenerateLivePhotoFixture
    /// in On My iPhone. This path never needs Photos library permission.
    func testImportLivePairUsingFilesAndReopenWithoutPhotosAccess() throws {
        try XCTSkipUnless(deviceName == "SealedPocket-Plus-Pair")
        launch(true)
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vault.photo.'"))
        XCTAssertFalse(tiles.firstMatch.exists, "Use a fresh test vault for a new import")
        tap("导入媒体")
        tap("import.liveFiles")
        func resource(_ prefix: String) -> XCUIElement {
            app.cells.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", prefix, prefix)).firstMatch
        }
        let photo = resource("PairStill"), motion = resource("PairMotion")
        if !photo.waitForExistence(timeout: 5) {
            let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览"])).firstMatch
            if browse.waitForExistence(timeout: 5), browse.isHittable { browse.tap() }
            let location = app.descendants(matching: .any).matching(NSPredicate(
                format: "label IN %@", ["On My iPhone", "我的 iPhone", "我的iPhone"]
            )).firstMatch
            if location.waitForExistence(timeout: 5), location.isHittable { location.tap() }
        }
        XCTAssertTrue(photo.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(motion.waitForExistence(timeout: 10), app.debugDescription)
        photo.tap()
        motion.tap()
        capture("pair-files")
        let choose = app.buttons.matching(NSPredicate(
            format: "label IN %@", ["Open", "Done", "打开", "完成", "选择"]
        )).firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 10), app.debugDescription)
        choose.tap()
        XCTAssertTrue(app.staticTexts["import.result"].waitForExistence(timeout: 35), app.debugDescription)
        let receipt = app.descendants(matching: .any)["import.motion"].firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(receipt.value as? String, "1")
        XCTAssertEqual(app.staticTexts["import.inventory"].firstMatch.label, "1 / 75")
        capture("pair-saved")
        tap("import.done")
        app.terminate()
        launch(true)
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(tiles.count, 1)
        XCTAssertEqual(tiles.firstMatch.label, "实况照片")
        tiles.firstMatch.tap()
        let play = app.buttons["live.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 15))
        capture("pair-reopened")
    }

    /// The newest picker asset on this disposable device is a synthetic paired image and movie.
    func testLivePhotoPickerStoresOneItemAndReopensNativePlayback() throws {
        try XCTSkipUnless(deviceName == "SealedPocket-Plus-Live")
        launch(true)
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vault.photo.'"))
        if !tiles.firstMatch.waitForExistence(timeout: 2) {
            tap("library.pickPhotos")
            let photos = app.images.matching(identifier: "PXGGridLayout-Info")
            // A freshly populated simulator can still be creating the Photos
            // library when the system picker first appears.
            XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 60), app.debugDescription)
            capture("live-picker")
            let live = photos.matching(NSPredicate(format: "label CONTAINS[c] 'Live' OR label CONTAINS '实况'"))
            let tile = live.count == 1 ? live.firstMatch : photos.firstMatch
            tile.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
            let add = app.buttons.matching(NSPredicate(format: "label IN %@", ["Add", "Done", "添加", "完成"])).firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            add.tap()
            XCTAssertTrue(app.staticTexts["import.result"].waitForExistence(timeout: 25), app.debugDescription)
            XCTAssertEqual(app.staticTexts["import.inventory"].firstMatch.label, "1 / 75")
            XCTAssertEqual(app.descendants(matching: .any)["import.motion"].firstMatch.value as? String, "1")
            capture("live-receipt")
            tap("import.done")
        }
        for attempt in 0...1 {
            if attempt == 1 { app.terminate(); launch(true) }
            XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(tiles.count, 1)
            XCTAssertEqual(tiles.firstMatch.label, "实况照片")
            tiles.firstMatch.tap()
            XCTAssertTrue(app.buttons["live.play"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            if attempt == 0 { capture("live-preview") }
            tap("live.play")
            XCTAssertTrue(app.buttons["live.replay"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertFalse(app.descendants(matching: .any)["live.movie"].firstMatch.exists)
            tap("live.replay")
            XCTAssertTrue(app.images["live.started"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
            if attempt == 0 { capture("live-playing") }
            if attempt == 1 {
                tap("live.save")
                let alert = app.alerts.firstMatch
                XCTAssertTrue(alert.waitForExistence(timeout: 5))
                XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'iCloud'")).firstMatch.exists)
                capture("live-confirm")
                alert.buttons["取消"].tap()
                tap("live.save")
                XCTAssertTrue(alert.waitForExistence(timeout: 5))
                alert.buttons["存到系统相册"].tap()
                XCTAssertTrue(alert.staticTexts["实况照片已保存到系统相册。"].waitForExistence(timeout: 12),
                              app.debugDescription)
                capture("live-saved")
                alert.buttons["确定"].tap()
            }
            tap("live.close")
            XCTAssertTrue(app.buttons["live.play"].firstMatch.waitForExistence(timeout: 8))
        }
    }

    func testCameraDenialOrUnavailableHardwareLeavesQuotaUntouched() throws {
        try XCTSkipUnless(deviceName == "SealedPocket-Plus-Camera")
        launch(true)
        tap("library.camera")
        let alert = app.alerts.firstMatch
        let offersCapture = app.sheets.buttons["拍照"].firstMatch.waitForExistence(timeout: 3)
        if offersCapture {
            XCTAssertTrue(app.sheets.buttons["录制视频"].firstMatch.exists)
            capture("camera-mode")
            app.sheets.buttons["拍照"].firstMatch.tap()
            let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let deny = system.alerts.buttons.matching(NSPredicate(
                format: "label IN %@", ["Don’t Allow", "Don't Allow", "不允许", "不允許"]
            )).firstMatch
            if deny.waitForExistence(timeout: 5) { deny.tap() }
        }
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        let error = offersCapture ? "请在系统设置中允许访问相机" : "当前设备无法使用相机"
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", error)).firstMatch.exists)
        capture("camera-denied")
        alert.buttons["确定"].firstMatch.tap()
        XCTAssertTrue(app.buttons["camera.open"].firstMatch.waitForExistence(timeout: 8))
        capture("camera-source")
        tap("camera.open")
        if offersCapture {
            XCTAssertTrue(app.sheets.buttons["录制视频"].firstMatch.waitForExistence(timeout: 4))
            app.sheets.buttons["录制视频"].firstMatch.tap()
        }
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        alert.buttons["确定"].firstMatch.tap()
        XCTAssertEqual(app.staticTexts["import.inventory"].firstMatch.label, "0 / 75")
        tap("取消")
        tap("文件")
        tap("library.scan")
        XCTAssertTrue(alert.waitForExistence(timeout: 10), app.debugDescription)
        let scanError = alert.staticTexts.matching(NSPredicate(
            format: "label CONTAINS '当前设备不支持扫描' OR label CONTAINS '请在系统设置中允许访问相机'"
        )).firstMatch
        XCTAssertTrue(scanError.exists)
        XCTAssertFalse(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS '麦克风'")).firstMatch.exists)
        capture("scan-permission")
        alert.buttons["确定"].firstMatch.tap()
        XCTAssertTrue(app.buttons["scan.open"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["import.inventory"].firstMatch.label, "0 / 75")
        capture("scan-source")
        tap("取消")
        tap("设置")
        tap("隐私与数据使用")
        XCTAssertTrue(app.staticTexts["打开系统设置"].exists || app.buttons["打开系统设置"].exists)
        capture("camera-permissions")
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }
}
