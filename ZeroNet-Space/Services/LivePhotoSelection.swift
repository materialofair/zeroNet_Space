import AVFoundation
import Foundation
import ImageIO

/// Only invoked for the explicit "Live Photo from Files" action. The regular
/// Files workflow never merges two items based on a filename or selection order.
nonisolated struct LivePhotoSelection: Sendable {
    let still: URL
    let motion: URL

    enum Problem: LocalizedError {
        case choosePair, mismatch
        var errorDescription: String? {
            self == .choosePair ? String(localized: "pair.prompt") : String(localized: "pair.mismatch")
        }
    }

    init(_ selection: [URL]) throws {
        guard selection.count == 2, selection.allSatisfy({ $0.isFileURL && !$0.hasDirectoryPath }),
              let still = selection.first(where: { ["jpg", "jpeg", "heic", "heif"].contains($0.pathExtension.lowercased()) }),
              let motion = selection.first(where: { $0.pathExtension.lowercased() == "mov" })
        else { throw Problem.choosePair }
        self.still = still
        self.motion = motion
    }

    /// Work only on protected local copies. A File Provider can change or evict
    /// the original after returning its URL. Never use a provider filename as a path.
    func stage(in folder: URL) throws -> LivePhotoPair {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.complete])
        let image = folder.appendingPathComponent("Still").appendingPathExtension(still.pathExtension.lowercased())
        let movie = folder.appendingPathComponent("Motion.mov")
        try copy(still, to: image, limit: LivePhotoPair.maximumStill)
        try copy(motion, to: movie, limit: LivePhotoPair.maximumMotion)
        return try LivePhotoPair(still: image, movie: movie)
    }

    private func copy(_ file: URL, to local: URL, limit: Int) throws {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &error) { input in
            result = Result {
                try Task.checkCancellation()
                let size = try LivePhotoPair.fileSize(input)
                guard size <= limit else { throw LivePhotoPair.Problem.tooLarge }
                try BackupStorage.requireSpace(Int64(size), at: local.deletingLastPathComponent())
                _ = try FolderDirectory.transfer(from: input, to: local, size: Int64(size))
            }
        }
        if let error { throw error }
        guard let result else { throw Problem.choosePair }
        try result.get()
    }

    /// Original Apple resources have the same content identifier in the image's
    /// maker dictionary and in QuickTime metadata. Fail closed for edited, plain,
    /// or unrelated files. A matching identifier is not proof of authorship.
    static func verify(_ pair: LivePhotoPair) async throws {
        let id = try await vaultWork { () -> UUID in
            guard let source = CGImageSourceCreateWithURL(pair.still as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let apple = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
                  let raw = apple["17"] as? String, let uuid = UUID(uuidString: raw)
            else { throw Problem.mismatch }
            return uuid
        }
        let asset = AVURLAsset(url: pair.movie)
        let metadata = try await asset.loadMetadata(for: .quickTimeMetadata)
        try Task.checkCancellation()
        let identifiers = metadata.filter { $0.identifier == .quickTimeMetadataContentIdentifier }
        guard identifiers.count == 1, let value = try await identifiers[0].load(.stringValue),
              UUID(uuidString: value) == id else { throw Problem.mismatch }
    }
}

extension MediaImportService {
    func importLiveFiles(_ selection: LivePhotoSelection, password: String) async throws -> MediaItem {
        guard !password.isEmpty, !GuestModeManager.shared.isGuestMode || GuestModeManager.shared.canImport
        else { throw ImportError.permissionDenied }
        let directory = Self.importSession.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pair = try await vaultWork { try selection.stage(in: directory) }
        try await LivePhotoSelection.verify(pair)
        try Task.checkCancellation()
        return try await importLivePair(still: pair.still, movie: pair.movie, suggested: selection.still.lastPathComponent,
                                        password: password)
    }
}
