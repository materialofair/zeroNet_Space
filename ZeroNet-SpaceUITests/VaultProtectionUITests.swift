import XCTest

/// Run only after VaultProtectionFixtureTests on a new disposable simulator.
@MainActor
final class VaultProtectionUITests: XCTestCase {
    private let app = XCUIApplication()
    private var shortcut: Bool { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-20-Welcome" }
    private var nearlyFull: Bool { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-20-Limit" }
    private var receiver: Bool { shortcut || nearlyFull || ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-20-Receiver" }
    private var owner: String { receiver ? "Sample-Receiver-20" : "Sample-Protection-20" }
    private let backup = "SyntheticTrip2042"
    private var pad: Bool { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Protection20-iPad" }

    override func setUpWithError() throws {
        continueAfterFailure = false
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        if device == "SealedPocket-20-PreFolders" {
            try XCTSkipUnless(name.contains("testRepeatedProtectionNavigationKeepsOwnerGateAndCheckReachable")
                              || name.contains("testGuestCannotAccessProtection"))
            return
        }
        if name.contains("testWriteAfterRestoringAndReopening") || name.contains("testKeepArchivedDiaryVersion") {
            try XCTSkipUnless(shortcut)
        } else if name.contains("testRestoreWithinFreeLimit") || name.contains("testRetrieveWhenFull")
                    || name.contains("testOpenEncryptedSelectionAtLimit") || name.contains("testFreeReadBeyond75")
                    || name.contains("testFullVaultBrowsesTenThousand") {
            try XCTSkipUnless(nearlyFull)
        } else if name.contains("testOpenFromFiles") {
            try XCTSkipUnless(nearlyFull)
        } else if name.contains("testRestoreOnAnotherDevice") {
            try XCTSkipUnless(receiver && !nearlyFull)
        } else if name.contains("testDeleteAndRecoverInEveryLibrary") {
            try XCTSkipUnless(receiver && !shortcut && !nearlyFull)
        } else {
            try XCTSkipUnless(["SealedPocket-20-Protection", "SealedPocket-Protection20-iPad"].contains(device))
        }
    }

    private func launch(chinese: Bool = false, guest: Bool = false, stayInLibrary: Bool = false, large: Bool = false) {
        app.launchArguments = ["-AppleLanguages", chinese ? "(zh-Hans)" : "(en)", "-AppleLocale", chinese ? "zh_CN" : "en_US",
                               "-hasUnlockedUnlimited", "NO", "-DemoModeEnabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
        app.launch()
        let field = app.secureTextFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        XCTAssertEqual(app.secureTextFields.count, 1, "Run the synthetic fixture first")
        field.tap()
        field.typeText((guest ? "47209513" : owner) + (pad ? "" : "\n"))
        if pad { tap(chinese ? "解锁" : "Unlock") }
        let sidebar = app.buttons["vault.category.4"].firstMatch
        let tab = app.buttons[chinese ? "设置" : "Settings"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 12) || sidebar.exists)
        if guest { XCTAssertFalse(app.buttons["library.restore"].exists) }
        if shortcut || stayInLibrary { return }
        (sidebar.exists && sidebar.isHittable ? sidebar : tab).tap()
    }

    private func open(chinese: Bool = false) {
        launch(chinese: chinese)
        authenticateProtection(chinese: chinese)
    }

    private func authenticateProtection(chinese: Bool = false) {
        tap("protection.open")
        let field = app.secureTextFields["spaces.ownerPassword"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["backup.create"].exists)
        capture("owner-check")
        field.tap()
        field.typeText(owner + "\n")
        XCTAssertTrue(element("protection.total").waitForExistence(timeout: 8), app.debugDescription)
        let heading = element("protection.library")
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(heading.frame.width, 40)
        XCTAssertLessThan(heading.frame.height, 90)
        capture(chinese ? "protection-zh" : "protection-en")
    }

    func testDeleteAndRecoverInEveryLibrary() {
        launch(stayInLibrary: true)
        tap("Photos")
        let original = app.buttons.matching(NSPredicate(format: "value BEGINSWITH 'Rail ticket'")).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 10), app.debugDescription)
        original.tap()
        XCTAssertTrue(element("vault.photo.loaded").waitForExistence(timeout: 12))
        tap("trash")
        confirmRemoval(of: original)
        tap("Media")
        let movies = app.segmentedControls.buttons["Videos"]
        XCTAssertTrue(movies.waitForExistence(timeout: 8))
        movies.tap()
        let movie = app.buttons.matching(NSPredicate(format: "value == 'Clip'")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        movie.press(forDuration: 1)
        tap("Delete")
        confirmRemoval(of: movie)
        app.segmentedControls.buttons["Audio"].tap()
        let audio = app.staticTexts["Voice memo"].firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 8), app.debugDescription)
        audio.press(forDuration: 1)
        tap("Delete")
        confirmRemoval(of: audio)
        tap("Files")
        let pdf = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Itinerary'")).firstMatch
        XCTAssertTrue(pdf.waitForExistence(timeout: 8), app.debugDescription)
        pdf.swipeLeft()
        tap("Delete")
        confirmRemoval(of: pdf)
        tap("Notes")
        let note = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Mountain journal'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 8), app.debugDescription)
        note.swipeLeft()
        tap("diary.deleteRequest")
        confirmRemoval(of: note)
        tap("Settings")
        authenticateProtection(chinese: false)
        XCTAssertTrue(element("protection.total").label.contains("1"))
        tap("trash.open")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'trash.row.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(rows.count, 5)
        tap("trash.selectAll")
        capture("all-five-recovery")
        tap("trash.restore")
        XCTAssertTrue(app.staticTexts["No recently deleted items"].waitForExistence(timeout: 15), app.debugDescription)
        goBack()
        // The longer protection menu keeps the position of the trash row.
        let total = element("protection.total")
        for _ in 0..<3 where !total.exists { app.swipeDown() }
        XCTAssertTrue(total.waitForExistence(timeout: 8))
        XCTAssertTrue(total.label.contains("6"))
    }

    private func confirmRemoval(of element: XCUIElement) {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS '30'")).firstMatch.exists)
        tapAlert("Delete")
        XCTAssertTrue(element.waitForNonExistence(timeout: 10), app.debugDescription)
    }

    func testDuplicateReviewRecoveryAndCancelledPurge() {
        open()
        tap("check.open")
        tap("check.run")
        XCTAssertTrue(element("check.result").waitForExistence(timeout: 20))
        XCTAssertTrue(element("check.savings").exists)
        XCTAssertFalse(app.buttons["check.move"].exists)
        tap("check.suggest")
        XCTAssertTrue(app.buttons["check.move"].waitForExistence(timeout: 6))
        let matches = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'check.select.'"))
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches.allElementsBoundByIndex.filter(\.isEnabled).count, 1)
        capture("check-selected")
        tap("check.move")
        tapAlert("Delete")
        XCTAssertTrue(element("check.moved").waitForExistence(timeout: 10), app.debugDescription)
        goBack()
        tap("trash.open")
        tap("trash.selectAll")
        capture("trash-selected")
        tap("trash.purge")
        tapAlert("Cancel")
        XCTAssertTrue(app.buttons["trash.restore"].waitForExistence(timeout: 6))
        tap("trash.restore")
        XCTAssertTrue(app.staticTexts["No recently deleted items"].waitForExistence(timeout: 10), app.debugDescription)
        goBack()
        tap("check.open")
        tap("check.run")
        XCTAssertTrue(element("check.savings").waitForExistence(timeout: 20))
    }

    private func createBackup(chinese: Bool = false) {
        open(chinese: chinese)
        tap("backup.create")
        let secret = app.secureTextFields["backup.password"].firstMatch
        XCTAssertTrue(secret.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["backup.build"].isEnabled)
        capture(chinese ? "backup-create-zh" : "backup-create")
        secret.tap()
        secret.typeText(backup + "\n")
        let confirm = app.secureTextFields["backup.repeat"].firstMatch
        confirm.tap()
        confirm.typeText(backup + "\n")
        tap("backup.build")
        XCTAssertTrue(element("backup.verified").waitForExistence(timeout: 18), app.debugDescription)
        XCTAssertFalse(element("backup.completed").exists)
        capture(chinese ? "backup-verified-zh" : "backup-verified")
    }

    func testTransferRequiresFullLibraryWarningAndCancelLeavesTheSaveActionAvailable() {
        createBackup()
        tap("transfer.send")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'journals'")).firstMatch.exists)
        capture("transfer-scope")
        tapAlert("Cancel")
        XCTAssertFalse(app.otherElements["ActivityListView"].exists)
        tap("transfer.send")
        tapAlert("Choose destination")
        let sheet = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertTrue(sheet.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH 'SealedPocket-2'"
        )).firstMatch.waitForExistence(timeout: 8))
        capture("transfer-send")
        let close = sheet.buttons["header.closeButton"].firstMatch
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 12))
        close.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 25), app.debugDescription)
        XCTAssertTrue(element("backup.verified").exists)
        XCTAssertTrue(app.buttons["backup.save"].isEnabled)
        XCTAssertFalse(element("backup.completed").exists)
        tap("backup.save")
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 12))
        cancel.tap()
        XCTAssertTrue(app.buttons["transfer.send"].waitForExistence(timeout: 8))
        XCTAssertFalse(element("backup.completed").exists)
    }

    func testOpenFromFilesColdStartChecksOwnerThenBackupBeforeShowingEntries() {
        app.terminate()
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launch()
        let file = files.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH 'OverLimit' OR identifier BEGINSWITH 'OverLimit'"
        )).firstMatch
        if !file.waitForExistence(timeout: 5) {
            let browse = files.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览"])).firstMatch
            if browse.waitForExistence(timeout: 5), browse.isHittable { browse.tap() }
            let local = files.cells.matching(NSPredicate(
                format: "identifier BEGINSWITH 'DOC.sidebar.item.' AND label IN %@",
                ["On My iPhone", "我的 iPhone", "我的iPhone"]
            )).firstMatch
            if local.waitForExistence(timeout: 6), local.isHittable { local.tap() }
        }
        XCTAssertTrue(file.waitForExistence(timeout: 12), files.debugDescription)
        file.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 25), files.debugDescription)
        let login = app.secureTextFields.firstMatch
        XCTAssertTrue(login.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.buttons["transfer.review"].exists)
        XCTAssertFalse(app.staticTexts["backup.filename"].exists)
        XCTAssertFalse(app.staticTexts["OverLimit.spbackup"].exists)
        XCTAssertTrue(login.wait(for: \.isHittable, toEqual: true, timeout: 12))
        login.tap()
        // Opening the document can surface the login behind the launch
        // animation before the app has accepted keyboard focus.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 4) { login.tap() }
        login.typeText(owner + "\n")
        XCTAssertTrue(app.buttons["transfer.review"].waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertFalse(element("backup.filename").exists)
        capture("transfer-notice")
        tap("transfer.review")
        let gate = app.secureTextFields["spaces.ownerPassword"].firstMatch
        XCTAssertTrue(gate.waitForExistence(timeout: 10))
        XCTAssertFalse(element("backup.filename").exists)
        XCTAssertFalse(element("backup.password").exists)
        gate.tap()
        gate.typeText(owner + "\n")
        let field = app.secureTextFields["backup.password"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(element("backup.filename").label.contains("OverLimit"))
        XCTAssertFalse(app.buttons["originals.browse"].exists)
        XCTAssertFalse(app.buttons["backup.restore"].exists)
        capture("transfer-ready")
        field.tap()
        field.typeText(backup + "\n")
        tap("backup.verify")
        XCTAssertTrue(element("backup.verified").waitForExistence(timeout: 45), app.debugDescription)
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
        tap("originals.browse")
        let all = app.buttons["originals.selectAll"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 12))
        XCTAssertTrue((all.value as? String ?? "").contains("82"))
        tap("originals.close")
        tap("transfer.close")
        XCTAssertTrue(element("backup.filename").waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.buttons["transfer.review"].exists)
    }

    func testBatchExportEncryptedOptionRequiresOwnerAndCannotExpandSelection() {
        launch(stayInLibrary: true)
        tap("Files")
        tap("files.export")
        XCTAssertTrue(app.buttons["batchExport.item.document"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["batchExport.encrypted"].exists)
        tap("batchExport.item.document")
        XCTAssertTrue(app.buttons["batchExport.confirm"].isEnabled)
        tap("batchExport.encrypted")
        let gate = app.secureTextFields["spaces.ownerPassword"].firstMatch
        XCTAssertTrue(gate.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["packet.review"].exists)
        gate.tap()
        gate.typeText(owner + "\n")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'packet.item.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows.firstMatch.label.contains("Itinerary.pdf"))
        XCTAssertTrue(app.buttons["packet.review"].label.contains("1"))
        tap("packet.all")
        XCTAssertFalse(app.buttons["packet.review"].isEnabled)
        tap("packet.all")
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(app.buttons["packet.review"].isEnabled)
        capture("packet-bounded")
    }

    func testEncryptedSelectionSharesOnlyTwoReviewedItemsAndSurvivesCancel() {
        open(chinese: true)
        tap("packet.open")
        let review = app.buttons["packet.review"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(review.isEnabled)
        let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'packet.item.'"))
        let itinerary = items.matching(NSPredicate(format: "label CONTAINS 'Itinerary'")).firstMatch
        let diary = items.matching(NSPredicate(format: "label CONTAINS 'Mountain journal'")).firstMatch
        XCTAssertTrue(itinerary.waitForExistence(timeout: 5), app.debugDescription)
        if !itinerary.isHittable { app.swipeUp() }
        itinerary.tap()
        XCTAssertTrue(diary.waitForExistence(timeout: 5), app.debugDescription)
        if !diary.isHittable { app.swipeUp() }
        diary.tap()
        XCTAssertTrue(review.label.contains("2"))
        capture("packet-choice")
        review.tap()
        let secret = app.secureTextFields["backup.password"].firstMatch
        XCTAssertTrue(secret.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element("packet.count").label.contains("2"))
        capture("packet-privacy")
        secret.tap()
        secret.typeText(backup)
        let confirmation = app.secureTextFields["backup.repeat"].firstMatch
        confirmation.tap()
        confirmation.typeText(backup + "\n")
        XCTAssertTrue(app.buttons["backup.build"].wait(for: \.isEnabled, toEqual: true, timeout: 6))
        tap("backup.build")
        XCTAssertTrue(element("backup.verified").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(element("backup.completed").exists)
        XCTAssertFalse(app.staticTexts["Rail ticket"].exists)
        capture("packet-verified")
        tap("packet.send")
        let sheet = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 12), app.debugDescription)
        let close = sheet.buttons["header.closeButton"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        let caption = sheet.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH 'SealedPocket-Selection-'"
        )).firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 8))
        capture("packet-system")
        close.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element("backup.verified").exists)
        XCTAssertFalse(element("backup.completed").exists)
        tap("backup.save")
        let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "存储", "保存"])).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15), app.debugDescription)
        save.tap()
        XCTAssertTrue(element("backup.completed").waitForExistence(timeout: 20), app.debugDescription)
        capture("packet-saved")
    }

    func testChineseBackupCancelDoesNotClaimFileWasSaved() {
        createBackup(chinese: true)
        tap("backup.save")
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 12), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(app.buttons["backup.save"].waitForExistence(timeout: 10))
        XCTAssertTrue(element("backup.verified").exists)
        XCTAssertFalse(element("backup.completed").exists)
        goBack()
        tap("backup.create")
        XCTAssertTrue(element("backup.password").waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["backup.build"].isEnabled)
        XCTAssertFalse(element("backup.verified").exists)
    }

    func testBackupCodeNeedsACompleteMatchBeforeCreatingAnArchive() throws {
        open(chinese: true)
        tap("backup.create")
        let build = app.buttons["backup.build"].firstMatch
        tap("code.generate")
        // Synthetic data only. Do not attach the generated code to the report.
        var digits = ""
        for index in 0..<6 {
            let block = app.staticTexts["code.group.\(index)"].firstMatch
            XCTAssertTrue(block.waitForExistence(timeout: 8))
            digits += block.label.filter(\.isNumber)
        }
        XCTAssertEqual(digits.count, 36)
        let next = app.buttons["code.next"].firstMatch
        XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 8))
        next.tap()
        let field = app.secureTextFields["code.input"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let different = String(digits.dropLast()) + (digits.last == "0" ? "1" : "0")
        field.typeText(different)
        let use = app.buttons["code.use"].firstMatch
        XCTAssertTrue(app.staticTexts["code.mismatch"].waitForExistence(timeout: 8))
        XCTAssertFalse(use.isEnabled)
        let review = app.buttons["code.review"].firstMatch
        if !review.isHittable { app.swipeUp() }
        review.tap()
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        next.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(digits)
        digits = ""
        XCTAssertTrue(use.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        if !use.isHittable { app.swipeUp() }
        use.tap()
        XCTAssertTrue(use.waitForNonExistence(timeout: 8))
        XCTAssertTrue(build.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        if !build.isHittable { app.swipeUp() }
        build.tap()
        XCTAssertTrue(element("backup.verified").waitForExistence(timeout: 50))
        XCTAssertFalse(element("backup.completed").exists)
    }

    func testCancelAndBackgroundDiscardTheGeneratedCode() {
        open()
        tap("backup.create")
        tap("code.generate")
        let cancel = app.buttons["code.cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 8))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.buttons["backup.build"].isEnabled)
        tap("code.generate")
        let first = app.staticTexts["code.group.0"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 12) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 14))
        XCTAssertFalse(first.exists)
        XCTAssertFalse(cancel.exists)
        XCTAssertFalse(app.buttons["backup.build"].exists)
    }

    func testLargeTypeAndSeparatePasswordRequired() {
        launch(chinese: true, large: true)
        tap("protection.open")
        let field = app.secureTextFields["spaces.ownerPassword"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Sample-Incorrect-2042\n")
        XCTAssertTrue(app.buttons["spaces.verify"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["spaces.verify"].isEnabled)
        XCTAssertFalse(element("protection.total").exists)
        field.tap()
        field.typeText(owner + "\n")
        let heading = element("protection.library")
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(heading.frame.height, 25)
        capture("protection-large-zh")
        tap("backup.create")
        let password = app.secureTextFields["backup.password"].firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 6))
        if !password.isHittable { app.swipeUp() }
        password.tap()
        password.typeText(owner + "\n")
        let confirmation = app.secureTextFields["backup.repeat"].firstMatch
        confirmation.tap()
        confirmation.typeText(owner + "\n")
        let action = app.buttons["backup.build"].firstMatch
        if !action.isHittable { app.swipeUp() }
        XCTAssertTrue(action.waitForExistence(timeout: 6))
        XCTAssertFalse(action.isEnabled)
        XCTAssertFalse(element("backup.verified").exists)
    }

    // The warning symbol and text can share the same SwiftUI accessibility
    // identifier. Read the number from the label, never from the symbol.
    func testRestoreWithinFreeLimit() {
        open()
        tap("backup.open")
        chooseAndVerify()
        let quota = app.staticTexts["backup.quota"].firstMatch
        XCTAssertTrue(quota.waitForExistence(timeout: 15))
        XCTAssertTrue(quota.label.contains("2"))
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
        capture("backup-quota")
        tap("backup.fit")
        XCTAssertTrue(element("backup.selected").waitForExistence(timeout: 5))
        XCTAssertTrue(element("backup.selected").label.contains("3"))
        XCTAssertTrue(app.buttons["backup.restore"].isEnabled)
        tap("backup.restore")
        tapAlert("Restore Selection")
        XCTAssertTrue(element("backup.completed").waitForExistence(timeout: 20))
        XCTAssertTrue(element("backup.completed").label.contains("3"))
    }

    /// Run after testRestoreWithinFreeLimit. All 75 slots are in use, and
    /// the document we export has deliberately not been restored.
    func testRetrieveWhenFull() {
        open()
        tap("backup.open")
        chooseAndVerify()
        let quota = app.staticTexts["backup.quota"].firstMatch
        XCTAssertTrue(quota.waitForExistence(timeout: 15))
        XCTAssertTrue(quota.label.contains("0"))
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
        tap("originals.browse")
        let previews = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'originals.preview.'"))
        XCTAssertTrue(previews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(previews.count, 6)
        capture("originals-full")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Itinerary\n")
        XCTAssertEqual(previews.count, 1)
        previews.firstMatch.tap()
        XCTAssertTrue(app.buttons["originals.done"].waitForExistence(timeout: 18), app.debugDescription)
        XCTAssertTrue(app.buttons["pdf.pageIndicator"].waitForExistence(timeout: 10))
        capture("originals-pdf")
        tap("originals.done")
        tap("originals.selectAll")
        tap("originals.save")
        tapAlert("Cancel")
        XCTAssertFalse(element("originals.saved").exists)
        tap("originals.save")
        tapAlert("Save")
        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 14), app.debugDescription)
        save.tap()
        XCTAssertTrue(element("originals.saved").waitForExistence(timeout: 18), app.debugDescription)
        capture("originals-saved")
        tap("originals.close")
        XCTAssertTrue(quota.waitForExistence(timeout: 6))
        XCTAssertTrue(quota.label.contains("0"))
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
    }

    // Put the synthetic SealedPocket-Selection file in Files on the full device.
    // Use a fresh destination. The full-backup test also exports Itinerary.pdf,
    // and Files can reject a batch that collides with a previously saved file.
    func testOpenEncryptedSelectionAtLimit() {
        open()
        tap("backup.open")
        chooseAndVerify(prefix: "SealedPocket-Selection-")
        let quota = app.staticTexts["backup.quota"].firstMatch
        XCTAssertTrue(quota.waitForExistence(timeout: 15))
        XCTAssertTrue(quota.label.contains("0"))
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
        tap("originals.browse")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'originals.preview.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.matching(NSPredicate(format: "label CONTAINS 'Itinerary.pdf'")).count, 1)
        XCTAssertEqual(rows.matching(NSPredicate(format: "label CONTAINS 'Mountain journal'")).count, 1)
        tap("originals.selectAll")
        capture("packet-full")
        tap("originals.save")
        tapAlert("Save")
        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15), app.debugDescription)
        capture("packet-files")
        save.tap()
        XCTAssertTrue(element("originals.saved").waitForExistence(timeout: 20), app.debugDescription)
        tap("originals.close")
        XCTAssertTrue(quota.waitForExistence(timeout: 6))
        XCTAssertTrue(quota.label.contains("0"))
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
    }

    /// Add the OverLimitFixture attachment to Files as OverLimit.spbackup on
    /// the full simulator. The last item is outside the free import allowance.
    func testFreeReadBeyond75() {
        open()
        tap("backup.open")
        chooseAndVerify(prefix: "OverLimit")
        let quota = app.staticTexts["backup.quota"].firstMatch
        XCTAssertTrue(quota.waitForExistence(timeout: 40))
        XCTAssertTrue(quota.label.contains("0"))
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
        tap("originals.browse")
        let all = app.buttons["originals.selectAll"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 12))
        XCTAssertTrue((all.value as? String ?? "").contains("82"), app.debugDescription)
        capture("free-all82")
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("Coast-082\n")
        let last = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'originals.preview.' AND label CONTAINS 'Coast-082.txt'")).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 10), app.debugDescription)
        tap("originals.selectAll")
        XCTAssertFalse(app.buttons["vip.purchase"].exists)
        capture("free-beyond75")
        tap("originals.save")
        tapAlert("Save")
        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 30), app.debugDescription)
        save.tap()
        XCTAssertTrue(element("originals.saved").waitForExistence(timeout: 35), app.debugDescription)
        tap("originals.close")
        XCTAssertTrue(quota.waitForExistence(timeout: 8))
        XCTAssertTrue(quota.label.contains("0"))
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
    }

    /// Place the ScaleFixture attachment from BackupScaleTests in local Files
    /// after filling the Limit simulator. The source contains 9,999 namesakes.
    func testFullVaultBrowsesTenThousandAndSavesOnlyTheLastOriginal() {
        open(chinese: true)
        tap("backup.open")
        chooseAndVerify(prefix: "ScaleFixture")
        // Match the spoken text, not the decorative icon inside the label.
        let quota = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "媒体和文件剩余名额为 0")).firstMatch
        XCTAssertTrue(quota.waitForExistence(timeout: 90))
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
        capture("scale-quota")
        tap("originals.browse")
        let all = app.buttons["originals.selectAll"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 30))
        XCTAssertEqual((all.value as? String ?? "").filter(\.isNumber), "10000")
        capture("scale-all")
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("Coast-10000\n")
        let result = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'originals.preview.' AND label CONTAINS 'Coast-10000.txt'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20))
        XCTAssertEqual((all.value as? String ?? "").filter(\.isNumber), "1")
        all.tap()
        capture("scale-last")
        tap("originals.save")
        let save = NSPredicate(format: "label IN %@", ["保存", "存储", "Save"])
        let confirm = app.alerts.buttons.matching(save).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        let finish = app.buttons.matching(save).firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 90))
        finish.tap()
        XCTAssertTrue(element("originals.saved").waitForExistence(timeout: 30))
        capture("scale-saved")
        tap("originals.close")
        XCTAssertTrue(quota.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
    }

    func testSaveOfflineReader() {
        open()
        tap("reader.save")
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 12))
        XCTAssertFalse(element("reader.saved").exists)
        tap("reader.save")
        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15), app.debugDescription)
        capture("reader-destination")
        save.tap()
        // The provider can finish writing before its modal is dismissed.
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 60), app.debugDescription)
        let receipt = app.staticTexts["reader.saved"]
        XCTAssertTrue(receipt.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(receipt.label.isEmpty)
        capture("reader-saved")
    }

    func testCreateSaveAndReadBackUsingFiles() {
        createBackup()
        tap("backup.save")
        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 15), app.debugDescription)
        capture("files-destination")
        save.tap()
        XCTAssertTrue(element("backup.completed").waitForExistence(timeout: 20), app.debugDescription)
        capture("backup-saved")
        XCTAssertTrue(app.buttons["reader.save"].firstMatch.waitForExistence(timeout: 6))
        tap("backup.verifyCopy")
        chooseAndVerify()
        XCTAssertTrue(element("backup.upToDate").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(element("backup.skipped").exists)
        XCTAssertFalse(app.buttons["backup.restore"].exists)
        capture("backup-no-overwrite")
    }

    func testRestoreOnAnotherDevice() {
        if shortcut {
            launch()
            capture("empty-restore")
            tap("library.restore")
            let field = app.secureTextFields["spaces.ownerPassword"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["backup.choose"].exists)
            field.tap()
            field.typeText(owner + "\n")
        } else {
            open()
            XCTAssertFalse(app.buttons["backup.create"].isEnabled)
            tap("backup.open")
        }
        chooseAndVerify()
        XCTAssertTrue(element("backup.verified").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(element("backup.skipped").exists)
        capture("backup-available")
        // The sticky Restore bar can partially cover a row that XCTest
        // still marks as hittable. Expose the controls before tapping.
        let searchField = app.textFields["backup.search"].firstMatch
        let toggle = app.buttons["backup.selectAll"].firstMatch
        let restore = app.buttons["backup.restore"].firstMatch
        if !toggle.exists || toggle.frame.maxY >= restore.frame.minY - 44 {
            app.swipeUp()
        }
        tap("backup.selectAll")
        XCTAssertTrue(restore.wait(for: \.isEnabled, toEqual: false, timeout: 8), app.debugDescription)
        if shortcut {
            XCTAssertTrue(searchField.waitForExistence(timeout: 6))
            searchField.tap()
            searchField.typeText("winter\n")
            let only = app.buttons["backup.onlyMatches"].firstMatch
            XCTAssertTrue(only.waitForExistence(timeout: 5))
            XCTAssertTrue(only.label.contains("1"))
            XCTAssertFalse(app.buttons["backup.restore"].exists)
            capture("backup-filter")
            only.tap()
            XCTAssertTrue(element("backup.selected").waitForExistence(timeout: 6))
            XCTAssertTrue(element("backup.selected").label.contains("1"))
            XCTAssertTrue(app.buttons["backup.restore"].isEnabled)
        }
        tap("backup.selectAll")
        tap("backup.restore")
        tapAlert("Cancel")
        XCTAssertTrue(app.buttons["backup.restore"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["backup.restore"].isEnabled)
        XCTAssertFalse(element("backup.completed").exists)
        tap("backup.restore")
        tapAlert("Restore Selection")
        XCTAssertTrue(element("backup.completed").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(element("backup.completed").label.contains("6"))
        capture("backup-received")
        goBack()
        if shortcut {
            XCTAssertTrue(app.buttons["Photos"].firstMatch.waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["library.restore"].exists)
            capture("restored-grid")
            return
        }
        XCTAssertTrue(element("protection.total").waitForExistence(timeout: 10))
        XCTAssertTrue(element("protection.total").label.contains("6"))
        tap("check.open")
        tap("check.run")
        XCTAssertTrue(element("check.savings").waitForExistence(timeout: 20))
    }

    private func chooseAndVerify(prefix: String = "SealedPocket-2", checkFailure: Bool = true) {
        tap("backup.choose")
        let file = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        if !file.waitForExistence(timeout: 8) && receiver {
            let browse = app.buttons["Browse"].firstMatch
            // Recents can finish loading while Files animates to Browse.
            // Wait for the actual location cell before testing the file again.
            if browse.waitForExistence(timeout: 8), browse.isHittable, !file.exists {
                browse.tap()
                let local = app.cells["DOC.sidebar.item.On My iPhone"].firstMatch
                if local.waitForExistence(timeout: 8), local.wait(for: \.isHittable, toEqual: true, timeout: 5) {
                    local.tap()
                }
            }
        } else if !file.exists {
            let recents = app.buttons["Recents"].firstMatch
            if recents.exists { recents.tap() }
        }
        XCTAssertTrue(file.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(file.wait(for: \.isHittable, toEqual: true, timeout: 8))
        file.tap()
        let openButton = app.buttons["Open"].firstMatch
        if openButton.exists && openButton.isHittable { openButton.tap() }
        let field = app.secureTextFields["backup.password"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        if shortcut && checkFailure {
            field.tap()
            field.typeText("Sample-Incorrect-2042\n")
            tap("backup.verify")
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 15))
            alert.buttons.firstMatch.tap()
            XCTAssertFalse(element("backup.verified").exists)
            XCTAssertFalse(app.buttons["backup.restore"].exists)
            XCTAssertFalse(app.buttons["backup.verify"].isEnabled)
        }
        field.tap()
        field.typeText(backup + "\n")
        tap("backup.verify")
    }

    func testRepeatedProtectionNavigationKeepsOwnerGateAndCheckReachable() {
        open(chinese: true)
        for _ in 0..<3 {
            tap("check.open")
            let run = app.buttons["check.run"]
            XCTAssertTrue(run.waitForExistence(timeout: 8))
            XCTAssertTrue(run.isHittable)
            goBack()
            XCTAssertTrue(element("protection.total").waitForExistence(timeout: 8))
        }
        goBack()
        tap("protection.open")
        XCTAssertTrue(element("spaces.ownerPassword").waitForExistence(timeout: 8))
        XCTAssertFalse(element("check.open").exists)
    }

    func testChineseProtectionAndLockClearsSelection() {
        open(chinese: true)
        tap("check.open")
        tap("check.run")
        XCTAssertTrue(element("check.savings").waitForExistence(timeout: 20))
        tap("check.suggest")
        capture("check-zh")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.secureTextFields["请输入密码"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(element("check.result").exists)
        XCTAssertFalse(element("check.move").exists)
    }

    func testGuestCannotAccessProtection() {
        launch(guest: true)
        XCTAssertFalse(element("protection.open").exists)
        XCTAssertFalse(element("backup.open").exists)
        XCTAssertFalse(element("trash.open").exists)
        XCTAssertFalse(element("check.open").exists)
        XCTAssertFalse(element("shield.capture").exists)
        XCTAssertFalse(element("shield.flip").exists)
    }

    func testScreenPrivacyIsOptionalPersistsAndIsOnlyManagedByOwner() {
        func settings() -> [XCUIElement] {
            let toggles = ["shield.capture", "shield.flip"].map { app.switches[$0].firstMatch }
            for _ in 0..<5 {
                if toggles.allSatisfy({ $0.exists && $0.isHittable }) { break }
                app.swipeUp()
            }
            return toggles
        }
        func change(_ toggle: XCUIElement, from before: String, to after: String) {
            XCTAssertTrue(toggle.isHittable, app.debugDescription)
            XCTAssertEqual(toggle.value as? String, before)
            toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap()
            XCTAssertEqual(toggle.value as? String, after)
        }

        launch(chinese: true)
        for toggle in settings() { change(toggle, from: "0", to: "1") }
        capture("screen-privacy")
        app.terminate()
        launch(guest: true)
        app.swipeUp()
        XCTAssertFalse(element("shield.capture").exists)
        XCTAssertFalse(element("shield.flip").exists)
        app.terminate()
        launch()
        for toggle in settings() { change(toggle, from: "1", to: "0") }
    }

    /// Run after verification on the synthetic Welcome device. This edits the
    /// receiving copy after the byte-for-byte and rich-text comparisons.
    func testWriteAfterRestoringAndReopening() {
        let continuation = "The evening train arrived."
        func openRestoredDiary() -> XCUIElement {
            launch(stayInLibrary: true)
            tap("Notes")
            let note = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Mountain journal'")).firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 10))
            note.tap()
            let body = app.textViews["diary.body"].firstMatch
            XCTAssertTrue(body.waitForExistence(timeout: 10))
            XCTAssertTrue((body.value as? String ?? "").contains("The early train"))
            return body
        }

        let body = openRestoredDiary()
        tap("diary.editDone")
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.65)).tap()
        body.typeText("\n" + continuation)
        XCTAssertTrue(app.staticTexts["Saved on this device"].waitForExistence(timeout: 12))
        tap("diary.editDone")
        goBack()
        XCTAssertTrue(app.buttons["diary.new"].waitForExistence(timeout: 8))
        app.terminate()
        let reopened = openRestoredDiary()
        XCTAssertTrue((reopened.value as? String ?? "").contains(continuation))
        capture("restored-diary-edited")
    }

    /// Only after testWriteAfterRestoringAndReopening. Both records must stay
    /// independently editable, including the photo in the original diary.
    func testKeepArchivedDiaryVersion() {
        launch(stayInLibrary: true)
        tap("Settings")
        authenticateProtection(chinese: false)
        tap("backup.open")
        chooseAndVerify(checkFailure: false)
        XCTAssertTrue(element("backup.verified").waitForExistence(timeout: 30))
        tap("originals.browse")
        let compare = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'versions.compare.'")).firstMatch
        XCTAssertTrue(compare.waitForExistence(timeout: 12), app.debugDescription)
        if !compare.isHittable { app.swipeUp() }
        compare.tap()
        let current = element("versions.local"), previous = element("versions.archive")
        XCTAssertTrue(current.waitForExistence(timeout: 25), app.debugDescription)
        XCTAssertTrue(current.label.contains("evening train"), current.label)
        XCTAssertTrue(previous.label.contains("The early train"), previous.label)
        XCTAssertFalse(previous.label.contains("evening train"))
        capture("versions-compare")
        tap("versions.keep")
        tapAlert("Cancel")
        XCTAssertFalse(element("versions.saved").exists)
        tap("versions.keep")
        tapAlert("Save")
        XCTAssertTrue(element("versions.saved").waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(app.buttons["versions.keep"].exists)
        capture("versions-saved")
        app.terminate()
        launch(stayInLibrary: true)
        tap("Notes")
        let diaries = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Mountain journal'"))
        XCTAssertTrue(diaries.element(boundBy: 1).waitForExistence(timeout: 12))
        XCTAssertEqual(diaries.count, 2)
        let copy = diaries.matching(NSPredicate(format: "label CONTAINS 'Backup copy'")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 6))
        capture("versions-reopened")
        copy.tap()
        let body = app.textViews["diary.body"].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 12))
        XCTAssertTrue((body.value as? String ?? "").contains("The early train"))
        XCTAssertFalse((body.value as? String ?? "").contains("evening train"))
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func goBack() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
    }

    private func tap(_ id: String) {
        let button = app.buttons[id].firstMatch
        if !button.waitForExistence(timeout: 4) || !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.waitForExistence(timeout: 6) && button.isHittable, "Missing \(id)\n" + app.debugDescription)
        button.tap()
    }

    private func tapAlert(_ title: String) {
        let button = app.alerts.buttons[title].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8), app.debugDescription)
        button.tap()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = (pad ? "iPad-" : "iPhone-") + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
