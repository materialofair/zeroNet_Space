import StoreKitTest
import XCTest

/// Seed VaultSearchFixtureTests.testPrepareSearchVault on this simulator first.
@MainActor
final class VaultSearchUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Search-Duo")
    }

    func testFreeSampleAndPaywall() throws {
        let config = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DiaryProducts", withExtension: "storekit"))
        let store = try SKTestSession(contentsOf: config)
        store.disableDialogs = true
        guard store.disableDialogs else { return XCTFail("A local StoreKit session is required") }
        store.clearTransactions()
        defer { store.resetToDefaultState(); store.clearTransactions() }
        let app = launch(vip: false)
        openSearch(in: app, tab: "Photos", index: 0)
        tap("lookup.sample", in: app)
        let field = app.textFields["lookup.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "7316")
        verifyResults(in: app)
        XCTAssertFalse(app.buttons["lookup.enable"].exists)
        XCTAssertFalse(app.staticTexts["lookup.ready"].exists)
        capture(app, "01-search-sample")
        tap("lookup.vip", in: app)
        XCTAssertTrue(app.buttons["vip.restore"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["vip.purchase"].waitForExistence(timeout: 12))
        capture(app, "02-search-paywall")
        tap("vip.close", in: app)
        XCTAssertTrue(app.buttons["vip.close"].waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["lookup.ready"].exists)
        XCTAssertTrue(store.allTransactions().isEmpty)
        tap("lookup.close", in: app)
    }

    func testVIPSearchAcrossLibrariesReopenAndClear() {
        let app = launch(vip: true)
        openSearch(in: app, tab: "Files", index: 2)
        let enable = app.buttons["lookup.enable"].firstMatch
        if enable.waitForExistence(timeout: 4) {
            capture(app, "03-search-consent")
            tap("lookup.enable", in: app)
        }
        let ready = app.staticTexts["lookup.ready"].firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 60))
        let field = app.textFields["lookup.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("7316\n")
        verifyResults(in: app)
        capture(app, "04-search-vault")
        tap("lookup.result.pdf", in: app)
        let page = app.buttons["pdf.pageIndicator"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 12))
        XCTAssertTrue(page.wait(for: \.label, toEqual: "2 / 3", timeout: 8))
        capture(app, "05-search-pdf-page-two")
        closePreview(in: app)
        for kind in ["diary", "photo"] {
            tap("lookup.result." + kind, in: app)
            XCTAssertTrue(app.buttons["lookup.previewClose"].waitForExistence(timeout: 10))
            if kind == "photo" {
                XCTAssertTrue(app.images["vault.photo.loaded"].waitForExistence(timeout: 10))
            } else {
                let body = app.descendants(matching: .any)["diary.body"].firstMatch
                XCTAssertTrue(body.waitForExistence(timeout: 10))
                XCTAssertTrue((body.value as? String ?? body.label).contains("7316"))
            }
            capture(app, "06-search-" + kind)
            closePreview(in: app)
        }
        tap("lookup.close", in: app)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        openSearch(in: app, tab: "Notes", index: 3)
        XCTAssertTrue(ready.waitForExistence(timeout: 15))
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertFalse((field.value as? String ?? "").contains("7316"))
        XCTAssertFalse(app.buttons["lookup.result.pdf"].exists)
        capture(app, "07-search-reopened")
        tap("lookup.manage", in: app)
        tap("lookup.clear", in: app)
        tap("lookup.confirmClear", in: app)
        XCTAssertTrue(enable.waitForExistence(timeout: 10))
        XCTAssertFalse(ready.exists)
        capture(app, "08-search-cleared")
        tap("lookup.close", in: app)
    }

    func testLockDismissesSearchAndDiscardsQuery() {
        let app = launch(vip: true, chinese: true)
        openSearch(in: app, tab: "相片", index: 0)
        if app.buttons["lookup.enable"].waitForExistence(timeout: 3) {
            capture(app, "10-search-consent-zh")
            tap("lookup.enable", in: app)
        }
        let field = app.textFields["lookup.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 60))
        field.tap()
        field.typeText("7316\n")
        XCTAssertTrue(app.buttons["lookup.result.pdf"].waitForExistence(timeout: 8))
        capture(app, "11-search-results-zh")
        let window = app.windows.firstMatch
        let bottom = window.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 1))
            .withOffset(.init(dx: 0, dy: -3))
        bottom.press(forDuration: 0.05,
                     thenDragTo: window.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.35)),
                     withVelocity: .fast, thenHoldForDuration: 0)
        let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 8), .completed)
        app.activate()
        XCTAssertTrue(app.secureTextFields["请输入密码"].waitForExistence(timeout: 10))
        XCTAssertFalse(field.exists)
        XCTAssertFalse(app.buttons["lookup.result.pdf"].exists)
        capture(app, "09-search-locked")
    }

    private func launch(vip: Bool, chinese: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        let flag = vip ? "YES" : "NO"
        app.launchArguments = ["-AppleLanguages", chinese ? "(zh-Hans)" : "(en)", "-AppleLocale", chinese ? "zh_CN" : "en_US",
                               "-hasUnlockedUnlimited", flag, "-DemoModeEnabled", flag]
        app.launch()
        let field = app.secureTextFields[chinese ? "请输入密码" : "Enter password"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        XCTAssertFalse(app.secureTextFields["Re-enter password"].exists, "Prepare the synthetic search fixture first")
        field.tap()
        field.typeText("LookupTest-8613")
        tap(chinese ? "解锁" : "Unlock", in: app)
        XCTAssertTrue(app.buttons[chinese ? "相片" : "Photos"].firstMatch.waitForExistence(timeout: 12))
        return app
    }

    private func openSearch(in app: XCUIApplication, tab: String, index: Int) {
        let sidebar = app.buttons["vault.category.\(index)"]
        let category = sidebar.exists && sidebar.isHittable ? sidebar : app.buttons[tab].firstMatch
        XCTAssertTrue(category.waitForExistence(timeout: 6))
        category.tap()
        tap("lookup.open", in: app)
    }

    private func closePreview(in app: XCUIApplication) {
        tap("lookup.previewClose", in: app)
        XCTAssertTrue(app.buttons["lookup.previewClose"].waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.textFields["lookup.field"].firstMatch.waitForExistence(timeout: 8))
    }

    private func verifyResults(in app: XCUIApplication) {
        for kind in ["photo", "pdf", "diary"] {
            let result = app.buttons["lookup.result." + kind].firstMatch
            if !result.waitForExistence(timeout: 3) { app.swipeUp() }
            XCTAssertTrue(result.waitForExistence(timeout: 6), "Missing \(kind) result")
        }
    }

    private func tap(_ identifier: String, in app: XCUIApplication) {
        let button = app.buttons[identifier].firstMatch
        if !button.exists { _ = button.waitForExistence(timeout: 5) }
        if !button.exists || !button.isHittable {
            if button.exists && button.frame.midY < app.frame.midY {
                app.swipeDown()
            } else {
                app.swipeUp()
            }
            if !button.exists || !button.isHittable { app.swipeDown() }
        }
        if !button.exists { XCTAssertTrue(button.waitForExistence(timeout: 6), identifier) }
        if !button.isHittable { XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5), identifier) }
        button.tap()
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
