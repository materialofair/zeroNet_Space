/*@ai:risk=4|deps=EncryptionService,FileStorageService|lines=200*/
//
//  ExportService.swift
//  ZeroNet-Space
//
//  批量导出服务
//  解密文件并导出到系统分享界面
//

import Foundation
import UIKit

/// 导出错误类型
enum ExportError: Error {
    case noItemsSelected  // 未选择项目
    case decryptionFailed  // 解密失败
    case exportFailed  // 导出失败
    case invalidPassword  // 密码无效
    case tempDirectoryError  // 临时目录错误
    case cancelled  // 用户取消

    var localizedDescription: String {
        switch self {
        case .noItemsSelected:
            return String(localized: "exportError.noSelection")
        case .decryptionFailed:
            return AppConstants.ErrorMessages.decryptionFailed
        case .exportFailed:
            return String(localized: "export.failed")
        case .invalidPassword:
            return AppConstants.ErrorMessages.passwordIncorrect
        case .tempDirectoryError:
            return String(localized: "exportError.tempDirectory")
        case .cancelled:
            return String(localized: "importError.cancelled")
        }
    }
}

/// 批量导出服务
class ExportService {

    static let shared = ExportService()

    private nonisolated static let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("ZeroNetExport", isDirectory: true).standardizedFileURL
    // Only main-actor request creation, completion and cleanup access this set.
    private static var activeDirectories = Set<URL>()
    private let exportQueue: DispatchQueue
    private var currentExport: Progress?

    init(exportQueue: DispatchQueue = DispatchQueue(label: "com.zeronetspace.export", qos: .userInitiated)) {
        self.exportQueue = exportQueue
    }

    // MARK: - Public Methods

    /// 批量导出媒体项
    /// - Parameters:
    ///   - items: 要导出的媒体项列表
    ///   - password: 解密密码
    ///   - progressHandler: 进度回调（已导出数量，总数）
    ///   - completion: 完成回调,返回导出的URL数组或错误
    func exportItems(
        _ items: [MediaItem],
        password: String,
        progressHandler: ((Int, Int) -> Void)? = nil,
        completion: @escaping (Result<[URL], ExportError>) -> Void
    ) {
        if GuestModeManager.shared.isGuestMode && !GuestModeManager.shared.canShare {
            completion(.failure(.exportFailed))
            return
        }
        guard !items.isEmpty else {
            completion(.failure(.noItemsSelected))
            return
        }

        cancelCurrentExport()

        // Snapshot SwiftData on the main actor. The worker only sees immutable paths.
        let storage = FileStorageService.shared.getStorageDirectory().resolvingSymlinksInPath()
        let sources = items.map { item in
            (url: FileStorageService.shared.getFileURL(for: item.encryptedPath),
             name: item.fullFileName, size: item.fileSize, live: item.isLivePhoto)
        }
        let progress = Progress(totalUnitCount: Int64(sources.count))
        currentExport = progress
        let directory = Self.reserveDirectory()
        exportQueue.async {
            let result: Result<[URL], ExportError>
            do {
                guard !progress.isCancelled else { throw ExportError.cancelled }
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.complete])
                var exported: [URL] = []
                var usedNames = Names()
                for (index, source) in sources.enumerated() {
                    guard !progress.isCancelled else { throw ExportError.cancelled }
                    let input = source.url.resolvingSymlinksInPath()
                    guard input.deletingLastPathComponent().path == storage.path else { throw ExportError.exportFailed }
                    let url = try Self.destination(named: source.live ? UUID().uuidString : source.name,
                                                   in: directory, used: &usedNames)
                    do {
                        try EncryptionService.shared.decryptFile(
                            inputURL: input, to: url, password: password,
                            isCancelled: { progress.isCancelled })
                    } catch {
                        throw ExportError.decryptionFailed
                    }
                    // Chunk authentication alone cannot detect a whole missing chunk.
                    if source.size > 0 {
                        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                        guard attributes[.size] as? Int64 == source.size else { throw ExportError.decryptionFailed }
                    }
                    if source.live {
                        let pair = try LivePhotoPair.extract(url, named: source.name, in: directory,
                                                            used: &usedNames, cancelled: { progress.isCancelled })
                        try FileManager.default.removeItem(at: url)
                        exported.append(contentsOf: [pair.photo, pair.movie])
                    } else {
                        exported.append(url)
                    }
                    if let progressHandler {
                        DispatchQueue.main.async {
                            if !progress.isCancelled { progressHandler(index + 1, sources.count) }
                        }
                    }
                }
                result = .success(exported)
            } catch let error as ExportError {
                result = .failure(error)
            } catch {
                result = .failure(.exportFailed)
            }

            DispatchQueue.main.async {
                if self.currentExport === progress { self.currentExport = nil }
                // Cancellation can race with both the worker and its queued completion.
                let final: Result<[URL], ExportError> = progress.isCancelled ? .failure(.cancelled) : result
                if case .failure = final {
                    Self.activeDirectories.remove(directory.standardizedFileURL)
                    try? FileManager.default.removeItem(at: directory)
                }
                completion(final)
            }
        }
    }

    /// Reservations belong to one export directory. Remember the next suffix
    /// so thousands of identically named originals do not rescan every sibling.
    nonisolated struct Names {
        private var reserved = Set<String>()
        fileprivate var next = [String: Int]()

        mutating func reserve(_ name: String) -> Bool {
            reserved.insert(name.lowercased()).inserted
        }
    }

    /// The filename is display metadata, never a relative path.
    nonisolated static func destination(
        named name: String, in directory: URL, used: inout Names
    ) throws -> URL {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\"))
        var leaf = name.components(separatedBy: invalid).joined(separator: "_")
        guard !leaf.isEmpty, leaf != ".", leaf != ".." else { throw ExportError.exportFailed }
        if leaf.hasPrefix(".") { leaf = "_" + leaf }
        let ext = (leaf as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        var base = String(leaf.dropLast(suffix.count))
        while !base.isEmpty && base.utf8.count + suffix.utf8.count > 255 { base.removeLast() }
        let key = (base + suffix).lowercased()
        var counter = used.next[key] ?? 1
        while true {
            try Task.checkCancellation()
            let ending = (counter == 1 ? "" : " (\(counter))") + suffix
            while !base.isEmpty && base.utf8.count + ending.utf8.count > 255 { base.removeLast() }
            guard !base.isEmpty else { throw ExportError.exportFailed }
            let candidate = base + ending
            counter += 1
            guard used.reserve(candidate) else { continue }
            let destination = directory.appendingPathComponent(candidate, isDirectory: false)
            guard destination.standardizedFileURL.deletingLastPathComponent() == directory.standardizedFileURL else {
                throw ExportError.exportFailed
            }
            if !FileManager.default.fileExists(atPath: destination.path) {
                used.next[key] = counter
                return destination
            }
        }
    }

    static func reserveDirectory() -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        activeDirectories.insert(directory.standardizedFileURL)
        return directory
    }

    static func discardDirectory(_ url: URL) {
        let directory = url.standardizedFileURL
        guard directory.deletingLastPathComponent() == root,
              UUID(uuidString: directory.lastPathComponent) != nil,
              activeDirectories.remove(directory) != nil else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    /// Startup and protected-data availability can both trigger cleanup during a share.
    static func cleanupAbandonedExports() {
        let fm = FileManager.default
        // Old builds used one dedicated temporary directory per audio share.
        let prefix = "shared_audio_"
        let temporaryItems = (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        for item in temporaryItems where item.lastPathComponent.hasPrefix(prefix) {
            guard UUID(uuidString: String(item.lastPathComponent.dropFirst(prefix.count))) != nil else { continue }
            try? fm.removeItem(at: item)
        }
        let directories = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for directory in directories where UUID(uuidString: directory.lastPathComponent) != nil
            && !activeDirectories.contains(directory.standardizedFileURL) {
            try? fm.removeItem(at: directory)
        }
    }

    /// Only remove directories created by this export service for these URLs.
    func cleanupExportedFiles(_ urls: [URL]) {
        for directory in Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL }) {
            guard directory.deletingLastPathComponent() == Self.root,
                  UUID(uuidString: directory.lastPathComponent) != nil else { continue }
            Self.activeDirectories.remove(directory)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func cancelCurrentExport() {
        currentExport?.cancel()
        currentExport = nil
    }
}

// MARK: - UIActivityViewController Extension

extension ExportService {

    /// 创建分享视图控制器
    /// - Parameter urls: 要分享的文件URL列表
    /// - Returns: UIActivityViewController
    static func createShareController(for urls: [URL]) -> UIActivityViewController {
        let activityVC = UIActivityViewController(
            activityItems: urls,
            applicationActivities: nil
        )

        // 排除一些不需要的活动类型
        activityVC.excludedActivityTypes = [
            .assignToContact,
            .addToReadingList,
            .postToFlickr,
            .postToVimeo,
        ]

        // 完成回调 - 清理临时文件
        activityVC.completionWithItemsHandler = { _, _, _, _ in
            ExportService.shared.cleanupExportedFiles(urls)
        }

        return activityVC
    }
}
