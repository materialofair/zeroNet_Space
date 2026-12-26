import UIKit
import XCTest

extension XCTestCase {
    /// Operate Device Hub when prompted. Xcode 27.3 exposes the hinge angle,
    /// but the Duo 27.2 simulator rejects both reading and writing it.
    @MainActor
    func exerciseDuoDisplays(
        in app: XCUIApplication,
        evidence: String,
        rotateWhenOpen: Bool = false,
        verify: () -> Void
    ) throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.contains("Duo") == true,
                          "Requires the iPhone Duo simulator and Device Hub.")
        let device = XCUIDevice.shared
        let original = device.orientation
        defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
        device.orientation = .portrait

        // On Duo, app.frame can describe the unrotated display and app.screenshot()
        // can capture the inactive black screen. Inspect the actual foreground window.
        let window = app.windows.firstMatch
        func inspect(_ name: String, inner: Bool, landscape: Bool? = nil) {
            print("Device Hub: switch to \(name)")
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard app.state == .runningForeground, window.exists else { return false }
                let frame = window.frame
                let shorter = min(frame.width, frame.height)
                let longer = max(frame.width, frame.height)
                guard shorter > 0, inner ? shorter >= 640 && longer >= 900 : shorter < 640 && longer < 900 else {
                    return false
                }
                if let landscape, (frame.width > frame.height) != landscape { return false }
                return self.hasDuoContent(window.screenshot())
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 120), .completed,
                           "Did not reach \(name). Active window \(window.frame)")
            print("DUO_DISPLAY \(name) \(window.frame)")
            verify()
            let screenshot = window.screenshot()
            XCTAssertTrue(hasDuoContent(screenshot), "Blank \(name) capture")
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = "\(evidence)-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        inspect("outer", inner: false, landscape: false)
        inspect("inner", inner: true)
        if rotateWhenOpen {
            let firstLandscape = window.frame.width > window.frame.height
            inspect("inner-rotated", inner: true, landscape: !firstLandscape)
            inspect("inner-restored", inner: true, landscape: firstLandscape)
        }
        inspect("outer-again", inner: false, landscape: false)
    }

    /// Reject a blank transition frame in either appearance without comparing to a golden image.
    private func hasDuoContent(_ screenshot: XCUIScreenshot) -> Bool {
        guard let image = screenshot.image.cgImage else { return false }
        let side = 32
        var rgb = [UInt8](repeating: 0, count: side * side * 4)
        return rgb.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            let samples = buffer.bindMemory(to: UInt8.self)
            let brightness = stride(from: 0, to: samples.count, by: 4).map { i in
                Int(samples[i]) + Int(samples[i + 1]) + Int(samples[i + 2])
            }
            return (brightness.max() ?? 0) - (brightness.min() ?? 0) > 60
        }
    }
}
