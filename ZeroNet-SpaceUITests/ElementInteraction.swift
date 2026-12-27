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
