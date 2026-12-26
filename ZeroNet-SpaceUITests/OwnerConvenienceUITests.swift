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

    func launch(_ chinese: Bool = false) {
        app.launchArguments = ["-AppleLanguages", chinese ? "(zh-Hans)" : "(en)", "-AppleLocale", chinese ? "zh_CN" : "en_US",
                               "-hasUnlockedUnlimited", "NO", "-DemoModeEnabled", "NO"]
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
}
