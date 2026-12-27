import CryptoKit
import Foundation

nonisolated enum InboxFailure: LocalizedError {
    case unavailable, disabled, unsupported, overLimit, full, invalid, changed
    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "inbox.unavailable")
        case .disabled: String(localized: "inbox.disabled")
        case .unsupported: String(localized: "inbox.unsupported")
        case .overLimit: String(localized: "inbox.limit")
        case .full: String(localized: "inbox.full")
        case .invalid: String(localized: "inbox.invalid")
        case .changed: String(localized: "inbox.changed")
        }
    }
}

/// One independent HPKE context per incoming file. The extension knows the
/// receiver's public key only. Metadata is the first encrypted message.
/// Subsequent, ordered messages cover precisely the size declared there.
nonisolated enum ShareEnvelope {
    typealias PrivateKey = Curve25519.KeyAgreement.PrivateKey
    typealias PublicKey = Curve25519.KeyAgreement.PublicKey
    static let maximumFile = 500 * 1_024 * 1_024
    private static let blockSize = 512 * 1_024
    private static let metadataLimit = 4_096
    private static let magic = Data("SPIN1\n".utf8)
    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private static let tagSize = 16

    struct Receipt: Equatable, Codable, Identifiable, Sendable {
        let id: UUID
        let name: String
        let bytes: Int
        let sent: Date

        func validate(_ expectedID: UUID) throws {
            guard expectedID == id, bytes > 0, bytes <= ShareEnvelope.maximumFile,
                  sent.timeIntervalSinceReferenceDate.isFinite,
                  !name.isEmpty, name.utf8.count <= 245, !name.hasPrefix("."),
                  name == name.trimmingCharacters(in: .whitespacesAndNewlines),
                  name.rangeOfCharacter(from: .controlCharacters) == nil,
                  name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:")) == nil,
                  name.rangeOfCharacter(from: .illegalCharacters) == nil
            else { throw InboxFailure.invalid }
        }
    }

    private static func info(_ id: UUID) -> Data { Data("SealedPocket/inbox/1/\(id.uuidString)".utf8) }

    static func size(of file: URL) throws -> Int {
        var url = file
        url.removeAllCachedResourceValues()
        guard url.isFileURL else { throw InboxFailure.unsupported }
        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink == false, let size = attrs.fileSize, size > 0
        else { throw InboxFailure.unsupported }
        return size
    }

    private static func read(_ count: Int, from handle: FileHandle) throws -> Data {
        guard count > 0, count <= blockSize + tagSize else { throw InboxFailure.invalid }
        var data = Data()
        while data.count < count {
            guard let part = try handle.read(upToCount: count - data.count), !part.isEmpty else {
                throw InboxFailure.invalid
            }
            data.append(part)
        }
        return data
    }

    private static func output(_ url: URL, body: (FileHandle) throws -> Void) throws {
        try Data().write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try body(handle)
            try handle.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func seal(_ source: URL, name: String, id: UUID, for recipient: Data, to url: URL,
                     isCancelled: () -> Bool) throws {
        let length = try size(of: source)
        guard length <= maximumFile else { throw InboxFailure.overLimit }
        let receipt = Receipt(id: id, name: name, bytes: length, sent: Date())
        try receipt.validate(id)
        let publicKey = try PublicKey(rawRepresentation: recipient)
        var sender = try HPKE.Sender(recipientKey: publicKey, ciphersuite: suite, info: info(id))
        let metadata = try sender.seal(JSONEncoder().encode(receipt))
        guard metadata.count <= metadataLimit, sender.encapsulatedKey.count == 32 else { throw InboxFailure.invalid }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try output(url) { file in
            try file.write(contentsOf: magic)
            try file.write(contentsOf: sender.encapsulatedKey)
            try file.write(contentsOf: withUnsafeBytes(of: UInt32(metadata.count).bigEndian) { Data($0) })
            try file.write(contentsOf: metadata)
            var left = length
            while left > 0 {
                guard !isCancelled(), !Task.isCancelled else { throw CancellationError() }
                let count = min(blockSize, left)
                try autoreleasepool {
                    try file.write(contentsOf: sender.seal(read(count, from: input)))
                }
                left -= count
            }
            guard try input.read(upToCount: 1)?.isEmpty != false else { throw InboxFailure.changed }
        }
    }

    /// A listing authenticates only the receipt. Opening authenticates every
    /// message and verifies the end of the file before returning a local URL.
    static func open(_ url: URL, id: UUID, key: PrivateKey, into directory: URL? = nil,
                     expected: Receipt? = nil) throws -> Receipt {
        try Task.checkCancellation()
        let length = try size(of: url)
        guard length <= maximumFile + 64 * 1_024 else { throw InboxFailure.invalid }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard try read(magic.count, from: input) == magic else { throw InboxFailure.invalid }
        let encapsulated = try read(32, from: input)
        var receiver = try HPKE.Recipient(privateKey: key, ciphersuite: suite, info: info(id),
                                          encapsulatedKey: encapsulated)
        let count = try read(4, from: input).reduce(0) { $0 << 8 | Int($1) }
        guard count > tagSize, count <= metadataLimit else { throw InboxFailure.invalid }
        let receipt = try JSONDecoder().decode(Receipt.self, from: receiver.open(read(count, from: input)))
        try receipt.validate(id)
        let blocks = (receipt.bytes + blockSize - 1) / blockSize
        guard magic.count + 36 + count + receipt.bytes + tagSize * blocks == length else { throw InboxFailure.invalid }
        if let expected, receipt != expected { throw InboxFailure.changed }
        guard let directory else { return receipt }
        let destination = directory.appendingPathComponent(receipt.name, isDirectory: false)
        guard destination.standardizedFileURL.deletingLastPathComponent().path == directory.standardizedFileURL.path
        else { throw InboxFailure.invalid }
        try output(destination) { file in
            var left = receipt.bytes
            while left > 0 {
                try Task.checkCancellation()
                let count = min(blockSize, left)
                try autoreleasepool {
                    let data = try receiver.open(read(count + tagSize, from: input))
                    guard data.count == count else { throw InboxFailure.invalid }
                    try file.write(contentsOf: data)
                }
                left -= count
            }
            guard try input.read(upToCount: 1)?.isEmpty != false else { throw InboxFailure.changed }
        }
        return receipt
    }
}
