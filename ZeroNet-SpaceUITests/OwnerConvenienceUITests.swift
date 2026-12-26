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
        field.tap()
        field.typeText(example)
        if fresh {
            let confirm = app.secureTextFields.element(boundBy: 1)
            confirm.tap()
            confirm.typeText(example)
        }
        let button = fresh ? (chinese ? "完成设置" : "Finish Setup") : (chinese ? "解锁" : "Unlock")
        app.buttons[button].firstMatch.tap()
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
}
