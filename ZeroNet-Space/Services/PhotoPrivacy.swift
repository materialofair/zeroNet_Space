import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Transient, top-left unit coordinates, shared by the editor and renderer.
/// Neither recognition strings nor face or barcode contents enter the vault.
nonisolated struct PhotoPrivacy: Sendable {
    enum Group: CaseIterable, Hashable, Sendable {
        case faces, text, codes
    }

    struct Source: Sendable {
        let directory: URL
        let file: URL
        let size: Int64
        let live: Bool

        @MainActor init(_ photo: MediaItem, files: FileStorageService = .shared) throws {
            guard photo.type == .photo else { throw ExportError.exportFailed }
            directory = files.getStorageDirectory()
            file = files.getFileURL(for: photo.encryptedPath)
            size = photo.fileSize
            live = photo.isLivePhoto
        }

        func read(password: String) throws -> Data {
            try Task.checkCancellation()
            let local = file.resolvingSymlinksInPath()
            guard local.deletingLastPathComponent().path == directory.resolvingSymlinksInPath().path,
                  try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
                  size > 0, !password.isEmpty else { throw ExportError.decryptionFailed }
            if live { return try LivePhotoPair.preview(local, password: password, size: size) }
            guard size <= 64 * 1024 * 1024 else { throw ExportError.exportFailed }
            var data = Data()
            try EncryptionService.shared.readOriginal(local, password: password, size: size) { data.append($0) }
            return data
        }
    }

    static let maximumSide = 2560
    private static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    let image: CGImage
    let regions: [Group: [CGRect]]
    let incomplete: Bool
    let hasLocation: Bool
    let stillOnly: Bool

    static func load(_ bytes: Data, live: Bool = false) throws -> Self {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              (1...65535).contains(width), (1...65535).contains(height),
              width * height <= 120_000_000 else { throw ExportError.exportFailed }
        let preview = try VisualAnalysis.thumbnail(bytes, maxPixel: maximumSide)
        // Composite transparency once so hidden RGB values and auxiliary image
        // data are never passed to a destination or to the detector.
        let image = try render(preview, masks: [])
        var regions = [Group: [CGRect]]()
        var incomplete = false
        for group in Group.allCases {
            try Task.checkCancellation()
            do {
                let detected = try boxes(in: image, group: group)
                if detected.count > 512 { incomplete = true }
                regions[group] = detected.prefix(512).compactMap { normalized($0, group: group) }
            } catch {
                try Task.checkCancellation()
                incomplete = true
            }
        }
        try Task.checkCancellation()
        return Self(image: image, regions: regions, incomplete: incomplete,
                    hasLocation: metadata[kCGImagePropertyGPSDictionary] != nil,
                    stillOnly: live || CGImageSourceGetCount(source) > 1)
    }

    private static func boxes(in image: CGImage, group: Group) throws -> [CGRect] {
        switch group {
        case .faces:
            let request = VNDetectFaceRectanglesRequest()
            try VisualAnalysis.perform(request, on: image)
            guard let faces = request.results else { throw ExportError.exportFailed }
            return faces.map(\.boundingBox)
        case .text:
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            request.usesLanguageCorrection = false
            try VisualAnalysis.perform(request, on: image)
            guard let lines = request.results else { throw ExportError.exportFailed }
            return lines.map(\.boundingBox)
        case .codes:
            let request = VNDetectBarcodesRequest()
            try VisualAnalysis.perform(request, on: image)
            guard let codes = request.results else { throw ExportError.exportFailed }
            var boxes = codes.map(\.boundingBox)
            // Some runtimes return a successful but empty Vision result on
            // high-contrast QR codes. Cross-check the same pixels locally.
            try Task.checkCancellation()
            if let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                         options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) {
                let input = CIImage(cgImage: image)
                for code in detector.features(in: input) {
                    let box = code.bounds.applying(.init(scaleX: 1 / input.extent.width, y: 1 / input.extent.height))
                    // Combine overlapping detections, retaining the larger mask.
                    if let index = boxes.firstIndex(where: { $0.contains(CGPoint(x: box.midX, y: box.midY)) }) {
                        boxes[index] = boxes[index].union(box)
                    } else {
                        boxes.append(box)
                    }
                }
            }
            return boxes
        }
    }

    private static func clipped(_ area: CGRect) -> CGRect? {
        guard area.minX.isFinite, area.minY.isFinite, area.maxX.isFinite, area.maxY.isFinite else { return nil }
        let box = area.standardized.intersection(unit)
        return box.isNull || box.isEmpty ? nil : box
    }

    static func normalized(_ box: CGRect, group: Group) -> CGRect? {
        guard let box = clipped(box) else { return nil }
        // Vision's origin is bottom left. Add a margin for outlines, hair and
        // punctuation that can fall just outside a detection rectangle.
        let top = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        let padding = group == .faces ? 0.24 : 0.055
        return clipped(top.insetBy(dx: -max(0.004, padding * box.width), dy: -max(0.006, padding * box.height)))
    }

    static func stroke(from start: CGPoint, to end: CGPoint, size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0 else { return nil }
        let top = CGPoint(x: min(start.x, end.x), y: min(start.y, end.y))
        let width = abs(start.x - end.x), height = abs(start.y - end.y)
        guard width >= 3, height >= 3 else { return nil }
        return clipped(CGRect(x: top.x / size.width, y: top.y / size.height,
                              width: width / size.width, height: height / size.height))
    }

    static func render(_ photo: CGImage, masks: [CGRect]) throws -> CGImage {
        try Task.checkCancellation()
        let width = photo.width, height = photo.height
        guard width <= maximumSide, height <= maximumSide,
              let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ExportError.exportFailed }
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(area)
        canvas.draw(photo, in: area)
        canvas.setShouldAntialias(false)
        canvas.setFillColor(gray: 0, alpha: 1)
        for mask in masks {
            guard let box = clipped(mask) else { throw ExportError.exportFailed }
            let rect = CGRect(x: box.minX * area.width, y: (1 - box.maxY) * area.height,
                              width: box.width * area.width, height: box.height * area.height)
            canvas.fill(rect.integral)
        }
        guard let image = canvas.makeImage() else { throw ExportError.exportFailed }
        return image
    }

    enum Format: String, Sendable { case png = "PNG", jpeg = "JPEG" }

    struct Copy: Identifiable, Sendable {
        let id: Format
        let data: Data

        fileprivate init(_ format: Format, pixels: CGImage) throws {
            try Task.checkCancellation()
            id = format
            let target = format == .jpeg ? UTType.jpeg : UTType.png
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output, target.identifier as CFString, 1, nil
            ) else { throw ExportError.exportFailed }
            let options: [CFString: Any] = format == .jpeg
                ? [kCGImageDestinationLossyCompressionQuality: 0.82, kCGImageDestinationImageMaxPixelSize: 1600]
                : [:]
            CGImageDestinationAddImage(destination, pixels, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw ExportError.exportFailed }
            try Task.checkCancellation()
            data = output as Data
        }

        /// Only the selected flattened file leaves memory, with a generic name.
        func save(to directory: URL) throws -> URL {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            let url = directory.appendingPathComponent(id == .png ? "Photo.png" : "Photo.jpg")
            try data.write(to: url, options: [.completeFileProtection, .withoutOverwriting])
            try Task.checkCancellation()
            return url
        }
    }

    /// Always draw the opaque masks before any lossy resampling. Both options
    /// start from the very same safe pixels, never the original file or metadata.
    func copies(masks: [CGRect]) throws -> [Copy] {
        let pixels = try Self.render(image, masks: masks)
        return try [Copy(.png, pixels: pixels), Copy(.jpeg, pixels: pixels)]
    }
}
