import XCTest

extension XCUIElement {
    /// During keyboard and picker transitions, a button can become enabled
    /// while its center is still moving. Require two stable observations.
    @MainActor
    func waitForStableHitTarget(timeout: TimeInterval = 10) -> Bool {
        var previous = CGRect.null
        let stable = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            // Read the frame and enabled state from the same accessibility snapshot.
            // Separate queries can straddle a transition and are costly on long lists.
            guard let snapshot = try? self.snapshot(), snapshot.isEnabled, self.isHittable else {
                previous = .null
                return false
            }
            let current = snapshot.frame
            defer { previous = current }
            return !current.isEmpty && current == previous
        }, object: nil)
        return XCTWaiter.wait(for: [stable], timeout: timeout) == .completed
    }

    @MainActor
    func tapWhenStable(timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        guard waitForStableHitTarget(timeout: timeout) else {
            XCTFail("Control did not become stable and tappable", file: file, line: line)
            return
        }
        tap()
    }
}

extension XCTestCase {
    @MainActor
    func reachAuthenticationElement(
        _ element: XCUIElement, scroll: XCUIElement, app: XCUIApplication,
        fullyVisible: Bool = false, file: StaticString = #filePath, line: UInt = #line
    ) {
        for _ in 0..<12 {
            // XCUI's default swipe starts near the full ScrollView bottom, which
            // can be underneath the keyboard. Drag only within unobscured content.
            let top = max(scroll.frame.minY + 12, app.frame.minY + 80)
            let keyboardTop = app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame.minY - 44 : app.frame.maxY - 34
            let bottom = min(scroll.frame.maxY, keyboardTop) - 12
            let rect = element.frame
            if element.isHittable && (!fullyVisible || (rect.minY >= top && rect.maxY <= bottom)) { return }
            let height = max(bottom - top, 60)
            let upper = top + height * 0.2
            let lower = top + height * 0.8
            let needsDown = fullyVisible ? rect.minY < top : rect.maxY < top
            let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            let start = origin.withOffset(CGVector(dx: scroll.frame.minX + 8, dy: needsDown ? upper : lower))
            let end = origin.withOffset(CGVector(dx: scroll.frame.minX + 8, dy: needsDown ? lower : upper))
            start.press(forDuration: 0.1, thenDragTo: end)
        }
        XCTFail(
            "Authentication control is unreachable. Require full visibility: \(fullyVisible), frame: \(element.frame)",
            file: file, line: line
        )
    }
}
