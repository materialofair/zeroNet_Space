import XCTest

/// Run together with PDFReaderTests/testPrepareReaderUIVault on one of the dedicated reader simulators.
@MainActor
final class PDFReaderUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(["SealedPocket-PDF14", "SealedPocket-PDF14-iPad"].contains(
            ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        ))
    }

    func testRapidNextTapsAdvanceTwoPages() {
        let app = launchFiles()
        openFile("Reader test chapters", in: app)
        assertPage(1, of: 6, in: app)
        app.buttons["pdf.next"].tap(withNumberOfTaps: 2, numberOfTouches: 1)
        assertPage(3, of: 6, in: app)
        closeReader(in: app)
    }

    func testFilesReaderScrollZoomJumpAndBoundaries() {
        let app = launchFiles()
        openFile("Reader test chapters", in: app)
        assertPage(1, of: 6, in: app)
        assertReaderUsesAvailableWidth(on: app)
        XCTAssertFalse(app.buttons["pdf.previous"].isEnabled)
        XCTAssertTrue(app.buttons["pdf.next"].isEnabled)

        let next = app.buttons["pdf.next"]
        next.tap()
        next.tap()
        assertPage(3, of: 6, in: app)
        app.buttons["pdf.previous"].tap()
        assertPage(2, of: 6, in: app)
        app.buttons["pdf.pageIndicator"].tap()
        let field = app.textFields["pdf.jumpField"], confirm = app.buttons["pdf.jumpConfirm"]
        func focusPageField() {
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            // The sheet focuses its field automatically. A second tap on iPad
            // can present a floating number pad above the existing keyboard.
            if UIDevice.current.userInterfaceIdiom == .pad {
                XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
            } else {
                field.tap()
            }
        }
        focusPageField()
        XCTAssertFalse(confirm.isEnabled)
        field.typeText("9")
        XCTAssertFalse(confirm.isEnabled)
        field.typeText(XCUIKeyboardKey.delete.rawValue + "6")
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        confirm.tapWhenStable()
        XCTAssertTrue(field.waitForNonExistence(timeout: 6))
        assertPage(6, of: 6, in: app)
        XCTAssertFalse(next.isEnabled)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        assertPage(6, of: 6, in: app)
        let fit = app.buttons["pdf.fitWidth"]
        XCTAssertTrue(fit.isHittable)
        app.pinch(withScale: 1.8, velocity: 1)
        fit.tap()
        assertPage(6, of: 6, in: app)

        XCUIDevice.shared.orientation = .portrait
        app.buttons["pdf.pageIndicator"].tap()
        focusPageField()
        field.typeText("3")
        app.buttons["pdf.jumpCancel"].tapWhenStable()
        XCTAssertTrue(field.waitForNonExistence(timeout: 6))
        assertPage(6, of: 6, in: app)
        app.buttons["pdf.pageIndicator"].tap()
        focusPageField()
        field.typeText("1")
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        confirm.tapWhenStable()
        XCTAssertTrue(field.waitForNonExistence(timeout: 6))
        assertPage(1, of: 6, in: app)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let contentTop = app.buttons["vault.preview.close"].frame.maxY
        let contentHeight = app.buttons["pdf.pageIndicator"].frame.minY - contentTop
        let middleX = (app.buttons["pdf.previous"].frame.midX + fit.frame.midX) / 2
        let top = origin.withOffset(CGVector(dx: middleX, dy: contentTop + contentHeight * 0.15))
        let bottom = origin.withOffset(CGVector(dx: middleX, dy: contentTop + contentHeight * 0.85))
        bottom.press(forDuration: 0.08, thenDragTo: top, withVelocity: .fast, thenHoldForDuration: 0)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", "1 / 6"),
                                                 object: app.buttons["pdf.pageIndicator"])
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
        attachScreenshot("PDF reading controls after scrolling", in: app)
        closeReader(in: app)
    }

    func testFolderPreviewReadsSamePDFWithoutMovingOnClose() {
        let app = launchFiles()
        app.buttons["folders.open.document"].tap()
        app.buttons["folders.row.Reader test inbox"].tap()
        app.buttons["folders.addExisting"].tap()
        let preview = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'folders.preview.' AND label CONTAINS %@", "Reader test chapters"
        )).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        let selection = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'folders.choice.' AND label CONTAINS %@", "Reader test chapters"
        )).firstMatch
        selection.tap()
        preview.tap()
        assertPage(1, of: 6, in: app)
        assertReaderUsesAvailableWidth(on: app)
        app.buttons["pdf.next"].tap()
        assertPage(2, of: 6, in: app)
        attachScreenshot("PDF while choosing files to move", in: app)
        app.buttons["folders.preview.close"].tap()
        XCTAssertTrue(selection.waitForExistence(timeout: 6))
        XCTAssertTrue(selection.isSelected)
        app.buttons["folders.cancelItems"].tap()
        app.buttons["folders.back"].tap()
        openFile("Reader test chapters", in: app)
        assertPage(1, of: 6, in: app)
        closeReader(in: app)
    }

    func testLockAndForceRelaunchCloseReader() {
        let app = launchFiles()
        openFile("Reader test chapters", in: app)
        assertPage(1, of: 6, in: app)
        if ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-PDF14-iPad" {
            // A bottom swipe may only reveal the iPad dock.
            XCUIDevice.shared.press(.home)
        } else {
            // Home may target the other display on a dual-screen simulator.
            let window = app.windows.firstMatch
            let bottom = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
                .withOffset(CGVector(dx: 0, dy: -3))
            let top = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            bottom.press(forDuration: 0.05, thenDragTo: top, withVelocity: .fast, thenHoldForDuration: 0)
        }
        let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 8), .completed)
        app.activate()
        XCTAssertTrue(app.secureTextFields["Enter password"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["pdf.pageIndicator"].exists)
        unlockFiles(in: app)
        openFile("Reader test chapters", in: app)
        assertPage(1, of: 6, in: app)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.secureTextFields["Enter password"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["pdf.pageIndicator"].exists)
    }

    func testSinglePageHasNoAdjacentPages() {
        let app = launchFiles()
        openFile("Reader test single", in: app)
        assertPage(1, of: 1, in: app)
        XCTAssertFalse(app.buttons["pdf.previous"].isEnabled)
        XCTAssertFalse(app.buttons["pdf.next"].isEnabled)
        closeReader(in: app)
    }

    func testDamagedPDFShowsErrorInsteadOfAnEmptyReader() {
        assertUnavailable("Reader test damaged", id: "pdf.invalid")
    }

    func testLockedPDFShowsItsOwnState() {
        assertUnavailable("Reader test locked", id: "pdf.locked")
    }

    private func assertUnavailable(_ name: String, id: String) {
        let app = launchFiles()
        openFile(name, in: app)
        XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["pdf.pageIndicator"].isHittable)
        closeReader(in: app)
    }

    private func assertReaderUsesAvailableWidth(on app: XCUIApplication) {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        let previous = app.buttons["pdf.previous"], fit = app.buttons["pdf.fitWidth"]
        XCTAssertGreaterThan(fit.frame.maxX - previous.frame.minX, app.frame.width * 0.85)
        XCTAssertGreaterThan(previous.frame.midY - app.frame.minY, app.frame.height * 0.8)
    }

    private func attachScreenshot(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func closeReader(in app: XCUIApplication) {
        app.buttons["vault.preview.close"].tap()
        XCTAssertTrue(app.buttons["folders.open.document"].waitForExistence(timeout: 5))
    }

    private func launchFiles() -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-hasUnlockedUnlimited", "YES"]
        app.launch()
        unlockFiles(in: app)
        return app
    }

    private func unlockFiles(in app: XCUIApplication) {
        let password = app.secureTextFields["Enter password"]
        XCTAssertTrue(password.waitForExistence(timeout: 10), app.debugDescription)
        password.tap()
        // On compact screens the keyboard can cover Unlock. Also exercise
        // the visible iPad control without racing the keyboard return event.
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        password.typeText("AudioUITest-7391" + (pad ? "" : "\n"))
        if pad { app.buttons["Unlock"].tapWhenStable() }
        let sidebarFiles = app.buttons["vault.category.2"]
        let tabFiles = app.buttons["Files"].firstMatch
        if sidebarFiles.waitForExistence(timeout: 2), sidebarFiles.isHittable {
            sidebarFiles.tap()
        } else {
            XCTAssertTrue(tabFiles.waitForExistence(timeout: 10), app.debugDescription)
            tabFiles.tap()
        }
    }

    private func openFile(_ name: String, in app: XCUIApplication) {
        let file = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 6), "Missing seeded file \(name)\n\(app.debugDescription)")
        file.tap()
    }

    private func assertPage(_ page: Int, of count: Int, in app: XCUIApplication,
                            file: StaticString = #filePath, line: UInt = #line) {
        let indicator = app.buttons["pdf.pageIndicator"].firstMatch
        XCTAssertTrue(indicator.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        let expected = "\(page) / \(count)"
        XCTAssertTrue(indicator.wait(for: \.label, toEqual: expected, timeout: 5),
                      "Expected \(expected), found \(indicator.label)", file: file, line: line)
    }
}
