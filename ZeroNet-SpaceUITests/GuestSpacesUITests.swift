import XCTest

/// Only the disposable fixture created for Guest Spaces contains these synthetic identities.
@MainActor
final class GuestSpacesUITests: XCTestCase {
    private let app = XCUIApplication()
    private let owner = "Pocket7391"
    private let restricted = "82619573"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Pro-Sandbox-Duo")
    }

    func testOwnerAssignsCopyAndGuestIsolation() {
        let suffix = String(UUID().uuidString.prefix(5))
        let name = "Family " + suffix
        let title = "Family journal " + suffix
        let pin = String(Int.random(in: 30_000_000...39_999_999))

        login(owner)
        tab("Settings", 4)
        tap("spaces.open")
        let check = app.secureTextFields["spaces.ownerPassword"].firstMatch
        enter(owner + "\n", in: check)
        XCTAssertTrue(button("spaces.new").waitForExistence(timeout: 10))
        capture("01-owner-managed-spaces")
        tap("spaces.new")
        enter(name, in: app.textFields["spaces.name"].firstMatch)
        enter(pin, in: app.secureTextFields["spaces.pin"].firstMatch)
        enter(pin, in: app.secureTextFields["spaces.confirmPin"].firstMatch)
        tap("spaces.next")

        let choice = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@", "spaces.row.", "Travel policy")).firstMatch
        XCTAssertTrue(app.textFields["spaces.search"].firstMatch.waitForExistence(timeout: 10))
        reveal(choice)
        choice.tap()
        XCTAssertTrue(choice.wait(for: \.isSelected, toEqual: true, timeout: 5))
        capture("02-owner-selected-policy")
        tap("spaces.review")
        XCTAssertTrue(button("spaces.commit").waitForExistence(timeout: 6))
        XCTAssertFalse(item("Hidden policy").exists)
        capture("03-owner-review-copy")
        tap("spaces.commit")
        XCTAssertTrue(button("spaces.commit").waitForNonExistence(timeout: 20))
        XCTAssertTrue(button("spaces.new").waitForExistence(timeout: 10))

        login(pin)
        checkFiles(restricted: false)
        capture("04-family-files")
        tab("Settings", 4)
        XCTAssertTrue(button("Log Out").waitForExistence(timeout: 8))
        for action in ["spaces.open", "settings.vip", "settings.appIcon", "settings.exportAll", "Change Password"] {
            XCTAssertFalse(button(action).exists, action)
        }
        capture("05-family-settings")
        tab("Notes", 3)
        tap("diary.new")
        let field = app.descendants(matching: .any)["diary.title"].firstMatch
        enter(title, in: field)
        let actual = field.value as? String ?? title
        XCTAssertTrue(actual.contains("Family"))
        let body = app.textViews["diary.body"].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 8))
        body.swipeUp()
        body.coordinate(withNormalizedOffset: .init(dx: 0.8, dy: 0.9)).tap()
        body.typeText("A fictional paragraph in the family space.")
        tap("diary.editDone")
        XCTAssertTrue(button("diary.editDone").wait(for: \.label, toEqual: "Edit", timeout: 8))
        tap("BackButton")
        XCTAssertTrue(item(actual).waitForExistence(timeout: 10))

        login(pin)
        tab("Notes", 3)
        XCTAssertTrue(item(actual).waitForExistence(timeout: 10))
        XCTAssertFalse(item("Owner diary").exists)
        item(actual).tap()
        XCTAssertTrue(body.waitForExistence(timeout: 8))
        XCTAssertTrue((body.value as? String ?? body.label).contains("fictional paragraph"))
        capture("06-family-reopened-diary")

        login(restricted)
        checkFiles(restricted: true)
        capture("07-restricted-files")
        tab("Notes", 3)
        XCTAssertTrue(item("Owner diary").waitForExistence(timeout: 10))
        XCTAssertFalse(item(actual).exists)
        XCTAssertTrue(button("diary.new").exists)

        login(owner)
        tab("Files", 2)
        XCTAssertTrue(item("Hidden policy").waitForExistence(timeout: 10))
        XCTAssertTrue(item("Travel policy").exists)
        capture("08-owner-files-intact")
        tab("Notes", 3)
        XCTAssertTrue(item("Owner diary").waitForExistence(timeout: 10))
        XCTAssertFalse(item(actual).exists)
    }

    private func checkFiles(restricted: Bool) {
        tab("Files", 2)
        XCTAssertTrue(item("Travel policy").waitForExistence(timeout: 10))
        XCTAssertFalse(item("Hidden policy").exists)
        XCTAssertTrue(button("lookup.open").waitForExistence(timeout: 8))
        XCTAssertEqual(button("files.export").exists, !restricted)
        XCTAssertEqual(button("Import Media").exists, !restricted)
    }

    private func login(_ password: String) {
        if app.state != .notRunning { app.terminate() }
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-hasUnlockedUnlimited", "YES", "-DemoModeEnabled", "YES"]
        app.launch()
        let field = app.secureTextFields["Enter password"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        XCTAssertFalse(app.secureTextFields["Re-enter password"].exists, "Prepare the synthetic vault first")
        enter(password, in: field)
        tap("Unlock")
        XCTAssertTrue(button("Photos").waitForExistence(timeout: 12) || button("vault.category.0").exists)
    }

    private func tab(_ label: String, _ index: Int) {
        let sidebar = button("vault.category.\(index)")
        tap(sidebar.exists && sidebar.isHittable ? "vault.category.\(index)" : label)
    }

    private func enter(_ text: String, in field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
    }

    private func item(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", label)).firstMatch
    }

    private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    private func reveal(_ element: XCUIElement) {
        if !element.exists { _ = element.waitForExistence(timeout: 3) }
        for _ in 0..<3 {
            if element.exists && element.isHittable { return }
            if element.exists && element.frame.midY < app.windows.firstMatch.frame.midY {
                app.swipeDown()
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 6))
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 6))
    }

    private func tap(_ id: String) {
        let control = button(id)
        reveal(control)
        control.tap()
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

/// A separate numeric-owner fixture keeps the calculator and normal login paths independent.
@MainActor
final class GuestCalculatorUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Pro-Calculator-Duo")
    }

    func testCalculatorResolvesManagedLegacyAndOwner() {
        openFiles(using: "02619573")
        XCTAssertTrue(document("Travel policy").waitForExistence(timeout: 10))
        XCTAssertFalse(document("Hidden policy").exists)
        XCTAssertFalse(app.buttons["files.export"].exists)
        XCTAssertFalse(app.buttons["Import Media"].exists)
        capture("09-calculator-restricted")

        openFiles(using: "164358")
        XCTAssertTrue(app.staticTexts["No Files Yet"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(document("Travel policy").exists)
        XCTAssertFalse(document("Hidden policy").exists)
        XCTAssertFalse(app.buttons["lookup.open"].exists)
        XCTAssertFalse(app.buttons["files.export"].exists)
        capture("10-calculator-blank")

        openFiles(using: "18452963")
        XCTAssertTrue(document("Hidden policy").waitForExistence(timeout: 10))
        XCTAssertTrue(document("Travel policy").exists)
        XCTAssertTrue(app.buttons["files.export"].exists)
        XCTAssertTrue(app.buttons["Import Media"].exists)
        capture("11-calculator-owner")
    }

    private func openFiles(using sequence: String) {
        if app.state != .notRunning { app.terminate() }
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-hasUnlockedUnlimited", "YES", "-DemoModeEnabled", "YES"]
        app.launch()
        let clear = app.buttons["AC"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 15))
        XCTAssertTrue(clear.wait(for: \.isHittable, toEqual: true, timeout: 10))
        clear.tap()
        for digit in sequence {
            app.buttons[String(digit)].firstMatch.tap()
        }
        app.buttons["="].firstMatch.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 12))
        let sidebar = app.buttons["vault.category.2"].firstMatch
        let tab = sidebar.exists && sidebar.isHittable ? sidebar : app.buttons["Files"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    private func document(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", label)).firstMatch
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
