import CryptoKit
import Foundation

nonisolated struct GuestProfile: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var name: String
    var enabled: Bool
    var allowImport: Bool
    var allowShare: Bool
}

nonisolated enum GuestCredentialError: LocalizedError {
    case duplicatePIN
    case duplicateName
    case invalidName
    case unavailable
    case invalidPIN(String)

    var errorDescription: String? {
        switch self {
        case .duplicatePIN: String(localized: "guestSpace.error.duplicatePIN")
        case .duplicateName: String(localized: "spaces.duplicateName")
        case .invalidName: String(localized: "guestSpace.error.invalidName")
        case .unavailable: String(localized: "guestSpace.error.unavailable")
        case .invalidPIN(let message): message
        }
    }
}

/// A space has exactly one random content key. Replacing its PIN only rewraps that key.
/// The catalog remains in the device-only Keychain. No PIN verifier is persisted separately.
@MainActor
final class GuestCredentials {
    static let shared = GuestCredentials(keychain: .shared)

    private struct Entry: Codable {
        var profile: GuestProfile
        var pinBox: Data
        let ownerBox: Data
    }

    private struct Catalog: Codable {
        var salt: Data
        var entries: [Entry]
    }

    private let keychain: KeychainService

    init(keychain: KeychainService) {
        self.keychain = keychain
    }

    private func randomData() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    private func read() throws -> Catalog {
        guard let data = try keychain.guestCatalog() else { return Catalog(salt: randomData(), entries: []) }
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        guard catalog.salt.count == 32,
              Set(catalog.entries.map(\.profile.id)).count == catalog.entries.count else {
            throw GuestCredentialError.unavailable
        }
        return catalog
    }

    private func write(_ catalog: Catalog) throws {
        try keychain.replaceGuestCatalog(JSONEncoder().encode(catalog))
    }

    private func checked(_ profile: GuestProfile, in catalog: Catalog) throws -> GuestProfile {
        func normalized(_ name: String) -> String {
            name.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                         locale: Locale(identifier: "en_US_POSIX"))
        }
        var result = profile
        result.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(result.name.count) else { throw GuestCredentialError.invalidName }
        let name = normalized(result.name)
        guard !catalog.entries.contains(where: {
            $0.profile.id != result.id && normalized($0.profile.name) == name
        }) else { throw GuestCredentialError.duplicateName }
        return result
    }

    private func checkOwner(_ key: String) throws {
        guard GuestModeManager.shared.authenticatesOwnerKey(key) else {
            throw GuestCredentialError.unavailable
        }
    }

    func profiles() throws -> [GuestProfile] {
        guard GuestModeManager.shared.isOwnerMode else { throw GuestCredentialError.unavailable }
        return try read().entries.map(\.profile)
    }

    func validateAvailablePIN(_ pin: String, ownerKey: String) throws {
        try checkOwner(ownerKey)
        _ = try checkedPIN(pin, in: read())
    }

    func create(_ profile: GuestProfile, pin: String, ownerKey: String) throws {
        try checkOwner(ownerKey)
        var catalog = try read()
        guard AppSettings.shared.isVIP, !catalog.entries.contains(where: { $0.profile.id == profile.id }) else {
            throw GuestCredentialError.unavailable
        }
        let profile = try checked(profile, in: catalog)
        let key = randomData()
        let pinKey = try checkedPIN(pin, in: catalog)
        let owner = try EncryptionService.shared.deriveKey(from: ownerKey, salt: catalog.salt)
        catalog.entries.append(Entry(
            profile: profile,
            pinBox: try seal(key, id: profile.id, using: pinKey, role: "guest"),
            ownerBox: try seal(key, id: profile.id, using: owner, role: "owner")
        ))
        try write(catalog)
    }

    func update(_ profile: GuestProfile, pin: String?, ownerKey: String) throws {
        try checkOwner(ownerKey)
        var catalog = try read()
        guard let i = catalog.entries.firstIndex(where: { $0.profile.id == profile.id }) else {
            throw GuestCredentialError.unavailable
        }
        let old = catalog.entries[i].profile
        if !AppSettings.shared.isVIP {
            guard !profile.enabled || old.enabled,
                  !profile.allowImport || old.allowImport,
                  !profile.allowShare || old.allowShare else { throw GuestCredentialError.unavailable }
        }
        let checkedProfile = try checked(profile, in: catalog)
        catalog.entries[i].profile = checkedProfile
        if let pin {
            let key = try unwrapForOwner(catalog.entries[i], ownerKey: ownerKey, salt: catalog.salt)
            let pinKey = try checkedPIN(pin, in: catalog)
            catalog.entries[i].pinBox = try seal(key, id: profile.id, using: pinKey, role: "guest")
        }
        try write(catalog)
    }

    func remove(_ id: UUID, ownerKey: String) throws {
        try checkOwner(ownerKey)
        var catalog = try read()
        guard let i = catalog.entries.firstIndex(where: { $0.profile.id == id }) else {
            throw GuestCredentialError.unavailable
        }
        catalog.entries.remove(at: i)
        try write(catalog)
    }

    func key(for id: UUID, ownerKey: String) throws -> String {
        try checkOwner(ownerKey)
        let catalog = try read()
        guard let entry = catalog.entries.first(where: { $0.profile.id == id }) else {
            throw GuestCredentialError.unavailable
        }
        return try unwrapForOwner(entry, ownerKey: ownerKey, salt: catalog.salt).base64EncodedString()
    }

    private func unwrapForOwner(_ entry: Entry, ownerKey: String, salt: Data) throws -> Data {
        let wrappingKey = try EncryptionService.shared.deriveKey(from: ownerKey, salt: salt)
        return try open(entry.ownerBox, id: entry.profile.id, using: wrappingKey, role: "owner")
    }

    private func seal(_ data: Data, id: UUID, using key: SymmetricKey, role: String) throws -> Data {
        let box = try AES.GCM.seal(data, using: key, authenticating: Data((role + id.uuidString).utf8))
        guard let combined = box.combined else { throw GuestCredentialError.unavailable }
        return combined
    }

    private func open(_ data: Data, id: UUID, using key: SymmetricKey, role: String) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: data)
        let result = try AES.GCM.open(box, using: key, authenticating: Data((role + id.uuidString).utf8))
        guard result.count == 32 else { throw GuestCredentialError.unavailable }
        return result
    }

    private func checkedPIN(_ pin: String, in catalog: Catalog) throws -> SymmetricKey {
        let validation = KeychainService.validateGuestPassword(pin)
        guard validation.isValid, pin.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw GuestCredentialError.invalidPIN(validation.message ?? String(localized: "guestPassword.error.numeric"))
        }
        let key = try EncryptionService.shared.deriveKey(from: pin, salt: catalog.salt)
        // Older libraries retain the first password as their data key after a login password change.
        guard !GuestModeManager.shared.authenticatesOwnerKey(pin),
              !keychain.verifyPassword(pin), !keychain.verifyGuestPassword(pin),
              try match(key, in: catalog) == nil else { throw GuestCredentialError.duplicatePIN }
        return key
    }

    /// One PBKDF2 derivation per login regardless of the number of profiles. Disabled
    /// spaces are included for uniqueness checks but cannot grant a session.
    private func match(_ pinKey: SymmetricKey, in catalog: Catalog) throws -> (GuestProfile, Data)? {
        var result: (GuestProfile, Data)?
        for entry in catalog.entries {
            do {
                let key = try open(entry.pinBox, id: entry.profile.id, using: pinKey, role: "guest")
                guard result == nil else { throw GuestCredentialError.unavailable }
                result = (entry.profile, key)
            } catch CryptoKitError.authenticationFailure {
                continue
            }
        }
        return result
    }

    private func candidate(pin: String) throws -> (GuestProfile, Data)? {
        guard (6...8).contains(pin.utf8.count), pin.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let catalog = try read()
        guard !catalog.entries.isEmpty else { return nil }
        return try match(EncryptionService.shared.deriveKey(from: pin, salt: catalog.salt), in: catalog)
    }

    func contains(pin: String) throws -> Bool {
        try candidate(pin: pin) != nil
    }

    func unlock(pin: String) throws -> (profile: GuestProfile, key: String)? {
        guard let (profile, key) = try candidate(pin: pin), profile.enabled else { return nil }
        return (profile, key.base64EncodedString())
    }
}

// MARK: - Shared login and owner reauthentication

extension GuestCredentials {
    enum Login {
        case owner(String)
        case guest(GuestProfile, String)
        case legacyGuest
    }

    struct LoginFailure: LocalizedError, Sendable {
        let count: Int
        let until: Date?

        var errorDescription: String? {
            guard let until else {
                return String(format: String(localized: "auth.error.remainingAttempts"), 5 - count)
            }
            let seconds = max(1, Int(ceil(until.timeIntervalSinceNow)))
            if seconds >= 60 {
                return String(format: String(localized: "auth.error.tooManyAttemptsMinutes"), seconds / 60, seconds % 60)
            }
            return String(format: String(localized: "auth.error.tooManyAttemptsSeconds"), seconds)
        }
    }

    private struct Attempts: Codable {
        var count: Int
        let expires: Date
    }

    /// All login screens and owner confirmation share one persisted attempt budget.
    /// Authenticating with a guest PIN must not reset the owner's failed attempts.
    @discardableResult
    func ensureLoginAllowed() throws -> Int {
        let stored = try keychain.loginFailures().map { try JSONDecoder().decode(Attempts.self, from: $0) }
        let count = stored.flatMap { $0.expires > Date() ? $0.count : nil } ?? 0
        guard count < 5 else { throw LoginFailure(count: count, until: stored?.expires) }
        return count
    }

    func authenticate(_ input: String, ownerOnly: Bool = false) throws -> Login {
        let count = try ensureLoginAllowed()

        if keychain.verifyPassword(input) {
            let key = try keychain.retrieveDataPassword(using: input)
            if count > 0 { try keychain.replaceLoginFailures(nil) }
            return .owner(key)
        }
        if !ownerOnly {
            if keychain.isGuestPasswordSet(), keychain.verifyGuestPassword(input) { return .legacyGuest }
            if let found = try unlock(pin: input) { return .guest(found.profile, found.key) }
        }
        let next = Attempts(count: count + 1, expires: Date().addingTimeInterval(300))
        try keychain.replaceLoginFailures(JSONEncoder().encode(next))
        throw LoginFailure(count: next.count, until: next.count >= 5 ? next.expires : nil)
    }
}
