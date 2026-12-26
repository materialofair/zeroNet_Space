import XCTest

/// Uses the two fictional TRAIN 2042 cards created by VaultProtectionFixtureTests.
@MainActor
final class PhotoPrivacyUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-20-Protection")
    }

    private func open() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-hasUnlockedUnlimited", "NO"]
        app.launch()
        let password = app.secureTextFields.firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 18))
        password.tap()
        password.typeText("Sample-Protection-20\n")
        let tile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vault.photo.'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20), app.debugDescription)
        tile.tap()
        XCTAssertTrue(app.images["vault.photo.loaded"].firstMatch.waitForExistence(timeout: 18), app.debugDescription)
        XCTAssertTrue(app.buttons["mask.open"].waitForExistence(timeout: 12), app.debugDescription)
        capture("entry")
        app.buttons["mask.open"].tap()
    }

    private func capture(_ name: String) {
        let item = XCTAttachment(screenshot: app.screenshot())
        item.name = "iPhone-privacy-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    func testCoverTextAddAndUndoByHandThenShareOnlyTheFinalCopy() {
        open()
        let review = app.buttons["mask.review"].firstMatch
        let canvas = app.descendants(matching: .any)["mask.canvas"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 45), app.debugDescription)
        XCTAssertTrue(canvas.waitForExistence(timeout: 6), app.debugDescription)
        let initial = Int(review.value as? String ?? "") ?? 0
        XCTAssertGreaterThan(initial, 0, app.debugDescription)
        capture("suggestions")
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.94))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.70))
        start.press(forDuration: 0.35, thenDragTo: end)
        let undo = app.buttons["mask.undo"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(review.value as? String, String(initial + 1))
        capture("drag")
        undo.tap()
        XCTAssertEqual(review.value as? String, String(initial))
        let toggle = app.switches["mask.textformat"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        let switchEnd = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5))
        switchEnd.tap()
        XCTAssertEqual(review.value as? String, "0")
        switchEnd.tap()
        XCTAssertEqual(review.value as? String, String(initial))
        review.tap()
        XCTAssertTrue(app.buttons["mask.edit"].waitForExistence(timeout: 16))
        app.buttons["mask.edit"].tap()
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        XCTAssertEqual(review.value as? String, String(initial))
        review.tap()
        let send = app.buttons["mask.share"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 15))
        let sizes = app.staticTexts["mask.size"].firstMatch
        XCTAssertTrue(sizes.waitForExistence(timeout: 8))
        XCTAssertEqual(sizes.value as? String, "PNG")
        let compact = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'JPEG'")).firstMatch
        XCTAssertTrue(compact.waitForExistence(timeout: 8), app.debugDescription)
        compact.tap()
        XCTAssertEqual(sizes.value as? String, "JPEG")
        capture("result")
        send.tap()
        let sheet = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 18), app.debugDescription)
        let title = sheet.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Photo'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(sheet.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS 'Rail ticket' OR label CONTAINS 'Ticket copy'")).firstMatch.exists)
        capture("system")
        let close = sheet.buttons["header.closeButton"].firstMatch
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 12))
        close.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 25))
        app.buttons["mask.close"].tap()
        XCTAssertTrue(app.buttons["mask.open"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.images["vault.photo.loaded"].firstMatch.exists)
        capture("original")
    }

    func testLockRemovesThePrivacyEditor() {
        open()
        XCTAssertTrue(app.buttons["mask.review"].waitForExistence(timeout: 45))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 16), app.debugDescription)
        XCTAssertFalse(app.buttons["mask.open"].exists)
        XCTAssertFalse(app.buttons["mask.review"].exists)
        XCTAssertFalse(app.buttons["mask.share"].exists)
    }
}
