import XCTest

/// Only the new, synthetic Share simulator is allowed to drive the system
/// picker. Match the installed extension by name, never a suggested recipient.
@MainActor
extension OwnerConvenienceUITests {
    func systemPhoto() -> XCUIApplication {
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        let proceed = photos.buttons.matching(NSPredicate(format: "label IN %@", ["Continue", "继续"])).firstMatch
        let grid = photos.images.matching(identifier: "PXGGridLayout-Info")
        let share = photos.buttons.matching(NSPredicate(format: "label IN %@", ["Share", "共享", "分享"])).firstMatch
        // On first launch Photos can render the grid before presenting What's New.
        // Only repeat the selection when that sheet actually intercepted the tap.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            proceed.exists || grid.firstMatch.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
        for attempt in 0..<2 {
            if proceed.exists {
                proceed.tapWhenStable()
                XCTAssertTrue(proceed.waitForNonExistence(timeout: 10))
                if share.exists { break }
            }
            XCTAssertTrue(grid.firstMatch.waitForExistence(timeout: 15))
            let image = grid.element(boundBy: max(0, grid.count - 1))
            image.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
            if share.waitForExistence(timeout: 6) || attempt == 1 || !proceed.exists { break }
        }
        XCTAssertTrue(share.waitForExistence(timeout: 6), photos.debugDescription)
        share.tap()
        return photos
    }

    func openExtension(in host: XCUIApplication) {
        let sheet = host.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 8), host.debugDescription)
        let target = host.descendants(matching: .any).matching(NSPredicate(
            format: "label == 'SealedPocket' OR identifier == 'com.zeronetspace.unlimited-imports.Share'"
        )).firstMatch
        let more = host.buttons.matching(NSPredicate(format: "label IN %@", ["More", "更多"])).firstMatch
        for _ in 0..<4 {
            if target.waitForExistence(timeout: 1), target.isHittable { break }
            if more.exists && more.isHittable { more.tap(); break }
            let start = sheet.coordinate(withNormalizedOffset: .init(dx: 0.82, dy: 0.35))
            start.press(forDuration: 0.08, thenDragTo: sheet.coordinate(withNormalizedOffset: .init(dx: 0.15, dy: 0.35)))
        }
        XCTAssertTrue(target.waitForExistence(timeout: 5), host.debugDescription)
        target.tap()
    }

    func systemPDF() -> XCUIApplication {
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launch()
        let browse = files.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览"])).firstMatch
        if browse.waitForExistence(timeout: 4) { browse.tap() }
        let local = files.descendants(matching: .any).matching(NSPredicate(
            format: "label IN %@", ["On My iPhone", "我的 iPhone", "我的iPhone"]
        )).firstMatch
        if local.waitForExistence(timeout: 3) { local.tap() }
        let selected = files.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH 'TravelDemo' OR identifier BEGINSWITH 'TravelDemo'"
        )).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 8), files.debugDescription)
        selected.press(forDuration: 1.1)
        let share = files.buttons.matching(NSPredicate(format: "label IN %@", ["Share", "共享", "分享"])).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5), files.debugDescription)
        share.tap()
        return files
    }

    func captureSystem(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "iPhone-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func openInbox(enable: Bool) {
        tap("设置")
        tap("inbox.open")
        XCTAssertFalse(app.switches["inbox.enabled"].exists)
        ownerCheck()
        let control = app.switches["inbox.enabled"].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription)
        if (control.value as? String == "1") != enable {
            control.coordinate(withNormalizedOffset: .init(dx: 0.91, dy: 0.5)).tap()
            let expected = app.switches.matching(NSPredicate(format: "identifier == 'inbox.enabled' AND value == %@",
                                                              enable ? "1" : "0")).firstMatch
            XCTAssertTrue(expected.waitForExistence(timeout: 8), app.debugDescription)
        }
        capture("inbox-settings")
    }

    func sendToInbox(_ host: XCUIApplication) {
        openExtension(in: host)
        let accept = host.buttons["receive.accept"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 10), host.debugDescription)
        captureSystem("inbox-send")
        accept.tap()
        XCTAssertTrue(host.staticTexts["receive.success"].firstMatch.waitForExistence(timeout: 16), host.debugDescription)
        captureSystem("inbox-sent")
        host.buttons["receive.close"].firstMatch.tap()
        host.terminate()
    }

    func acceptIncoming(_ count: Int, saved: Int, creatingFolder folder: String? = nil) {
        launch(true, vip: folder != nil)
        XCTAssertTrue(app.buttons["inbox.notice"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        capture("inbox-notice")
        tap("inbox.notice")
        let pending = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'inbox.item.'"))
        XCTAssertFalse(pending.firstMatch.exists)
        ownerCheck()
        XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(pending.count, count)
        tap("inbox.all")
        if let folder {
            tap("folders.import.photo")
            tap("folders.newDestination")
            let field = app.textFields["folders.name"]
            XCTAssertTrue(field.waitForExistence(timeout: 6))
            field.tap()
            field.typeText(folder)
            tap("folders.save")
            tap("folders.confirmMove")
            let target = app.buttons["folders.import.photo"].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 8))
            XCTAssertTrue(target.label.contains(folder))
            XCTAssertEqual(pending.count, count)
        } else {
            XCTAssertFalse(app.buttons["folders.import.photo"].exists)
            XCTAssertFalse(app.buttons["folders.import.document"].exists)
        }
        capture("inbox-review")
        tap("inbox.import")
        let result = app.descendants(matching: .any)["inbox.saved"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertTrue(result.label.contains("\(saved)"))
        XCTAssertEqual(pending.count, count - saved)
        capture("inbox-imported")
        tap("inbox.close")
        XCTAssertTrue(app.buttons["inbox.notice"].firstMatch.waitForNonExistence(timeout: 5))
    }
}
