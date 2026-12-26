//
//  MediaImportService.swift
//  ZeroNet-Space
//
//  媒体导入服务
//  处理照片、视频、文件的导入、加密和保存
//

import AVFoundation
import Foundation
import ImageIO
import PDFKit
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 导入错误
nonisolated enum ImportError: LocalizedError {
    case originalUnavailable
    case emptyFile
    case invalidPDF
    case loadFailed  // 加载失败
    case unsupportedType  // 不支持的类型
    case encryptionFailed  // 加密失败
    case saveFailed  // 保存失败
    case cancelled  // 用户取消
    case permissionDenied  // 权限被拒绝

    var errorDescription: String? {
        switch self {
        case .originalUnavailable:
            return String(localized: "importError.originalUnavailable")
        case .emptyFile:
            return String(localized: "importError.emptyFile")
        case .invalidPDF:
            return String(localized: "pdfReader.invalid")
        case .loadFailed:
            return String(localized: "importError.loadFailed")
        case .unsupportedType:
            return String(localized: "importError.unsupportedType")
        case .encryptionFailed:
            return String(localized: "error.encryptionFailed")
        case .saveFailed:
            return String(localized: "error.saveFailed")
        case .cancelled:
            return String(localized: "importError.cancelled")
        case .permissionDenied:
            return String(localized: "error.permissionDenied")
        }
    }
}

/// 导入进度
struct ImportProgress {
    let current: Int
    let total: Int
    let currentFileName: String

    var percentage: Double {
        guard total > 0 else { return 0 }
        return Double(current) / Double(total)
    }
}

/// 媒体导入服务
class MediaImportService {

    // MARK: - Singleton

    static var shared: MediaImportService { MediaImportService() }

    /// Commit the new ciphertext references and their folder membership together.
    @MainActor
    static func persist(_ items: [MediaItem], in context: ModelContext, folderID: UUID?,
                        authentication: AuthenticationViewModel, generation: UUID,
                        files: FileStorageService = .shared) throws {
        let paths = items.map(\.encryptedPath)
        do {
            try Task.checkCancellation()
            guard GuestWorkspace.permits(context.container), files === FileStorageService.shared,
                  authentication.canPresentSensitiveResult(generation) else { throw CancellationError() }
            try ImportQuota.check(additional: items.count, in: context)
            if let folderID {
                try VaultFolderStore(context: context).prepareImport(items, to: folderID)
            }
            for item in items { context.insert(item) }
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
        } catch {
            for path in paths { try? files.deleteFile(path: path) }
            throw error
        }
    }

    // MARK: - Services

    private let storageService = FileStorageService.shared

    // MARK: - Public Methods

    func importMedia(
        from results: [PHPickerResult],
        password: String,
        onFailure: ((Int, Error) -> Void)? = nil,
        progress: @escaping (ImportProgress) -> Void = { _ in }
    ) async throws -> [MediaItem] {
        guard storageService === FileStorageService.shared,
              !GuestModeManager.shared.isGuestMode || GuestModeManager.shared.canImport
        else { throw ImportError.permissionDenied }
        return try await importBatch(results, onFailure: onFailure, progress: progress,
                              name: { $0.itemProvider.suggestedName ?? "" }) { result in
            try await self.importOriginal(from: result.itemProvider, password: password)
        }
    }

    func importFiles(
        from urls: [URL],
        password: String,
        onFailure: ((Int, Error) -> Void)? = nil,
        progress: @escaping (ImportProgress) -> Void = { _ in }
    ) async throws -> [MediaItem] {
        guard storageService === FileStorageService.shared,
              !GuestModeManager.shared.isGuestMode || GuestModeManager.shared.canImport
        else { throw ImportError.permissionDenied }
        return try await importBatch(urls, onFailure: onFailure, progress: progress,
                              name: { $0.lastPathComponent }) { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard url.isFileURL, scoped || FileManager.default.isReadableFile(atPath: url.path) else {
                throw ImportError.permissionDenied
            }
            return try await self.importSingleFile(url: url, password: password)
        }
    }

    private func importBatch<Input>(
        _ inputs: [Input],
        onFailure: ((Int, Error) -> Void)?,
        progress: (ImportProgress) -> Void,
        name: (Input) -> String,
        load: (Input) async throws -> MediaItem
    ) async throws -> [MediaItem] {
        var items: [MediaItem] = []
        do {
            for (index, input) in inputs.enumerated() {
                try Task.checkCancellation()
                progress(ImportProgress(current: index + 1, total: inputs.count, currentFileName: name(input)))
                do {
                    items.append(try await load(input))
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    onFailure?(index, error)
                }
            }
            try Task.checkCancellation()
            return items
        } catch {
            for item in items { try? storageService.deleteFile(path: item.encryptedPath) }
            throw error
        }
    }

    // MARK: - Photo picker

    private static let importRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("SealedPocket-Import", isDirectory: true)
    static let importSession = importRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)

    static func removePreviousImportSessions() {
        let files = FileManager.default
        guard files.fileExists(atPath: importRoot.path) else { return }
        do {
            for folder in try files.contentsOfDirectory(at: importRoot, includingPropertiesForKeys: nil)
                where folder.lastPathComponent != importSession.lastPathComponent {
                try files.removeItem(at: folder)
            }
        } catch {
            NSLog("Unable to remove abandoned import session (%d)", (error as NSError).code)
        }
    }

    static func offersLivePhoto(_ provider: NSItemProvider) -> Bool {
        // PHPicker may advertise a bundle and a JPEG without declaring
        // conformance to the Live Photo UTI. Preserve both resources.
        provider.hasItemConformingToTypeIdentifier("com.apple.live-photo") ||
            provider.hasItemConformingToTypeIdentifier("com.apple.live-photo-bundle")
    }

    func importOriginal(from provider: NSItemProvider, password: String) async throws -> MediaItem {
        guard storageService === FileStorageService.shared,
              !GuestModeManager.shared.isGuestMode || GuestModeManager.shared.canImport
        else { throw ImportError.permissionDenied }
        try Task.checkCancellation()
        // Asking PHLivePhoto for its readable classes can raise an Objective-C
        // exception on some runtimes, even for an ordinary JPEG. Only invoke
        // PhotoKit for a provider that actually advertises a Live Photo.
        if Self.offersLivePhoto(provider) {
            return try await importLivePhoto(provider, password: password)
        }
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.filter {
            $0.conforms(to: .image) || $0.conforms(to: .movie) || $0.conforms(to: .video)
        }
        // The provider lists its highest-fidelity representations first.
        guard let type = types.first else {
            throw ImportError.unsupportedType
        }

        // The system removes its file as soon as the provider callback returns.
        let directory = Self.importSession.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = Progress(totalUnitCount: 1)
        let url: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let load = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    do {
                        guard !request.isCancelled else { throw CancellationError() }
                        guard let url, error == nil, url.isFileURL,
                              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                            throw ImportError.originalUnavailable
                        }
                        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
                        let files = FileManager.default
                        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: protection)
                        let copy = directory.appendingPathComponent(url.lastPathComponent)
                        try files.copyItem(at: url, to: copy)
                        try files.setAttributes(protection, ofItemAtPath: copy.path)
                        continuation.resume(returning: copy)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                request.addChild(load, withPendingUnitCount: 1)
            }
        } onCancel: { request.cancel() }

        try Task.checkCancellation()
        let name = try Self.originalName(url: url, suggested: provider.suggestedName, type: type)
        return try await importSingleFile(url: url, password: password, originalName: name,
                                          pickedType: MediaType.from(utType: type))
    }

    /// Only use the two resources PhotoKit supplies for this explicit selection.
    /// A missing motion component must never silently turn into a still import.
    private func importLivePhoto(_ provider: NSItemProvider, password: String) async throws -> MediaItem {
        let progress = Progress(totalUnitCount: 1)
        let live: PHLivePhoto = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let work = provider.loadObject(ofClass: PHLivePhoto.self) { value, error in
                    if let value = value as? PHLivePhoto, error == nil {
                        continuation.resume(returning: value)
                    } else {
                        continuation.resume(throwing: LivePhotoPair.Problem.incomplete)
                    }
                }
                progress.addChild(work, withPendingUnitCount: 1)
            }
        } onCancel: { progress.cancel() }
        try Task.checkCancellation()
        let resources = PHAssetResource.assetResources(for: live)
        func pair(_ photo: PHAssetResourceType, _ video: PHAssetResourceType) -> (PHAssetResource, PHAssetResource)? {
            guard let still = resources.first(where: { $0.type == photo }),
                  let movie = resources.first(where: { $0.type == video }) else { return nil }
            return (still, movie)
        }
        guard let (still, movie) = pair(.fullSizePhoto, .fullSizePairedVideo) ?? pair(.photo, .pairedVideo)
        else { throw LivePhotoPair.Problem.incomplete }
        let folder = Self.importSession.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("Photo")
        let motion = folder.appendingPathComponent("Motion.mov")
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let manager = PHAssetResourceManager.default()
        for (resource, url) in [(still, image), (movie, motion)] {
            try Task.checkCancellation()
            try await manager.writeData(for: resource, toFile: url, options: options)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        }
        return try await importLivePair(still: image, movie: motion,
                                        suggested: provider.suggestedName ?? still.originalFilename, password: password)
    }

    func importLivePair(still: URL, movie: URL, suggested: String?, password: String) async throws -> MediaItem {
        let files = storageService
        guard files === FileStorageService.shared,
              !GuestModeManager.shared.isGuestMode || GuestModeManager.shared.canImport
        else { throw ImportError.permissionDenied }
        try Task.checkCancellation()
        let pair = try LivePhotoPair(still: still, movie: movie)
        let name = try Self.originalName(url: still, suggested: suggested, type: .image)
        let info = await getVideoMetadata(url: movie)
        guard let duration = info.duration, duration.isFinite, duration > 0,
              (info.width ?? 0) > 0, (info.height ?? 0) > 0 else { throw LivePhotoPair.Problem.incomplete }
        try Task.checkCancellation()
        let result = try await Self.processFile { () throws -> (String, Data, Int?, Int?) in
            let bytes = try Data(contentsOf: still)
            _ = try LivePhotoPair.imageExtension(bytes)
            guard bytes.count == pair.imageBytes, let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let preview = ThumbnailImageLoader.decode(data: bytes, maxPixelSize: AppConstants.thumbnailMaxSize),
                  let jpeg = preview.jpegData(compressionQuality: AppConstants.thumbnailCompressionQuality)
            else { throw LivePhotoPair.Problem.incomplete }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let sealed = try VaultThumbnail.seal(jpeg, key: password)
            return (try files.saveLivePhoto(pair, password: password), sealed,
                    properties?[kCGImagePropertyPixelWidth] as? Int, properties?[kCGImagePropertyPixelHeight] as? Int)
        }
        guard !Task.isCancelled, files === FileStorageService.shared,
              !GuestModeManager.shared.isGuestMode || GuestModeManager.shared.canImport else {
            try? files.deleteFile(path: result.0)
            throw CancellationError()
        }
        return MediaItem(fileName: (name as NSString).deletingPathExtension, fileExtension: LivePhotoPair.marker,
                         fileSize: pair.byteCount, type: .photo, encryptedPath: result.0,
                         thumbnailData: result.1, width: result.2, height: result.3, duration: duration)
    }

    private static func originalName(url: URL, suggested: String?, type: UTType) throws -> String {
        let fileType: UTType
        if type.conforms(to: .image) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let identifier = CGImageSourceGetType(source), let actual = UTType(identifier as String) else {
                throw ImportError.originalUnavailable
            }
            fileType = actual
        } else {
            fileType = type
        }
        let name = suggested.flatMap { candidate -> String? in
            guard !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  candidate != ".", candidate != "..",
                  candidate.rangeOfCharacter(from: .controlCharacters) == nil,
                  candidate.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:")) == nil else { return nil }
            return candidate
        } ?? url.lastPathComponent
        let ext = (name as NSString).pathExtension
        if UTType(filenameExtension: ext)?.conforms(to: fileType) == true { return name }
        let sourceExtension = url.pathExtension
        let verifiedExtension = UTType(filenameExtension: sourceExtension)?.conforms(to: fileType) == true
            ? sourceExtension : fileType.preferredFilenameExtension
        guard let verifiedExtension else { throw ImportError.originalUnavailable }
        let base = UTType(filenameExtension: ext)?.conforms(to: .audiovisualContent) == true
            || UTType(filenameExtension: ext)?.conforms(to: .image) == true
            ? (name as NSString).deletingPathExtension : name
        return base + "." + verifiedExtension
    }

    // MARK: - File Import

    /// The sharing app controls the filename. Don't publish a mislabeled
    /// attachment as an unusable picture or video in the receiving library.
    func importSharedFile(_ url: URL, password: String) async throws -> MediaItem {
        guard !GuestModeManager.shared.isGuestMode, storageService === FileStorageService.shared,
              url.isFileURL else { throw ImportError.permissionDenied }
        let item = try await importSingleFile(url: url, password: password)
        if (item.type == .photo && item.thumbnailData == nil)
            || (item.type == .video && ((item.duration ?? 0) <= 0 || (item.width ?? 0) <= 0)) {
            try? storageService.deleteFile(path: item.encryptedPath)
            throw ImportError.unsupportedType
        }
        return item
    }

    private func importSingleFile(url: URL, password: String, originalName: String? = nil,
                                  pickedType: MediaType? = nil) async throws -> MediaItem {
        try Task.checkCancellation()
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true else { throw ImportError.unsupportedType }
        guard let size = info.fileSize, size > 0 else { throw ImportError.emptyFile }
        let name = (originalName ?? url.lastPathComponent) as NSString
        let ext = name.pathExtension
        let mediaType = pickedType ?? MediaType.from(fileExtension: ext)
        if mediaType == .audio {
            return try await AudioImportService.importFile(url: url, password: password, files: storageService)
        }

        var thumbnail: Data?
        var width: Int?
        var height: Int?
        var duration: Double?
        if mediaType == .video {
            (width, height, duration) = await getVideoMetadata(url: url)
            thumbnail = try? await generateVideoThumbnail(url: url)
        }

        try Task.checkCancellation()
        let isPhoto = mediaType == .photo
        let isPDF = ext.lowercased() == "pdf"
        // Decode only the thumbnail. The encrypted payload is the exact file the picker supplied.
        let files = storageService
        let videoPreview = thumbnail
        let saved = try await Self.processFile {
            () throws -> (path: String, thumbnail: Data?, width: Int?, height: Int?) in
            if isPhoto {
                guard size <= AppConstants.maxFileSize else { throw FileStorageError.fileTooLarge }
                let bytes = try Data(contentsOf: url)
                guard bytes.count == size else { throw ImportError.originalUnavailable }
                let source = CGImageSourceCreateWithData(bytes as CFData, nil)
                let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
                let preview = ThumbnailImageLoader.decode(data: bytes, maxPixelSize: AppConstants.thumbnailMaxSize)
                let jpeg = preview?.jpegData(compressionQuality: AppConstants.thumbnailCompressionQuality)
                let sealed = try jpeg.map { try VaultThumbnail.seal($0, key: password) }
                try Task.checkCancellation()
                let cipher = try EncryptionService.shared.encrypt(data: bytes, password: password)
                try Task.checkCancellation()
                let path = try files.saveEncrypted(data: cipher)
                return (path, sealed,
                        properties?[kCGImagePropertyPixelWidth] as? Int, properties?[kCGImagePropertyPixelHeight] as? Int)
            }
            if isPDF {
                guard let pdf = PDFDocument(url: url), pdf.isLocked || pdf.pageCount > 0 else {
                    throw ImportError.invalidPDF
                }
            }
            let sealed = try videoPreview.map { try VaultThumbnail.seal($0, key: password) }
            let path = try files.saveEncryptedFile(from: url, password: password, expectedBytes: size)
            return (path, sealed, nil, nil)
        }

        if Task.isCancelled {
            try? storageService.deleteFile(path: saved.path)
            throw CancellationError()
        }
        return MediaItem(fileName: ext.isEmpty ? name as String : name.deletingPathExtension,
                         fileExtension: ext.isEmpty ? "" : "." + ext,
                         fileSize: Int64(size), type: mediaType, encryptedPath: saved.path,
                         thumbnailData: saved.thumbnail, width: width ?? saved.width,
                         height: height ?? saved.height, duration: duration)
    }

    // MARK: - Thumbnail Generation

    /// 生成视频缩略图
    private func generateVideoThumbnail(url: URL) async throws -> Data? {
        let asset = AVAsset(url: url)
        let imageGenerator = AVAssetImageGenerator(asset: asset)
        imageGenerator.appliesPreferredTrackTransform = true
        imageGenerator.maximumSize = CGSize(width: AppConstants.thumbnailMaxSize, height: AppConstants.thumbnailMaxSize)
        let time = CMTime(seconds: AppConstants.videoThumbnailTime, preferredTimescale: 600)
        let frame = try await imageGenerator.image(at: time)
        return UIImage(cgImage: frame.image).jpegData(compressionQuality: AppConstants.thumbnailCompressionQuality)
    }

    /// 获取视频元数据
    private func getVideoMetadata(url: URL) async -> (width: Int?, height: Int?, duration: Double?)
    {
        let asset = AVAsset(url: url)

        // 获取时长
        let duration = try? await asset.load(.duration)
        let durationSeconds = duration.flatMap { $0.isNumeric ? $0.seconds : nil }

        // 获取视频尺寸
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
            return (nil, nil, durationSeconds)
        }

        let size = try? await track.load(.naturalSize)
        let width = size.flatMap { Int(exactly: $0.width) }
        let height = size.flatMap { Int(exactly: $0.height) }

        return (width, height, durationSeconds)
    }

    // MARK: - Encrypted File Re-encryption

    /// 导入已加密文件并使用新密码重新加密
    /// - Parameters:
    ///   - url: 加密文件URL
    ///   - originalPassword: 原始加密密码
    ///   - newPassword: 新的加密密码
    /// - Returns: 导入的MediaItem数组
    func importEncryptedFileWithReencryption(
        url: URL,
        originalPassword: String,
        newPassword: String
    ) async throws -> [MediaItem] {
        guard storageService === FileStorageService.shared,
              !GuestModeManager.shared.isGuestMode || GuestModeManager.shared.canImport
        else { throw ImportError.permissionDenied }
        try Task.checkCancellation()
        guard url.isFileURL, url.pathExtension.lowercased() == "encrypted",
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ImportError.unsupportedType
        }
        let name = url.deletingPathExtension().lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { throw ImportError.unsupportedType }

        // Both legacy single-message files and chunked videos pass through the same
        // protected import directory. Never change the caller's encrypted source.
        let directory = Self.importSession.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        let source = directory.appendingPathComponent(name, isDirectory: false)
        try await Self.processFile {
            try EncryptionService.shared.decryptFile(
                inputURL: url, to: source, password: originalPassword, isCancelled: { Task.isCancelled })
        }
        return [try await importSingleFile(url: source, password: newPassword)]
    }

    // Wait for the worker to finish even when cancelled. The caller owns the
    // security-scoped URL and must not release it while a read is still active.
    private nonisolated static func processFile<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let worker = Task.detached(priority: .userInitiated, operation: work)
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }
}
