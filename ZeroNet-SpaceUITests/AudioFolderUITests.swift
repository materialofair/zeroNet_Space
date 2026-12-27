import XCTest

extension AudioUITests {
    @MainActor
    func testRecordingFromFolderMovesToRootAndPlays() {
        continueAfterFailure = false
        let app = openAudioPage(vip: true)
        let folder = "Session " + UUID().uuidString.prefix(8)
        app.buttons["folders.open.audio"].tap()
        app.buttons["folders.create"].tap()
        let name = app.textFields["folders.name"]
        name.tap()
        name.typeText(folder)
        app.buttons["folders.save"].tapWhenStable()
        XCTAssertTrue(app.navigationBars[folder].waitForExistence(timeout: 5))
        app.buttons["folders.done"].tap()
        XCTAssertTrue(app.buttons["folders.open.audio"].label.contains(folder))

        app.buttons["audio.record"].tap()
        allowMicrophoneIfNeeded()
        XCTAssertTrue(app.staticTexts["Recording"].waitForExistence(timeout: 6))
        let elapsed = app.staticTexts.matching(NSPredicate(
            format: "label MATCHES %@ AND label != %@", "[0-9]{2}:[0-9]{2}", "00:00")).firstMatch
        XCTAssertTrue(elapsed.waitForExistence(timeout: 6))
        app.buttons["audio.save"].tap()
        let recording = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "New Recording ")).firstMatch
        XCTAssertTrue(recording.waitForExistence(timeout: 12))
        let title = recording.label
        recording.press(forDuration: 1)
        app.buttons["Move to Folder"].tap()
        let preview = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "folders.preview.")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        preview.tap()
        XCTAssertTrue(app.descendants(matching: .any)["folders.preview.content"].firstMatch.waitForExistence(timeout: 12))
        app.buttons["folders.preview.close"].tap()
        app.buttons["folders.destination.root"].tap()
        app.buttons["folders.confirmMove"].tap()
        XCTAssertTrue(app.staticTexts[title].waitForNonExistence(timeout: 6))

        app.buttons["folders.open.audio"].tap()
        app.buttons["folders.up"].tap()
        app.buttons["folders.done"].tap()
        let restored = app.staticTexts[title]
        XCTAssertTrue(restored.waitForExistence(timeout: 6))
        let audioRow = app.cells.containing(.staticText, identifier: title).firstMatch
        audioRow.buttons["Play"].tap()
        XCTAssertTrue(app.sliders["Playback position"].waitForExistence(timeout: 6))
        restored.press(forDuration: 1)
        app.buttons["Delete"].firstMatch.tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(restored.waitForNonExistence(timeout: 6))
    }
}
