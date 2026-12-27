import XCTest

final class AudioUITests: XCTestCase {
    @MainActor
    func testAudioNavigationAndImportPicker() throws {
        continueAfterFailure = false
        let app = openAudioPage()
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Audio tab"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["audio.import"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["audio.record"].waitForExistence(timeout: 3))
    }

    @MainActor
    func openAudioPage(vip: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments += ["-hasUnlockedUnlimited", vip ? "YES" : "NO", "-DemoModeEnabled", vip ? "YES" : "NO"]
        app.launch()
        let password = "AudioUITest-7391"
        if app.secureTextFields["Re-enter password"].waitForExistence(timeout: 5) {
            app.secureTextFields["Enter password"].tapWhenStable()
            app.secureTextFields["Enter password"].typeText(password)
            app.secureTextFields["Re-enter password"].tapWhenStable()
            app.secureTextFields["Re-enter password"].typeText(password + "\n")
        } else if app.secureTextFields["Enter password"].exists {
            app.secureTextFields["Enter password"].tapWhenStable()
            app.secureTextFields["Enter password"].typeText(password)
            app.buttons["Unlock"].tap()
        }
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(app.buttons["Media"].firstMatch.waitForExistence(timeout: 10))
        let expanded = app.buttons["vault.category.1"].exists && app.buttons["vault.category.1"].isHittable
        if !expanded && tabs.exists {
            XCTAssertEqual(tabs.buttons.allElementsBoundByIndex.map(\.label), ["Photos", "Media", "Files", "Notes", "Settings"])
        }
        if !expanded && !tabs.exists {
            for name in ["Photos", "Media", "Files", "Notes", "Settings"] {
                XCTAssertTrue(app.buttons[name].firstMatch.isHittable, name)
            }
        }
        let media = expanded ? app.buttons["vault.category.1"] : app.buttons["Media"].firstMatch
        let settings = expanded ? app.buttons["vault.category.4"] : app.buttons["Settings"].firstMatch
        media.tap()
        let audioSegment = app.segmentedControls.buttons["Audio"]
        if audioSegment.waitForExistence(timeout: 3) {
            audioSegment.tap()
        }
        XCTAssertTrue(app.buttons["audio.import"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["audio.record"].waitForExistence(timeout: 3))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        media.tap()
        if audioSegment.waitForExistence(timeout: 3) {
            audioSegment.tap()
        }
        XCTAssertTrue(app.buttons["audio.record"].waitForExistence(timeout: 3))

        return app
    }

    @MainActor
    func allowMicrophoneIfNeeded() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.alerts.firstMatch.waitForExistence(timeout: 3) {
            let allow = springboard.alerts.buttons["Allow"]
            if allow.exists { allow.tap() }
            else if springboard.alerts.buttons["OK"].exists { springboard.alerts.buttons["OK"].tap() }
            else if springboard.alerts.buttons["允许"].exists { springboard.alerts.buttons["允许"].tap() }
            else if springboard.alerts.buttons["好"].exists { springboard.alerts.buttons["好"].tap() }
        }
    }

    @MainActor
    private func confirmFreeSharing(in app: XCUIApplication, name: String) {
        let action = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label IN %@", "header.closeButton", ["Copy", "Save to Files"])).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.staticTexts["vip.title"].exists)
        let exported = XCTAttachment(screenshot: app.screenshot())
        exported.name = name
        exported.lifetime = .keepAlways
        add(exported)
        let close = app.buttons["header.closeButton"].firstMatch
        if close.exists { close.tap() } else { app.swipeDown() }
    }

    @MainActor
    func testAudioNavigationRecordingPlaybackAndDelete() throws {
        continueAfterFailure = false
        let app = openAudioPage()

        app.buttons["audio.record"].tap()
        allowMicrophoneIfNeeded()
        XCTAssertTrue(app.staticTexts["Recording"].waitForExistence(timeout: 5))
        let elapsed = app.staticTexts.matching(NSPredicate(
            format: "label MATCHES %@ AND label != %@", "[0-9]{2}:[0-9]{2}", "00:00")).firstMatch
        XCTAssertTrue(elapsed.waitForExistence(timeout: 5))
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.staticTexts["Paused"].exists)
        app.buttons["Resume Recording"].tap()
        XCTAssertTrue(app.staticTexts["Recording"].exists)
        let recording = XCTAttachment(screenshot: app.screenshot())
        recording.name = "Audio recording"
        recording.lifetime = .keepAlways
        add(recording)
        app.buttons["audio.save"].tap()
        let memo = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "New Recording ")).firstMatch
        XCTAssertTrue(memo.waitForExistence(timeout: 10))
        let share = app.cells.containing(.staticText, identifier: memo.label).firstMatch.buttons["audio.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 6))
        share.tap()
        confirmFreeSharing(in: app, name: "Free audio share")
        XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8))

        app.buttons["audio.batchExport"].tap()
        let confirm = app.buttons["batchExport.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertTrue(app.buttons["batchExport.item.audio"].firstMatch.exists)
        for type in ["photo", "video", "document"] {
            XCTAssertFalse(app.buttons["batchExport.item." + type].firstMatch.exists)
        }
        app.buttons["Select All"].tap()
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()
        confirmFreeSharing(in: app, name: "Free batch audio share")
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 8))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8))
        app.buttons["Play"].firstMatch.tap()
        XCTAssertTrue(app.sliders["Playback position"].waitForExistence(timeout: 5))
        app.sliders["Playback position"].adjust(toNormalizedSliderPosition: 0.5)
        let list = XCTAttachment(screenshot: app.screenshot())
        list.name = "Audio playback"
        list.lifetime = .keepAlways
        add(list)
        memo.press(forDuration: 1)
        app.buttons["Rename"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("UI Audio Memo")
        XCTAssertEqual(field.value as? String, "UI Audio Memo")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["UI Audio Memo"].waitForExistence(timeout: 3))
        // Leaving playback releases the selected player and re-enables its row's swipe actions.
        app.segmentedControls.buttons["Videos"].tap()
        app.segmentedControls.buttons["Audio"].tap()
        app.staticTexts["UI Audio Memo"].swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["audio.record"].exists)
        XCTAssertFalse(app.staticTexts["UI Audio Memo"].exists)
        app.buttons["audio.import"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
    }
}
