import Foundation

/// Owned by the preview or export sheet. Handing a file to the system is a
/// separate user action from viewing the encrypted table of contents.
struct RetrievedOriginals: Identifiable {
    fileprivate let workspace: URL
    let directory: URL
    let urls: [URL]
    var id: URL { directory }

    // Files can reject an entire multi-file export if one name already
    // exists. Hand it one new folder, keeping every filename intact inside.
    var exportURL: URL { urls.count == 1 ? urls[0] : directory }

    func discard() { ExportService.discardDirectory(workspace) }
}

extension OwnerLibrary {
    /// Never touches SwiftData or spends quota. All frames, including the
    /// unselected ones, are authenticated again before exposing any URL.
    func retrieveBackup(_ url: URL, password: String, preview: VerifiedBackup, selected: Set<UUID>,
                        progress: Progress = { _ in }) async throws -> RetrievedOriginals {
        _ = try key()
        let entries = preview.manifest.entries
        let chosen = entries.filter { selected.contains($0.id) }
        guard !chosen.isEmpty, chosen.count == selected.count else { throw BackupProblem.changed }
        let needed = chosen.reduce(Int64(0)) { $0 + (preview.diarySizes[$1.id] ?? $1.size) }
        let scratch = chosen.filter(\.isLivePhoto).map(\.size).max() ?? 0
        try BackupStorage.requireSpace(needed + scratch, at: .temporaryDirectory)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let workspace = ExportService.reserveDirectory()
        let directory = workspace.appendingPathComponent("Originals-\(workspace.lastPathComponent.suffix(12))",
                                                        isDirectory: true)
        var keep = false
        defer { if !keep { ExportService.discardDirectory(workspace) } }

        do {
            let reader = try await vaultWork {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.protectionKey: FileProtectionType.complete])
                return try BackupReader(url: url, password: password)
            }
            guard reader.manifest == preview.manifest else { throw BackupProblem.changed }
            let files = OriginalWriter(directory: directory)
            for (index, entry) in entries.enumerated() {
                progress(.init(phase: .checking, completed: index, total: entries.count))
                _ = try key()
                let take = selected.contains(entry.id)
                if entry.isDiary {
                    let document = try await reader.readDocument(entry)
                    if take { try await files.write(document) }
                } else {
                    let destination = take ? try await files.reserve(entry.isLivePhoto ? UUID().uuidString : entry.filename) : nil
                    _ = try await reader.readMedia(entry, destination: nil, key: nil, original: destination)
                    if entry.isLivePhoto, let destination {
                        try await files.expandPair(destination, named: entry.name)
                    }
                }
            }
            let verified = try await reader.finish()
            guard verified.fingerprint == preview.fingerprint else { throw BackupProblem.changed }
            let urls = await files.urls
            guard !urls.isEmpty else { throw BackupProblem.unavailable }
            progress(.init(phase: .checking, completed: entries.count, total: entries.count))
            _ = try key()
            keep = true
            return RetrievedOriginals(workspace: workspace, directory: directory, urls: urls)
        } catch {
            _ = try key()
            if let failure = error as? BackupProblem { throw failure }
            if (error as NSError).code == NSFileWriteOutOfSpaceError { throw BackupProblem.noSpace }
            throw BackupProblem.invalid
        }
    }
}

/// Keep disk operations off the main actor and resolve display name collisions
/// across both original attachments and media without following archive paths.
private actor OriginalWriter {
    let directory: URL
    private var used = ExportService.Names()
    private(set) var urls = [URL]()

    init(directory: URL) { self.directory = directory }

    func reserve(_ name: String) throws -> URL {
        try Task.checkCancellation()
        let url = try ExportService.destination(named: name, in: directory, used: &used)
        urls.append(url)
        return url
    }

    func expandPair(_ url: URL, named name: String) throws {
        guard urls.last == url else { throw BackupProblem.changed }
        let resources = try LivePhotoPair.extract(url, named: name, in: directory, used: &used)
        try FileManager.default.removeItem(at: url)
        urls.removeLast()
        urls.append(contentsOf: [resources.photo, resources.movie])
    }

    func write(_ document: DiaryDocument) throws {
        let name = String(document.title.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        let base = name.isEmpty ? String(localized: "secretNote.defaultTitle") : name
        let text = [document.title, document.plainText].filter { !$0.isEmpty }.joined(separator: "\n\n")
        if !text.isEmpty || document.photoCount == 0 {
            try Data(text.utf8).write(to: reserve(base + ".txt"), options: [.withoutOverwriting, .completeFileProtection])
        }
        for (index, photo) in document.runs.compactMap(\.photo).enumerated() {
            let target = try reserve(base + String(format: "-%02d.jpg", index + 1))
            try photo.jpeg.write(to: target, options: [.withoutOverwriting, .completeFileProtection])
        }
    }
}
