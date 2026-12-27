import XCTest
@testable import ZeroNet_Space

@MainActor
final class GuestCredentialsTests: XCTestCase {
    private let owner = "synthetic-owner"
    private let first = GuestProfile(id: UUID(), name: "A", enabled: true, allowImport: false, allowShare: true)
    private let second = GuestProfile(id: UUID(), name: "B", enabled: true, allowImport: true, allowShare: false)

    private func withCredentials(_ perform: (GuestCredentials, KeychainService, String) throws -> Void) throws {
        let keychain = KeychainService(service: "guest-pro-tests-" + UUID().uuidString)
        let mode = GuestModeManager.shared.currentMode
        let wasVIP = AppSettings.shared.isVIP
        defer {
            keychain.clearAllKeychainData()
            GuestModeManager.shared.setAuthenticationMode(mode)
            AppSettings.shared.isVIP = wasVIP
        }
        let ownerKey = try keychain.savePassword(owner)
        GuestModeManager.shared.startOwnerSession(key: ownerKey)
        AppSettings.shared.isVIP = true
        let credentials = GuestCredentials(keychain: keychain)
        try perform(credentials, keychain, ownerKey)
    }

    func testIndependentKeysSurviveResetAndOwnerPasswordChange() throws {
        try withCredentials { store, keychain, key in
            try store.create(first, pin: "082314", ownerKey: key)
            try store.create(second, pin: "78240691", ownerKey: key)
            let a = try XCTUnwrap(store.unlock(pin: "082314"))
            let b = try XCTUnwrap(store.unlock(pin: "78240691"))
            XCTAssertEqual(a.profile, first)
            XCTAssertEqual(b.profile, second)
            XCTAssertNotEqual(a.key, b.key)
            XCTAssertNotEqual(a.key, key)
            XCTAssertEqual(try store.key(for: first.id, ownerKey: key), a.key)
            XCTAssertThrowsError(try store.key(for: first.id, ownerKey: b.key))
            let changed = try keychain.changePassword(oldPassword: owner, newPassword: "synthetic-changed")
            XCTAssertEqual(changed, key)
            try store.update(first, pin: "486200", ownerKey: changed)
            XCTAssertNil(try store.unlock(pin: "082314"))
            XCTAssertEqual(try store.unlock(pin: "486200")?.key, a.key)
            try store.remove(first.id, ownerKey: key)
            XCTAssertNil(try store.unlock(pin: "486200"))
            XCTAssertEqual(try store.unlock(pin: "78240691")?.key, b.key)
        }
    }

    func testNormalizedNamesStayUniqueOnCreateAndRenameIncludingPausedSpaces() throws {
        try withCredentials { store, _, key in
            var original = first
            original.name = "  Café  "
            original.enabled = false
            try store.create(original, pin: "082314", ownerKey: key)
            var other = second
            other.name = " ＣＡＦＥ "
            XCTAssertThrowsError(try store.create(other, pin: "78240691", ownerKey: key)) {
                guard case GuestCredentialError.duplicateName = $0 else { return XCTFail("Expected duplicate name") }
            }
            try store.create(second, pin: "78240691", ownerKey: key)
            XCTAssertThrowsError(try store.update(other, pin: nil, ownerKey: key))
            XCTAssertEqual(try store.profiles().map(\.name), ["Café", "B"])
            original.name = "CAFE"
            try store.update(original, pin: nil, ownerKey: key)
            XCTAssertEqual(try store.profiles().map(\.name), ["CAFE", "B"])
        }
    }

    func testPreviouslyUsedOwnerDataKeyIsNotAGuestPIN() throws {
        try withCredentials { store, keychain, _ in
            let key = try keychain.savePassword("508274")
            GuestModeManager.shared.startOwnerSession(key: key)
            try keychain.changePassword(oldPassword: "508274", newPassword: "281375")
            XCTAssertThrowsError(try store.create(first, pin: "508274", ownerKey: key))
            XCTAssertThrowsError(try store.create(first, pin: "281375", ownerKey: key))
        }
    }

    func testSuspendedCredentialsAndLegacyPINRemainReserved() throws {
        try withCredentials { store, keychain, key in
            try keychain.saveGuestPassword("691533")
            XCTAssertThrowsError(try store.validateAvailablePIN("691533", ownerKey: key))
            XCTAssertNoThrow(try store.validateAvailablePIN("746081", ownerKey: key))
            XCTAssertThrowsError(try store.create(first, pin: "691533", ownerKey: key))
            XCTAssertThrowsError(try store.create(first, pin: "12345", ownerKey: key))
            XCTAssertThrowsError(try store.create(first, pin: "123456789", ownerKey: key))
            XCTAssertThrowsError(try store.create(first, pin: "34567a", ownerKey: key))
            try store.create(first, pin: "746081", ownerKey: key)
            var disabled = first
            disabled.enabled = false
            try store.update(disabled, pin: nil, ownerKey: key)
            XCTAssertNil(try store.unlock(pin: "746081"))
            XCTAssertThrowsError(try store.validateAvailablePIN("746081", ownerKey: key))
            XCTAssertThrowsError(try store.create(second, pin: "746081", ownerKey: key))
            XCTAssertThrowsError(try keychain.saveGuestPassword("746081"))
            XCTAssertThrowsError(try keychain.changePassword(oldPassword: owner, newPassword: "746081"))
            XCTAssertThrowsError(try keychain.changePassword(oldPassword: owner, newPassword: "691533"))
            XCTAssertTrue(keychain.verifyPassword(owner))
            XCTAssertTrue(keychain.verifyGuestPassword("691533"))
            try store.update(first, pin: nil, ownerKey: key)
            XCTAssertEqual(try store.unlock(pin: "746081")?.profile, first)
        }
    }

    func testOnlyOwnerCanManageAndGuestAccessFollowsPermissions() throws {
        try withCredentials { store, _, key in
            try store.create(first, pin: "762405", ownerKey: key)
            AppSettings.shared.isVIP = false
            XCTAssertThrowsError(try store.create(second, pin: "914620", ownerKey: key))
            XCTAssertNotNil(try store.unlock(pin: "762405"))
            let manager = GuestModeManager.shared
            manager.startGuestSession(first)
            XCTAssertFalse(manager.isOwnerMode)
            XCTAssertTrue(manager.hasLibraryAccess)
            XCTAssertFalse(manager.canImport)
            XCTAssertTrue(manager.canShare)
            XCTAssertThrowsError(try store.profiles())
            XCTAssertThrowsError(try store.key(for: first.id, ownerKey: key))
            XCTAssertThrowsError(try store.remove(first.id, ownerKey: key))
            manager.startGuestSession(second)
            XCTAssertTrue(manager.canImport)
            XCTAssertFalse(manager.canShare)
            manager.setAuthenticationMode(.guest)
            XCTAssertFalse(manager.hasLibraryAccess)
            XCTAssertNil(manager.profile)
            manager.reset()
            XCTAssertFalse(manager.hasLibraryAccess)
        }
    }

    func testCalculatorAndLoginShareAttemptBudgetAndResolveActivePIN() throws {
        try withCredentials { store, keychain, key in
            try store.create(first, pin: "082314", ownerKey: key)
            let calculator = CalculatorViewModel(keychainService: keychain)
            @MainActor func enter(_ candidate: String) {
                for digit in candidate.compactMap(\.wholeNumberValue) { calculator.numberPressed(digit) }
                calculator.equalsPressed()
            }
            enter("082314")
            XCTAssertTrue(calculator.shouldUnlock)
            for _ in 0..<4 { enter("293572") }
            XCTAssertFalse(calculator.shouldUnlock)
            XCTAssertThrowsError(try store.authenticate("not-a-password"))
            XCTAssertThrowsError(try store.authenticate(owner))
            enter("082314")
            XCTAssertFalse(calculator.shouldUnlock)
        }
    }
}
