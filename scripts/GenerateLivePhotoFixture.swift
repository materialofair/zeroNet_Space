// Run using macOS Swift and supply an empty output directory.
// These two synthetic camera resources belong only on the disposable Live test device.
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let width = 720, height = 960, fps = 24, frames = 60
guard CommandLine.arguments.count == 2 else {
    print("Usage: swift scripts/GenerateLivePhotoFixture.swift <empty-output-directory>")
    exit(1)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let image = output.appendingPathComponent("Horizon.jpg")
let movie = output.appendingPathComponent("Horizon.mov")
precondition(!FileManager.default.fileExists(atPath: movie.path) && !FileManager.default.fileExists(atPath: image.path))
let identifier = UUID().uuidString
let color = CGColorSpaceCreateDeviceRGB()

func paint(_ context: CGContext, frame: Int) {
    let t = CGFloat(frame) / CGFloat(frames)
    let sunset = CGGradient(colorSpace: color,
        colorComponents: [0.06, 0.18, 0.36, 1, 0.91, 0.41, 0.34, 1, 1.0, 0.74, 0.39, 1],
        locations: [0, 0.75, 1], count: 3)!
    context.drawLinearGradient(sunset, start: .init(x: 0, y: 960), end: .init(x: 0, y: 191),
                               options: .drawsAfterEndLocation)
    context.setFillColor(red: 1, green: 0.96, blue: 0.76, alpha: 1)
    context.fillEllipse(in: CGRect(x: 385 + t * 40, y: 355 + 20 * sin(6.28 * t), width: 222, height: 222))
    for layer in 0..<4 {
        let k = CGFloat(layer)
        context.setFillColor(red: 0.39 - 0.12*k, green: 0.3 - 0.067*k, blue: 0.45 - 0.065*k, alpha: 1)
        context.move(to: .zero)
        for x in stride(from: 0, through: 722, by: 2) {
            let u = CGFloat(x) + 77*k - t * (13 + k * 43)
            let y = 275 - 58*k + 56*sin(u/113) + 35*cos(u/61) + 10*sin(u/19) + 3*sin(u/6)
            context.addLine(to: CGPoint(x: CGFloat(x), y: y))
        }
        context.addLine(to: CGPoint(x: 720, y: 0))
        context.closePath()
        context.fillPath()
    }
    for n in 0..<7 {
        let v = CGFloat(n)
        let x = 40 + 280*t + 44*v
        let y = 635 - abs(3.0-v)*41 + 55*t + 4*sin(v)
        let flap = 18 * cos(t*24 + v)
        context.setStrokeColor(red: 0.07, green: 0.09, blue: 0.19, alpha: 1)
        context.setLineWidth(3)
        context.move(to: CGPoint(x:x-17,y:y+flap))
        context.addQuadCurve(to: CGPoint(x:x,y:y), control: CGPoint(x:x-10, y:y+5))
        context.addQuadCurve(to: CGPoint(x:x+18,y:y+flap), control: CGPoint(x:x+11, y:y+6))
        context.strokePath()
    }
}

let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
let metadata = AVMutableMetadataItem()
metadata.identifier = .quickTimeMetadataContentIdentifier
metadata.value = identifier as NSString
metadata.dataType = kCMMetadataBaseDataType_UTF8 as String
writer.metadata = [metadata]
let track = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track,
    sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                  kCVPixelBufferWidthKey as String: width,
                                  kCVPixelBufferHeightKey as String: height])
writer.add(track)
let marker = "com.apple.quicktime.still-image-time"
let spec: [String: Any] = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/" + marker,
    kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8]
var format: CMFormatDescription?
precondition(CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault,
    metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [spec] as CFArray,
    formatDescriptionOut: &format) == noErr)
let metaTrack = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
let timed = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metaTrack)
writer.add(metaTrack)
precondition(writer.startWriting())
writer.startSession(atSourceTime: .zero)
let stamp = AVMutableMetadataItem()
stamp.keySpace = .quickTimeMetadata
stamp.key = marker as NSString
stamp.dataType = kCMMetadataBaseDataType_SInt8 as String
stamp.value = NSNumber(value: 0)
precondition(timed.append(AVTimedMetadataGroup(items: [stamp], timeRange: CMTimeRange(
    start: CMTime(value: 30, timescale: 24), duration: CMTime(value: 1, timescale: 24)))))
metaTrack.markAsFinished()
let deadline = Date().addingTimeInterval(35)
for frame in 0..<frames {
    while !track.isReadyForMoreMediaData {
        precondition(writer.status == .writing && Date() < deadline)
        Thread.sleep(forTimeInterval: 0.005)
    }
    autoreleasepool {
        var pixel: CVPixelBuffer?
        precondition(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixel) == kCVReturnSuccess)
        let buffer = pixel!
        CVPixelBufferLockBaseAddress(buffer, [])
        let canvas = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: color,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        paint(canvas, frame: frame)
        if frame == 30 {
            let jpeg = CGImageDestinationCreateWithURL(image as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            let properties: [CFString: Any] = [kCGImagePropertyMakerAppleDictionary: ["17": identifier]]
            CGImageDestinationAddImage(jpeg, canvas.makeImage()!, properties as CFDictionary)
            precondition(CGImageDestinationFinalize(jpeg))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        precondition(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: Int32(fps))))
    }
}
track.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
precondition(done.wait(timeout: .now() + 30) == .success && writer.status == .completed)
print("Horizon.jpg + Horizon.mov")
