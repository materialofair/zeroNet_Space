
import XCTest

/// Use a disposable sender from VaultProtectionFixtureTests and a fresh peer.
/// Between tests, mirror only the encrypted sync snapshots to On My iPhone
/// on the peer. Use a PocketTrips folder as the location marker.
@MainActor
final class FolderBackupUITests: XCTestCase {
    private let app = XCUIApplication()
    private var device: String { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "" }
    private var sender: Bool { device == "SealedPocket-20-Protection" }
    private var login: String { sender ? "Sample-Protection-20" : "Fictional-bay-4821" }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(sender || device == "SealedPocket-Plus-Peer")
    }

    private func tap(_ id: String) {
        let button = app.buttons[id].firstMatch
        for _ in 0..<4 {
            if button.waitForExistence(timeout: 1.5), button.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(button.isHittable, app.debugDescription)
        button.tap()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "iPhone-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func open(goToBackup: Bool = true) {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-hasUnlockedUnlimited", "NO", "-DemoModeEnabled", "NO"]
        app.launch()
        let password = app.secureTextFields.firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 12))
        let fresh = app.secureTextFields.count == 2
        password.tap()
        password.typeText(login)
        if fresh {
            let confirmation = app.secureTextFields.element(boundBy: 1)
            confirmation.tap()
            confirmation.typeText(login)
        }
        tap(fresh ? "Finish Setup" : "Unlock")
        if !goToBackup { return }
        openSettings()
    }

    private func openSettings() {
        tap("Settings")
        tap("protection.open")
        let gate = app.secureTextFields["spaces.ownerPassword"].firstMatch
        XCTAssertTrue(gate.waitForExistence(timeout: 9))
        gate.tap()
        gate.typeText(login + "\n")
        tap("auto.open")
    }

    private func configure() {
        capture("auto-setup")
        tap("auto.choose")
        let folder = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'PocketTrips'")).firstMatch
        if !folder.waitForExistence(timeout: 4) {
            let browse = app.buttons["Browse"].firstMatch
            if browse.exists && browse.isHittable { browse.tap() }
            let local = app.staticTexts["On My iPhone"].firstMatch
            if local.waitForExistence(timeout: 4), local.isHittable, !folder.exists { local.tap() }
        }
        XCTAssertTrue(folder.waitForExistence(timeout: 8), app.debugDescription)
        let choose = app.buttons["Open"].firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 7) && choose.isEnabled, app.debugDescription)
        choose.tap()
        let consent = app.alerts.buttons["Allow"].firstMatch
        if consent.waitForExistence(timeout: 2) { consent.tap() }
        let toggle = app.switches["auto.sync"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 9), app.debugDescription)
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        for id in ["auto.password", "auto.confirm"] {
            let field = app.secureTextFields[id].firstMatch
            if !field.isHittable { app.swipeUp() }
            field.tap()
            field.typeText("Fictional-sync-7462\n")
        }
        tap("auto.start")
    }

    private func check() {
        let snapshot = app.buttons["auto.snapshot"].firstMatch
        XCTAssertTrue(snapshot.waitForExistence(timeout: 22), app.debugDescription)
        XCTAssertFalse(app.staticTexts["auto.failed"].exists)
        if !sender {
            XCTAssertTrue(app.buttons["auto.peer"].firstMatch.waitForExistence(timeout: 8))
        }
        capture(sender ? "auto-saved" : "auto-received")
        let button = sender ? "auto.snapshot" : "auto.peer"
        tap(button)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'originals.preview.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(app.buttons["originals.selectAll"].firstMatch.value as? String, "6")
        capture("auto-browse")
        tap("originals.close")
    }

    func testChoosePrivateFolderAndReopen() throws {
        open()
        if app.buttons["auto.choose"].waitForExistence(timeout: 3) { configure() }
        check()
        app.terminate()
        open()
        check()
    }

    func testSavingADiarySchedulesNewVerifiedCopy() throws {
        try XCTSkipIf(sender)
        open(goToBackup: false)
        tap("Notes")
        let prior = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Return journey'")).firstMatch
        let updating = prior.waitForExistence(timeout: 2)
        if updating {
            prior.tap()
            tap("diary.editDone")
        } else {
            tap("diary.new")
            let field = app.descendants(matching: .any)["diary.title"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 6))
            field.tap()
            field.typeText("Return journey")
        }
        let body = app.textViews["diary.body"].firstMatch
        body.swipeUp()
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.8)).tap()
        body.typeText(updating ? "\nA separate edit on this phone." : "A new note on the other phone.")
        XCTAssertTrue(app.staticTexts["Saved on this device"].waitForExistence(timeout: 12))
        tap("diary.editDone")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["diary.new"].waitForExistence(timeout: 6))
        openSettings()
        let copies = app.buttons.matching(identifier: "auto.snapshot")
        XCTAssertTrue(copies.element(boundBy: updating ? 2 : 1).waitForExistence(timeout: 32), app.debugDescription)
        capture("auto-history")
        tap("auto.snapshot")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'originals.preview.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["originals.selectAll"].firstMatch.value as? String, "7")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Return journey'")).firstMatch.exists)
    }

    func testSenderReceivesNewDiaryAfterForegroundUnlock() throws {
        try XCTSkipUnless(sender)
        open(goToBackup: false)
        tap("Notes")
        let received = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Return journey'")).firstMatch
        XCTAssertTrue(received.waitForExistence(timeout: 25), app.debugDescription)
        received.tap()
        let body = app.textViews["diary.body"].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 7))
        XCTAssertTrue((body.value as? String ?? "").contains("other phone"))
        capture("auto-return")
    }

    func testDisableFolderBackup() throws {
        open()
        tap("auto.stop")
        let confirm = app.alerts.buttons["Turn off automatic backup"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        confirm.tap()
        XCTAssertTrue(app.buttons["auto.choose"].waitForExistence(timeout: 5))
        app.terminate()
        open()
        XCTAssertTrue(app.buttons["auto.choose"].waitForExistence(timeout: 5))
    }
}
