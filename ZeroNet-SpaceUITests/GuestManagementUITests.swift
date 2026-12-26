import StoreKitTest
import XCTest

/// Uses the synthetic owner prepared by GuestSpaceFixtureTests. Only a newly created,
/// uniquely named profile may be edited or deleted. Never select a profile by position.
@MainActor
final class GuestManagementUITests: XCTestCase {
    private let app = XCUIApplication()
    private let owner = "Pocket7391"
    private let label = "Visit " + String(UUID().uuidString.prefix(8))

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "SealedPocket-Pro-Sandbox-Duo")
    }

    func testOwnerManagesOnlyNewSpace() {
        let initial = String(Int.random(in: 50_000_000...59_999_999))
        let replacement = String(Int.random(in: 60_000_000...69_999_999))
        manage()
        XCTAssertFalse(profile.exists)
        tap("spaces.new")
        type(label, into: app.textFields["spaces.name"].firstMatch)
        setPIN(initial)
        tap("spaces.next")
        choosePolicy()
        tap("spaces.review")
        tap("spaces.commit")
        XCTAssertTrue(button("spaces.commit").waitForNonExistence(timeout: 20))

        openProfile()
        tap("spaces.preview")
        XCTAssertTrue(item("Travel policy.pdf").waitForExistence(timeout: 10))
        XCTAssertFalse(item("Hidden policy").exists)
        XCTAssertFalse(item("Owner diary").exists)
        capture("10-profile-preview")
        let inspect = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "spaces.inspect.")).firstMatch
        XCTAssertTrue(inspect.waitForExistence(timeout: 6))
        inspect.tap()
        XCTAssertTrue(button("folders.preview.close").waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["pdf.pageIndicator"].firstMatch.waitForExistence(timeout: 10))
        capture("10b-owner-inspect-pdf")
        tap("folders.preview.close")
        XCTAssertTrue(button("folders.preview.close").waitForNonExistence(timeout: 8))
        tap("spaces.close")
        XCTAssertTrue(button("spaces.close").waitForNonExistence(timeout: 8))

        tap("spaces.edit")
        setPIN(replacement)
        tap("spaces.commit")
        XCTAssertTrue(button("spaces.commit").waitForNonExistence(timeout: 10))
        tap("spaces.pause")
        XCTAssertTrue(button("spaces.pause").wait(for: \.label, toEqual: "Resume access", timeout: 6))
        capture("11-profile-paused")
        login(replacement, allowed: false)

        manage()
        openProfile()
        XCTAssertEqual(button("spaces.pause").label, "Resume access")
        tap("spaces.pause")
        XCTAssertTrue(button("spaces.pause").wait(for: \.label, toEqual: "Pause access", timeout: 6))
        login(initial, allowed: false)
        login(replacement)
        tab("Files", index: 2)
        XCTAssertTrue(item("Travel policy").waitForExistence(timeout: 10))
        XCTAssertFalse(item("Hidden policy").exists)

        manage()
        openProfile()
        tap("spaces.withdraw")
        choosePolicy()
        tap("spaces.commit")
        capture("12-withdraw-warning")
        confirmRemoval("Withdraw copies")
        XCTAssertTrue(button("spaces.commit").waitForNonExistence(timeout: 12))
        XCTAssertTrue(button("spaces.withdraw").waitForNonExistence(timeout: 12))
        tap("spaces.preview")
        XCTAssertTrue(item("This space is empty").waitForExistence(timeout: 8))
        XCTAssertFalse(item("Travel policy").exists)
        capture("13-empty-after-withdrawal")
        tap("spaces.close")
        XCTAssertTrue(button("spaces.close").waitForNonExistence(timeout: 8))

        assertCurrent()
        tap("spaces.delete")
        XCTAssertTrue(item(label).waitForExistence(timeout: 6))
        type(owner + "\n", into: app.secureTextFields["spaces.ownerPassword"].firstMatch)
        XCTAssertTrue(item("Permanently delete this space?").waitForExistence(timeout: 8))
        capture("14-delete-confirmation")
        confirmRemoval("Delete guest space")
        XCTAssertTrue(button("spaces.new").waitForExistence(timeout: 12))
        XCTAssertFalse(profile.exists)
        login(replacement, allowed: false)
    }

    func testFreeOwnerCanKeepAndWithdrawWithoutBuying() throws {
        let config = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DiaryProducts", withExtension: "storekit"))
        let store = try SKTestSession(contentsOf: config)
        store.disableDialogs = true
        guard store.disableDialogs else { return XCTFail("Requires the local StoreKit configuration") }
        store.clearTransactions()
        defer { store.resetToDefaultState(); store.clearTransactions() }

        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-hasUnlockedUnlimited", "NO", "-DemoModeEnabled", "NO"]
        app.launch()
        type(owner, into: app.secureTextFields["请输入密码"].firstMatch)
        tap("解锁")
        XCTAssertTrue(button("相片").waitForExistence(timeout: 12) || button("vault.category.0").exists)
        tab("设置", index: 4)
        tap("spaces.open")
        type(owner + "\n", into: app.secureTextFields["spaces.ownerPassword"].firstMatch)
        XCTAssertTrue(button("spaces.new").waitForExistence(timeout: 12))
        capture("15-guest-spaces-zh")
        tap("spaces.new")
        XCTAssertTrue(button("vip.restore").waitForExistence(timeout: 10))
        XCTAssertTrue(button("vip.purchase").waitForExistence(timeout: 12))
        XCTAssertTrue(item("多访客空间").exists)
        capture("16-guest-unlock-zh")
        tap("vip.close")
        XCTAssertTrue(button("vip.close").waitForNonExistence(timeout: 8))
        let alpha = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                     "spaces.profile.", "Alpha")).firstMatch
        reveal(alpha)
        alpha.tap()
        XCTAssertTrue(button("spaces.keep").waitForExistence(timeout: 10))
        XCTAssertTrue(button("spaces.withdraw").exists)
        XCTAssertFalse(button("spaces.assign").exists)
        capture("17-guest-retrieval-zh")
        tap("spaces.keep")
        XCTAssertTrue(item("Travel policy").waitForExistence(timeout: 8))
        XCTAssertFalse(button("vip.purchase").exists)
        XCTAssertTrue(store.allTransactions().isEmpty)
    }

    private var profile: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                         "spaces.profile.", label)).firstMatch
    }

    private func openProfile() {
        reveal(profile)
        profile.tap()
        assertCurrent()
    }

    private func assertCurrent() {
        XCTAssertTrue(app.navigationBars[label].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(button("spaces.preview").waitForExistence(timeout: 8))
    }

    private func choosePolicy() {
        let policy = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                      "spaces.row.", "Travel policy.pdf")).firstMatch
        XCTAssertTrue(app.textFields["spaces.search"].firstMatch.waitForExistence(timeout: 10))
        reveal(policy)
        policy.tap()
        XCTAssertTrue(policy.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    private func setPIN(_ pin: String) {
        type(pin, into: app.secureTextFields["spaces.pin"].firstMatch)
        type(pin, into: app.secureTextFields["spaces.confirmPin"].firstMatch)
    }

    private func confirmRemoval(_ title: String) {
        // UIKit may expose the localized button title instead of its SwiftUI identifier.
        let action = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR (label == %@ AND identifier != %@ AND identifier != %@ AND identifier != %@)",
            "spaces.confirmRemoval", title, "spaces.delete", "spaces.withdraw", "spaces.retryRemoval")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 6))
        XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 6))
        action.tap()
    }

    private func manage() {
        login(owner)
        tab("Settings", index: 4)
        tap("spaces.open")
        type(owner + "\n", into: app.secureTextFields["spaces.ownerPassword"].firstMatch)
        XCTAssertTrue(button("spaces.new").waitForExistence(timeout: 10))
    }

    private func login(_ value: String, allowed: Bool = true) {
        if app.state != .notRunning { app.terminate() }
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-hasUnlockedUnlimited", "YES", "-DemoModeEnabled", "YES"]
        app.launch()
        let field = app.secureTextFields["Enter password"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        XCTAssertFalse(app.secureTextFields["Re-enter password"].exists)
        type(value, into: field)
        tap("Unlock")
        if allowed {
            XCTAssertTrue(button("Photos").waitForExistence(timeout: 12) || button("vault.category.0").exists)
        } else {
            XCTAssertTrue(item("Incorrect password").waitForExistence(timeout: 10))
            XCTAssertTrue(field.exists)
            XCTAssertFalse(button("vault.category.0").exists)
        }
    }

    private func tab(_ title: String, index: Int) {
        let id = "vault.category.\(index)"
        tap(button(id).exists && button(id).isHittable ? id : title)
    }

    private func item(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }

    private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
    }

    private func tap(_ id: String) {
        let element = button(id)
        reveal(element)
        element.tap()
    }

    private func reveal(_ element: XCUIElement) {
        if !element.exists { _ = element.waitForExistence(timeout: 3) }
        for _ in 0..<4 {
            if element.exists && element.isHittable { return }
            if element.exists && element.frame.midY < app.windows.firstMatch.frame.midY {
                app.swipeDown()
            } else { app.swipeUp() }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 6))
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 6))
    }

    private func capture(_ label: String) {
        let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        image.name = label
        image.lifetime = .keepAlways
        add(image)
    }
}
