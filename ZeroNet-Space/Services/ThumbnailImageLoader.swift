import ImageIO
import PDFKit
import UIKit

/// 在后台完成缩略图解码，并在不同列表视图之间共享结果。
nonisolated final class ThumbnailImageLoader: @unchecked Sendable {
    static let shared = ThumbnailImageLoader()

    private let cache = SensitiveImageCache(countLimit: 150, costLimit: 48 * 1_024 * 1_024)
    private let decoder: @Sendable (Data, CGFloat) -> UIImage?
    private let decodeQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.zeronetspace.thumbnail-decoding"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    init(decoder: @escaping @Sendable (Data, CGFloat) -> UIImage? = {
        ThumbnailImageLoader.decode(data: $0, maxPixelSize: $1)
    }) { self.decoder = decoder }

    /// Authenticate the stored preview before consulting the image cache.
    /// The bounded queue also limits concurrent key derivations while scrolling.
    func storedImage(for id: UUID, data: Data, password: String) async -> UIImage? {
        let token = cache.token()
        let cancellation = Progress(totalUnitCount: 1)
        let bytes: Data? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                decodeQueue.addOperation {
                    guard !cancellation.isCancelled, self.cache.token() == token else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: try? VaultThumbnail.open(data, key: password))
                }
            }
        } onCancel: { cancellation.cancel() }
        guard let bytes, !Task.isCancelled, cache.token() == token else { return nil }
        return await image(for: id.uuidString, data: bytes, generation: token,
                           maxPixelSize: AppConstants.thumbnailMaxSize)
    }

    func image(
        for key: String,
        data: Data,
        maxPixelSize: CGFloat = AppConstants.thumbnailMaxSize
    ) async -> UIImage? {
        await image(for: key, data: data, generation: cache.token(), maxPixelSize: maxPixelSize)
    }

    private func image(for key: String, data: Data, generation: UUID, maxPixelSize: CGFloat) async -> UIImage? {
        // 缓存键包含内容指纹：同一 id 下缩略图数据变化时不会命中旧缓存。
        // 指纹取长度 + 首尾字节哈希，避免对大图做全量哈希。
        let fingerprint = "\(data.count)-\(data.prefix(64).hashValue)-\(data.suffix(64).hashValue)"
        let cacheKey = "\(key)-\(Int(maxPixelSize))-\(fingerprint)"
        guard cache.token() == generation else { return nil }
        if let cachedImage = cache.image(for: cacheKey) {
            return cachedImage
        }

        // 已被取消的任务不再入队解码（滚动离开的网格项等）
        if Task.isCancelled {
            return nil
        }

        return await withCheckedContinuation { continuation in
            decodeQueue.addOperation { [weak self] in
                guard let self else { continuation.resume(returning: nil); return }
                let decoded = self.decoder(data, maxPixelSize)
                let image = decoded.flatMap {
                    self.cache.insert($0, for: cacheKey, token: generation) ? $0 : nil
                }
                continuation.resume(returning: image)
            }
        }
    }

    func pdfCover(for id: UUID, path: String, password: String) async -> UIImage? {
        let key = "pdf-cover-" + id.uuidString
        let generation = cache.token()
        if let image = cache.image(for: key) { return image }
        let cancellation = Progress(totalUnitCount: 1)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                decodeQueue.addOperation {
                    guard !cancellation.isCancelled, self.cache.token() == generation,
                          let url = try? FileStorageService.shared.createDecryptedTempFile(
                            path: path, password: password, preferredExtension: ".pdf"
                          ) else { continuation.resume(returning: nil); return }
                    defer { try? FileManager.default.removeItem(at: url) }
                    guard !cancellation.isCancelled, let page = PDFDocument(url: url)?.page(at: 0) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let cover = page.thumbnail(of: CGSize(width: 180, height: 180), for: .cropBox)
                    continuation.resume(returning: self.cache.insert(cover, for: key, token: generation) ? cover : nil)
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    /// 清空全部缓存。
    ///
    /// 线程安全（NSCache 本身线程安全）。在登出等鉴权边界调用，
    /// 确保解密出的明文像素不在进程内残留。
    func clearAll() {
        cache.clear()
    }

    static func decode(data: Data, maxPixelSize: CGFloat) -> UIImage? {
        guard maxPixelSize > 0,
            let source = CGImageSourceCreateWithData(data as CFData, nil)
        else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else {
            return nil
        }

        return UIImage(cgImage: cgImage)
    }
}
