import UIKit
import XCTest

@testable import ZeroNet_Space

/// Exercise UIKit's real trait notifications with temporary windows in the
/// test host. No system recording is started and the account never unlocks.
@MainActor
final class ScreenCaptureTests: XCTestCase {
    func testCaptureTraitCoversAnAdditionalWindowAndReleasesOnlyAfterCaptureEnds() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let host = UIWindow(windowScene: scene)
        host.rootViewController = UIViewController()
        let modal = UIWindow(windowScene: scene)
        modal.rootViewController = UIViewController()
        let observer = PrivacySceneObserver.Probe(shield: PrivacyShieldCoordinator())
        let auth = AuthenticationViewModel()
        observer.authentication = auth
        observer.traitOverrides.sceneCaptureState = .inactive
        host.isHidden = false
        defer {
            observer.coverCapture = false
            observer.refresh()
            observer.removeFromSuperview()
            host.isHidden = true
            modal.isHidden = true
        }
        let content = try XCTUnwrap(host.rootViewController?.view)
        content.addSubview(observer)
        func protected(_ window: UIWindow) -> Bool {
            window.subviews.contains { $0.accessibilityIdentifier == "privacy-shield" && $0.isOpaque }
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(protected(host))
        observer.traitOverrides.sceneCaptureState = .active
        host.layoutIfNeeded()
        XCTAssertFalse(protected(host), "The setting defaults to off")
        observer.coverCapture = true
        observer.refresh()
        XCTAssertTrue(protected(host))
        modal.isHidden = false
        XCTAssertTrue(protected(modal))
        observer.traitOverrides.sceneCaptureState = .inactive
        host.layoutIfNeeded()
        observer.traitOverrides.sceneCaptureState = .active
        host.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(protected(host))
        XCTAssertTrue(protected(modal))
        observer.traitOverrides.sceneCaptureState = .inactive
        host.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(protected(host))
        XCTAssertFalse(protected(modal))
        observer.traitOverrides.sceneCaptureState = .active
        host.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(protected(host))
        XCTAssertTrue(protected(modal))
        observer.coverCapture = false
        observer.refresh()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(protected(host))
        XCTAssertFalse(protected(modal))
    }
}
