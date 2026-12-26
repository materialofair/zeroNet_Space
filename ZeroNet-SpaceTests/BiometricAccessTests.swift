import Foundation
import XCTest
@testable import ZeroNet_Space

@MainActor
final class BiometricAccessTests: XCTestCase {
    private final class Device: BiometricStore {
        var blob: Data?
        var reads = 0
        var hook: (() -> Void)?
        func enroll(_ value: Data) async throws { blob = value; hook?() }
        func read() async throws -> Data {
            reads += 1
            guard let blob else { throw KeychainError.itemNotFound }
            hook?()
            return blob
        }
        func cancel() {}
        func revoke() { blob = nil }
    }

    private func withStore(_ test: (RecoveryFixture, BiometricAccess, Device, KeychainService, UserDefaults) async throws -> Void) async throws {
        let service = "bio-unit-" + UUID().uuidString
        let device = Device()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: service))
        let keychain = KeychainService(service: service)
        let access = BiometricAccess(service: service, store: device, defaults: defaults)
        let owner = try RecoveryFixture()
        defer {
            owner.clean()
            keychain.clearAllKeychainData()
            defaults.removePersistentDomain(forName: service)
        }
        try keychain.savePassword(owner.password)
        try await test(owner, access, device, keychain, defaults)
    }

    func testOptInDoesNotUseDefaultsForSecretsAndDisableRevokesAccess() async throws {
        try await withStore { owner, access, device, keychain, defaults in
            XCTAssertFalse(access.enabled)
            do { _ = try await access.unlock(keychain: keychain); XCTFail() } catch {}
            XCTAssertEqual(device.reads, 0)
            try await access.enable(owner: owner.library, keychain: keychain)
            XCTAssertTrue(access.enabled)
            XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { ($0 as? String) == owner.password })
            let key = try await access.unlock(keychain: keychain)
            XCTAssertEqual(key, owner.password)
            try access.disable()
            XCTAssertNil(device.blob)
            XCTAssertFalse(access.enabled)
            do { _ = try await access.unlock(keychain: keychain); XCTFail() } catch {}
            XCTAssertEqual(device.reads, 1)
        }
    }

    func testResetOrChangedEnrollmentCannotUnlockOldVault() async throws {
        try await withStore { owner, access, device, keychain, _ in
            try await access.enable(owner: owner.library, keychain: keychain)
            device.blob = nil
            do { _ = try await access.unlock(keychain: keychain); XCTFail() } catch {}
            XCTAssertFalse(access.enabled)
            try await access.enable(owner: owner.library, keychain: keychain)
            try keychain.changePassword(oldPassword: owner.password, newPassword: UUID().uuidString)
            // The simulated second reference still has a ticket. The epoch
            // check must reject it even when cleanup was interrupted.
            do { _ = try await access.unlock(keychain: keychain); XCTFail() } catch {}
            XCTAssertFalse(access.enabled)
        }
    }

    func testCalculatorDoesNotPresentDeviceAuthenticationAndCancelledResultStaysLocked() async throws {
        try await withStore { owner, access, device, keychain, defaults in
            try await access.enable(owner: owner.library, keychain: keychain)
            defaults.set(true, forKey: AppConstants.UserDefaultsKeys.disguiseModeEnabled)
            do { _ = try await access.unlock(keychain: keychain); XCTFail() } catch {}
            XCTAssertEqual(device.reads, 0)
            defaults.set(false, forKey: AppConstants.UserDefaultsKeys.disguiseModeEnabled)
            device.hook = { access.cancel() }
            do { _ = try await access.unlock(keychain: keychain); XCTFail() } catch is CancellationError {}
            device.hook = nil
            XCTAssertEqual(device.reads, 1)
            XCTAssertTrue(access.enabled)
        }
    }

    func testLockDuringEnableDiscardsTicket() async throws {
        try await withStore { owner, access, device, keychain, _ in
            device.hook = { owner.unlocked = false }
            do { try await access.enable(owner: owner.library, keychain: keychain); XCTFail() } catch {}
            XCTAssertFalse(access.enabled)
            XCTAssertNil(device.blob)
        }
    }

    func testPersistedLockoutIsCheckedBeforeAndAfterTheSystemPrompt() async throws {
        try await withStore { owner, access, device, keychain, _ in
            let credentials = GuestCredentials(keychain: keychain)
            try await access.enable(owner: owner.library, keychain: keychain)
            device.hook = {
                for _ in 0..<5 { _ = try? credentials.authenticate(UUID().uuidString, ownerOnly: true) }
            }
            for _ in 0..<2 {
                do { _ = try await access.unlock(keychain: keychain); XCTFail() }
                catch let failure as GuestCredentials.LoginFailure { XCTAssertNotNil(failure.until) }
            }
            XCTAssertEqual(device.reads, 1)
        }
    }
}
