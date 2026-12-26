import StoreKitTest
import XCTest

/// Requires a synthetic vault seeded by ImportReviewTests and two simulator images.
@MainActor
final class ImportReviewUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-P0-Quota-Duo")
    }

    private func capture(_ title: String) {
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = title
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func tap(_ id: String) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        button.tap()
    }

    private func selectTwo() {
        let grid = app.images.matching(identifier: "PXGGridLayout-Info")
        XCTAssertTrue(grid.element(boundBy: 1).waitForExistence(timeout: 15), app.debugDescription)
        for i in 0..<2 {
            grid.element(boundBy: i).coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        }
        let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["Add", "Done", "添加", "完成"])).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        done.tap()
        XCTAssertTrue(app.buttons["import.vip"].waitForExistence(timeout: 12), app.debugDescription)
    }

    func testFreeSubsetThenLocalPurchaseResumesOnce() throws {
        let config = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DiaryProducts", withExtension: "storekit"))
        let store = try SKTestSession(contentsOf: config)
        store.disableDialogs = true
        guard store.disableDialogs else { return XCTFail("Local transaction session is required") }
        store.clearTransactions()
        defer { store.clearTransactions() }
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-DemoModeEnabled", "NO",
                               "-hasUnlockedUnlimited", "NO", "-autoLockTimeout", "-1"]
        app.launch()
        let field = app.secureTextFields["Enter password"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("QuotaTest-7391")
        tap("Unlock")
        XCTAssertTrue(app.buttons["library.pickPhotos"].waitForExistence(timeout: 8), app.debugDescription)
        capture("01-empty")
        tap("Import Media")
        let count = app.staticTexts["import.inventory"]
        XCTAssertTrue(count.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(count.label, "74 / 75")
        capture("02-inventory")
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "From Photos")).firstMatch.tap()
        selectTwo()
        capture("03-review")
        tap("import.vip")
        XCTAssertTrue(app.buttons["vip.restore"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["vip.purchase"].waitForExistence(timeout: 12), app.debugDescription)
        capture("04-paywall")
        tap("vip.restore")
        let noPurchase = app.staticTexts["vip.error"]
        XCTAssertTrue(noPurchase.waitForExistence(timeout: 16), app.debugDescription)
        XCTAssertEqual(noPurchase.label, "No purchases to restore")
        XCTAssertTrue(store.allTransactions().isEmpty)
        tap("vip.close")
        XCTAssertTrue(app.buttons["import.pick.1"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["import.pick.1"].isSelected)
        tap("import.first")
        XCTAssertTrue(app.buttons["import.pick.0"].isSelected)
        XCTAssertFalse(app.buttons["import.pick.1"].isSelected)
        tap("import.confirm")
        XCTAssertTrue(app.buttons["import.destination.photo"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(count.label, "75 / 75")
        capture("05-receipt")
        tap("import.destination.photo")
        XCTAssertTrue(app.buttons["Select"].waitForExistence(timeout: 10))
        tap("Import Media")
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertEqual(count.label, "75 / 75")
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "From Photos")).firstMatch.tap()
        selectTwo()
        XCTAssertFalse(app.buttons["import.first"].exists)
        tap("import.vip")
        tap("vip.purchase")
        XCTAssertTrue(app.buttons["import.done"].waitForExistence(timeout: 25), app.debugDescription)
        XCTAssertTrue(app.staticTexts["import.result"].label.contains("2"))
        XCTAssertEqual(store.allTransactions().count, 1)
        capture("06-unlocked")
        tap("import.done")
        let grid = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "vault.photo."))
        XCTAssertTrue(grid.element(boundBy: 2).waitForExistence(timeout: 6))
        XCTAssertEqual(grid.count, 3)

        // Simulate a cold start with no local VIP cache. The same verified
        // non-consumable should resume the folder request without a new sale.
        app.terminate()
        app.launch()
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.tap()
        field.typeText("QuotaTest-7391")
        tap("Unlock")
        tap("folders.open.photo")
        XCTAssertTrue(app.buttons["folders.create"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["vip.purchase"].exists)
        XCTAssertEqual(store.allTransactions().count, 1)
        capture("07-entitlement")
    }
}
