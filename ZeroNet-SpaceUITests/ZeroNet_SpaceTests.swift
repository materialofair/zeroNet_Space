//
//  Private_AlbumUITestsLaunchTests.swift
//  ZeroNet-SpaceUITests
//
//  Created by WangQiao on 2025/11/5.
//

import UIKit
import XCTest

final class Private_AlbumUITestsLaunchTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunch() {
        let device = XCUIDevice.shared
        let initialAppearance = device.appearance
        let initialOrientation = device.orientation
        defer {
            device.orientation = initialOrientation.isValidInterfaceOrientation ? initialOrientation : .portrait
            device.appearance = initialAppearance
        }

        // Xcode 27.3 repeated the same language and orientation dozens of
        // times. Launch exactly once for each combination, including dark mode.
        for dark in [false, true] {
            device.appearance = dark ? .dark : .light
            for orientation in [UIDeviceOrientation.portrait, .landscapeRight] {
                device.orientation = orientation
                for item in AuthenticationLocaleFixtures.cases {
                    let name = [item.language, dark ? "dark" : "light",
                                orientation.isLandscape ? "landscape" : "portrait"].joined(separator: "-")
                    let app = XCUIApplication()
                    app.launchArguments = ["-AppleLanguages", "(\(item.language))", "-AppleLocale", item.language]
                    app.launch()
                    defer { app.terminate() }

                    XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 10), name)
                    XCTAssertTrue(app.secureTextFields[item.setup].exists || app.secureTextFields[item.login].exists, name)
                    XCTAssertEqual(device.appearance, dark ? .dark : .light, name)
                    XCTAssertEqual(device.orientation, orientation, name)
                    let attachment = XCTAttachment(screenshot: app.screenshot())
                    attachment.name = "Launch-\(name)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
        }
    }
}
