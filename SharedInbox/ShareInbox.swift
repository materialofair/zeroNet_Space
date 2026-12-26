import Foundation

/// The App Group contains a public receiver and immutable encrypted batches.
/// A batch is published by one directory rename after every provider completes.
nonisolated struct ShareInbox: Sendable {
    static let group = "group.com.zeronetspace.unlimited-imports.inbox"
    static let batchLimit = 10
    static let queueLimit = 100
    static let byteLimit = 1_024 * 1_024 * 1_024
    let root: URL

    struct Receiver: Equatable, Codable, Sendable {
        let activation: UUID
        let publicKey: Data
    }

    struct Entry: Identifiable, Hashable, Sendable {
        let batch: UUID
        let id: UUID
    }

    struct Batch: Sendable {
        let id: UUID
        let recipient: Receiver
        let directory: URL

        func add(file: URL, name: String, cancelled: () -> Bool) throws {
            let staged = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            guard staged.count < ShareInbox.batchLimit else { throw InboxFailure.overLimit }
            let incoming = try ShareEnvelope.size(of: file)
            guard incoming <= ShareEnvelope.maximumFile else { throw InboxFailure.overLimit }
            var remaining = ShareInbox.byteLimit - incoming
            for previous in staged {
                let used = try ShareEnvelope.size(of: previous)
                guard used <= remaining else { throw InboxFailure.full }
                remaining -= used
            }
            let id = UUID()
            let output = directory.appendingPathComponent(id.uuidString + ".sealed")
            try ShareEnvelope.seal(file, name: name, id: id, for: recipient.publicKey, to: output, isCancelled: cancelled)
        }
    }

    static func system() throws -> Self {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw InboxFailure.unavailable
        }
        return Self(root: url.appendingPathComponent("ShareInbox-v1", isDirectory: true))
    }

    private var receiverFile: URL { root.appendingPathComponent("Receiver.json") }

    /// Allow the owner to pause submissions even when the registration or
    /// the private key cannot be decoded. Never infer this from queue length.
    var hasRegistration: Bool {
        (try? confirmDirectory(root)) != nil && FileManager.default.fileExists(atPath: receiverFile.path)
    }

    private func confirmDirectory(_ directory: URL) throws {
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directory.isFileURL, values.isDirectory == true, values.isSymbolicLink == false
        else { throw InboxFailure.invalid }
    }

    static func makeDirectory(_ url: URL) throws {
        var folder = url
        if FileManager.default.fileExists(atPath: folder.path) {
            let attrs = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attrs.isDirectory == true, attrs.isSymbolicLink == false else { throw InboxFailure.invalid }
        } else {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    private func update(_ body: () throws -> Void) throws {
        try confirmDirectory(root)
        var failure: NSError?
        var outcome: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: root, options: .forMerging, error: &failure) { url in
            outcome = Result {
                try Task.checkCancellation()
                guard url.standardizedFileURL.path == root.standardizedFileURL.path else { throw InboxFailure.changed }
                try body()
            }
        }
        if let failure { throw failure }
        guard let outcome else { throw InboxFailure.unavailable }
        try outcome.get()
    }

    func receiver() throws -> Receiver? {
        guard FileManager.default.fileExists(atPath: root.path) else { return nil }
        try confirmDirectory(root)
        guard FileManager.default.fileExists(atPath: receiverFile.path) else { return nil }
        guard try ShareEnvelope.size(of: receiverFile) <= 512 else { throw InboxFailure.invalid }
        let result = try JSONDecoder().decode(Receiver.self, from: Data(contentsOf: receiverFile))
        _ = try ShareEnvelope.PublicKey(rawRepresentation: result.publicKey)
        return result
    }

    func enable(_ key: Data) throws {
        _ = try ShareEnvelope.PublicKey(rawRepresentation: key)
        try Self.makeDirectory(root)
        try update {
            let publicInfo = Receiver(activation: UUID(), publicKey: key)
            try JSONEncoder().encode(publicInfo).write(to: receiverFile, options: [.atomic, .completeFileProtection])
        }
    }

    func disable() throws {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        try update {
            if FileManager.default.fileExists(atPath: receiverFile.path) {
                let values = try receiverFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink == false else { throw InboxFailure.invalid }
                try FileManager.default.removeItem(at: receiverFile)
            }
        }
    }

    private func location(_ id: UUID, staged: Bool) -> URL {
        root.appendingPathComponent(id.uuidString + (staged ? ".partial" : ".batch"), isDirectory: true)
    }

    func begin() throws -> Batch {
        guard let recipient = try receiver() else { throw InboxFailure.disabled }
        let id = UUID()
        let directory = location(id, staged: true)
        try Self.makeDirectory(directory)
        return Batch(id: id, recipient: recipient, directory: directory)
    }

    func abandon(_ batch: Batch) {
        let staged = location(batch.id, staged: true)
        guard batch.directory == staged, (try? confirmDirectory(root)) != nil else { return }
        try? FileManager.default.removeItem(at: staged)
    }

    /// A provider or extension can be killed during a write. Only unfinished
    /// batches age out. Published items stay until accepted or explicitly discarded.
    func removeAbandoned(now: Date = Date()) throws {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        try update {
            let files = FileManager.default
            for url in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where url.pathExtension == "partial" {
                guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                      location(id, staged: true).path == url.path, (try? confirmDirectory(url)) != nil,
                      let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      now.timeIntervalSince(modified) > 86_400 else { continue }
                try files.removeItem(at: url)
            }
        }
    }

    func publish(_ batch: Batch, expected: Int) throws {
        guard (1...Self.batchLimit).contains(expected), batch.directory == location(batch.id, staged: true)
        else { throw InboxFailure.overLimit }
        try update {
            guard try receiver() == batch.recipient else { throw InboxFailure.changed }
            let staged = try files(in: batch.directory)
            guard staged.count == expected else { throw InboxFailure.changed }
            let active = try entries()
            guard active.count + expected <= Self.queueLimit else { throw InboxFailure.full }
            var bytes = 0
            for file in try active.map({ try self.url(for: $0) }) + staged {
                let count = try ShareEnvelope.size(of: file)
                guard count <= Self.byteLimit - bytes else { throw InboxFailure.full }
                bytes += count
            }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: batch.directory, to: location(batch.id, staged: false))
        }
    }

    private func files(in directory: URL) throws -> [URL] {
        try confirmDirectory(directory)
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sealed" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
    }

    func entries() throws -> [Entry] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        try confirmDirectory(root)
        var result = [Entry]()
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        where url.pathExtension == "batch" {
            guard let batch = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  location(batch, staged: false).path == url.path else { continue }
            for file in try files(in: url) {
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                      result.count < Self.queueLimit else { throw InboxFailure.invalid }
                result.append(Entry(batch: batch, id: id))
            }
        }
        guard Set(result.map(\.id)).count == result.count else { throw InboxFailure.invalid }
        return result
    }

    func url(for entry: Entry) throws -> URL {
        try confirmDirectory(root)
        let folder = location(entry.batch, staged: false)
        try confirmDirectory(folder)
        return folder.appendingPathComponent(entry.id.uuidString + ".sealed")
    }

    func remove(_ entry: Entry) throws {
        try update {
            let url = try url(for: entry)
            let file = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard file.isRegularFile == true, file.isSymbolicLink == false else { throw InboxFailure.invalid }
            try FileManager.default.removeItem(at: url)
            let folder = url.deletingLastPathComponent()
            if try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty {
                try FileManager.default.removeItem(at: folder)
            }
        }
    }
}
