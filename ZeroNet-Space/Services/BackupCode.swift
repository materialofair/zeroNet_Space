import Foundation

/// An optional, generated password for a normal SPBK archive. Only the digits
/// are used. A code never wraps, replaces or authorizes the vault login.
nonisolated struct BackupCode {
    static let length = 36
    let digits: String

    init() {
        var random = SystemRandomNumberGenerator()
        digits = String((0..<Self.length).map { _ in
            Character(String(Int.random(in: 0...9, using: &random)))
        })
    }

    /// Only the dedicated code form accepts grouped input. The ordinary
    /// password field must keep the user's original UTF-8 bytes intact.
    init?(entry: String) {
        guard entry.utf8.count <= 96 else { return nil }
        let value = entry.filter { !$0.isWhitespace && $0 != "-" }
        guard value.utf8.count == Self.length,
              value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        digits = value
    }

    var groups: [String] {
        stride(from: 0, to: Self.length, by: 6).map { String(digits.dropFirst($0).prefix(6)) }
    }

    func accepts(_ entry: String) -> Bool {
        guard let code = Self(entry: entry) else { return false }
        return digits.utf8.elementsEqual(code.digits.utf8)
    }
}
