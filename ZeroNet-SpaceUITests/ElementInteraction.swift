import XCTest

extension XCUIElement {
    /// During keyboard and picker transitions, a button can become enabled
    /// while its center is still moving. Require two stable observations.
    @MainActor
    func tapWhenStable(file: StaticString = #filePath, line: UInt = #line) {
        var previous = CGRect.null
        let stable = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard self.exists, self.isEnabled, self.isHittable else {
                previous = .null
                return false
            }
            let current = self.frame
            defer { previous = current }
            return !current.isEmpty && current == previous
        }, object: nil)
        guard XCTWaiter.wait(for: [stable], timeout: 10) == .completed else {
            XCTFail("Control did not become stable and tappable", file: file, line: line)
            return
        }
        tap()
    }
}
