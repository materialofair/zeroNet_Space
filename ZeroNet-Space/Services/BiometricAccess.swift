import Foundation
import LocalAuthentication
import Security

@MainActor
protocol BiometricStore: AnyObject {
    func enroll(_ value: Data) async throws
    func read() async throws -> Data
    func revoke() throws
    func cancel()
}

/// A successful policy evaluation alone cannot unlock the vault. The system
/// must also release the device-only credential under the current enrollment.
@MainActor
final class SystemBiometricStore: BiometricStore {
    private let service: String
    private var operation: LAContext?

    init(service: String) { self.service = service + ".biometry.v1" }

    private nonisolated static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: "owner",
         kSecAttrService as String: service,
         kSecAttrSynchronizable as String: false]
    }

    private func authenticate() async throws -> LAContext {
        guard operation == nil else { throw CancellationError() }
        let context = LAContext()
        operation = context
        context.localizedFallbackTitle = ""
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            throw error ?? KeychainError.invalidData as NSError
        }
        let approved = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                        localizedReason: String(localized: "bio.reason"))
        try Task.checkCancellation()
        guard approved, operation === context else { throw CancellationError() }
        context.interactionNotAllowed = true
        return context
    }

    func enroll(_ value: Data) async throws {
        defer { cancel() }
        let context = try await authenticate()
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                          .biometryCurrentSet, nil) else { throw KeychainError.invalidData }
        try revoke()
        var query = Self.query(service)
        query[kSecAttrAccessControl as String] = access
        query[kSecUseAuthenticationContext as String] = context
        query[kSecValueData as String] = value
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    func read() async throws -> Data {
        defer { cancel() }
        let context = try await authenticate()
        // The asynchronous prompt has finished. Keep LAContext isolated and
        // forbid a second, interactive keychain prompt or passcode fallback.
        var query = Self.query(service)
        query[kSecUseAuthenticationContext as String] = context
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status == errSecItemNotFound { throw KeychainError.itemNotFound }
            throw KeychainError.unexpectedStatus(status)
        }
        return data
    }

    func revoke() throws {
        let status = SecItemDelete(Self.query(service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.unexpectedStatus(status) }
    }

    func cancel() {
        operation?.invalidate()
        operation = nil
    }
}

@MainActor
final class BiometricAccess {
    private struct Ticket: Codable {
        let id: UUID
        let ownerEpoch: Data
        let key: String
    }

    private let defaults: UserDefaults
    private let marker: String
    private let store: BiometricStore
    private var request: UUID?

    init(service: String, store: BiometricStore? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.store = store ?? SystemBiometricStore(service: service)
        marker = service + ".biometricEnrollment"
    }

    var enabled: Bool { defaults.string(forKey: marker).flatMap(UUID.init(uuidString:)) != nil }

    var disguised: Bool { defaults.bool(forKey: AppConstants.UserDefaultsKeys.disguiseModeEnabled) }

    func cancel() {
        request = nil
        store.cancel()
    }

    func disable() throws {
        cancel()
        defaults.removeObject(forKey: marker)
        try store.revoke()
    }

    /// The caller has just verified the typed owner password. A change of
    /// password, logout, new session, or calculator mode revokes that proof.
    func enable(owner: OwnerLibrary, keychain: KeychainService) async throws {
        guard !disguised, !enabled, request == nil else { throw GuestCredentialError.unavailable }
        let key = try owner.key()
        let epoch = try keychain.ownerEpoch()
        let id = UUID()
        request = id
        defer { if request == id { request = nil } }
        let ticket = Ticket(id: id, ownerEpoch: epoch, key: key)
        try await store.enroll(JSONEncoder().encode(ticket))
        guard !Task.isCancelled, request == id, (try? owner.key()) == key, !disguised,
              (try? keychain.ownerEpoch()) == epoch else {
            if request == id || request == nil { try? store.revoke() }
            throw CancellationError()
        }
        defaults.set(id.uuidString, forKey: marker)
    }

    func unlock(keychain: KeychainService) async throws -> String {
        let credentials = GuestCredentials(keychain: keychain)
        try credentials.ensureLoginAllowed()
        guard !disguised, let markerID = defaults.string(forKey: marker), request == nil else {
            throw GuestCredentialError.unavailable
        }
        let id = UUID()
        request = id
        defer { if request == id { request = nil } }
        do {
            let data = try await store.read()
            try Task.checkCancellation()
            guard request == id, !disguised, defaults.string(forKey: marker) == markerID else { throw CancellationError() }
            let ticket = try JSONDecoder().decode(Ticket.self, from: data)
            guard ticket.id.uuidString == markerID, !ticket.key.isEmpty,
                  ticket.ownerEpoch == (try keychain.ownerEpoch()) else {
                try disable()
                throw GuestCredentialError.unavailable
            }
            try credentials.ensureLoginAllowed()
            return ticket.key
        } catch KeychainError.itemNotFound {
            if request == id { try disable() }
            throw GuestCredentialError.unavailable
        }
    }
}
