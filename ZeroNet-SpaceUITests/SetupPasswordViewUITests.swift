import XCTest

/// Exercises the real setup or unlock screen without saving a password or requesting a login.
final class SetupPasswordViewUITests: XCTestCase {
    @MainActor
    func testPasswordAdviceAndSafeVisibilityToggle() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let password = app.secureTextFields["Enter password"]
        XCTAssertTrue(password.waitForExistence(timeout: 10))
        let setup = app.secureTextFields["Re-enter password"].exists
        let submit = app.buttons[setup ? "Finish Setup" : "Unlock"]
        XCTAssertFalse(submit.isEnabled)
        XCTAssertTrue(app.staticTexts["You can’t reset your password. Deleting the app erases the vault on this device."].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "uninstall and reinstall")).firstMatch.exists)
        let reveal = app.buttons["Show Password"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 3))
        reveal.tap()
        XCTAssertTrue(app.textFields["Enter password"].waitForExistence(timeout: 3))
        app.buttons["Hide Password"].tap()
        XCTAssertTrue(password.waitForExistence(timeout: 3))

        if setup {
            XCTAssertTrue(app.staticTexts["Use 6–128 characters. A phrase is easier to remember."].exists)
            XCTAssertFalse(app.staticTexts["Must contain letters and numbers"].exists)
            password.tap()
            password.typeText("a")
            let confirm = app.secureTextFields["Re-enter password"]
            confirm.tap()
            confirm.typeText("a")
            XCTAssertTrue(submit.isEnabled)
            submit.tap()
            XCTAssertTrue(app.staticTexts["Password must be at least 6 characters."].waitForExistence(timeout: 3))
        }
    }
}
