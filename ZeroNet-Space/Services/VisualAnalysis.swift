
import CoreML
import ImageIO
import Vision

/// Only localizable concepts enter the encrypted index. No face crop, face
/// coordinates, feature print or biometric template is written to disk.
nonisolated struct VisualAnalysis: Codable, Sendable {
    let topics: [VisualTopic]
    let incomplete: Bool

    init(labels: Set<String>, faces: Int?, colors: Set<VisualTopic> = [], classified: Bool = true) {
        let detected = VisualTopic.topics(for: labels, faces: faces).union(colors)
        topics = VisualTopic.allCases.filter(detected.contains)
        incomplete = !classified || faces == nil
    }

    static func thumbnail(_ data: Data, maxPixel: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

    /// Some simulator runtimes offer a GPU path but fail to create the
    /// inference context. Use only devices Vision reports for each stage.
    static func perform(_ request: VNRequest, on image: CGImage) throws {
        try Task.checkCancellation()
        #if targetEnvironment(simulator)
        if let stages = try? request.supportedComputeStageDevices {
            for (stage, devices) in stages {
                for case let .cpu(cpu) in devices { request.setComputeDevice(.cpu(cpu), for: stage) }
            }
        }
        #endif
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
    }

    /// Short, independent requests keep OCR, classification, and color search
    /// usable if the device can't run one particular Vision model.
    static func analyze(_ image: CGImage) throws -> VisualAnalysis {
        let scene = VNClassifyImageRequest()
        let faces = VNDetectFaceRectanglesRequest()
        try? perform(scene, on: image)
        try Task.checkCancellation()
        try? perform(faces, on: image)
        try Task.checkCancellation()
        let labels = (scene.results ?? []).filter { $0.confidence >= 0.55 }.map(\.identifier)
        let count = faces.results?.filter { $0.confidence >= 0.65 }.count
        return VisualAnalysis(labels: Set(labels), faces: count, colors: palette(image), classified: scene.results != nil)
    }

    private static func pixels(_ image: CGImage) -> [UInt8] {
        let side = 24
        let bitmap = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: space, bitmapInfo: bitmap),
              let raw = context.data else { return [] }
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = raw.assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: side * side * 4))
    }

    private static func palette(_ image: CGImage) -> Set<VisualTopic> {
        let bytes = pixels(image)
        guard !bytes.isEmpty else { return [] }
        var counts = [VisualTopic: Int]()
        for index in stride(from: 0, to: bytes.count, by: 4) where bytes[index + 3] > 210 {
            let r = Double(bytes[index]), g = Double(bytes[index + 1]), b = Double(bytes[index + 2])
            let value = max(r, g, b)
            let range = value - min(r, g, b)
            if value < 56 { counts[.dark, default: 0] += 1; continue }
            if range < 0.24 * value {
                if value > 211 { counts[.light, default: 0] += 1 }
                continue
            }
            let offset = value == r ? (g - b) / range : (value == g ? (b - r) / range + 2 : (r - g) / range + 4)
            let hue = (offset * 60 + 360).truncatingRemainder(dividingBy: 360)
            let color: VisualTopic = switch hue {
            case 16..<42: .orange
            case 42..<72: .yellow
            case 72..<172: .green
            case 172..<256: .blue
            case 256..<316: .purple
            case 316..<345: .pink
            default: .red
            }
            counts[color, default: 0] += 1
        }
        return Set(counts.compactMap { color, count in
            let threshold = color == .light || color == .dark ? 0.62 : 0.23
            return Double(count) >= Double(bytes.count / 4) * threshold ? color : nil
        })
    }

    /// Vision can return identical distances for very different flat graphics.
    /// Include the spatial distribution of colors so these ties are meaningful.
    struct Signature {
        let observation: VNFeaturePrintObservation
        let pixels: [UInt8]

        func distance(to candidate: Self) throws -> Float {
            var distance: Float = 0
            try observation.computeDistance(&distance, to: candidate.observation)
            guard distance.isFinite, distance >= 0, !pixels.isEmpty, candidate.pixels.count == pixels.count
            else { throw CocoaError(.fileReadCorruptFile) }
            var total: Float = 0
            for index in pixels.indices {
                let delta = Float(pixels[index]) - Float(candidate.pixels[index])
                total += delta * delta
            }
            let color = sqrt(total / Float(pixels.count)) / 255
            return distance + color * 0.35
        }
    }

    static func feature(_ data: Data) throws -> Signature {
        let request = VNGenerateImageFeaturePrintRequest()
        let image = try thumbnail(data, maxPixel: 700)
        try perform(request, on: image)
        guard let feature = request.results?.first else { throw CocoaError(.fileReadCorruptFile) }
        return Signature(observation: feature, pixels: pixels(image))
    }
}
