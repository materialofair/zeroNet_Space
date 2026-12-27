// macOS only. Creates synthetic files for mixed import, sharing and app switcher tests.
// Use a fresh output directory. No microphone or camera is used.
import AppKit
import AVFoundation
import CoreText
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 2 else {
    print("Usage: swift scripts/GenerateShareFixtures.swift <new-directory>")
    exit(1)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
precondition(!FileManager.default.fileExists(atPath: output.path), "Choose a new directory")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let width = 720, height = 960, fps: Int32 = 24
let canvasSize = CGRect(x: 0, y: 0, width: width, height: height)
func paint(_ context: CGContext, label: String, frame: Int = 0) {
    // The pixel test checks that this teal patch can be seen before switching away.
    context.setFillColor(red: 0.08, green: 0.82, blue: 0.71, alpha: 1)
    context.fill(canvasSize)
    context.setFillColor(red: 0.05, green: 0.19, blue: 0.25, alpha: 1)
    context.fill(CGRect(x: 50, y: 72, width: 620, height: 165))
    let text = NSAttributedString(string: label, attributes: [
        .font: NSFont.boldSystemFont(ofSize: 48),
        .foregroundColor: NSColor.white
    ])
    context.textPosition = CGPoint(x: 83, y: 137)
    CTLineDraw(CTLineCreateWithAttributedString(text), context)
    context.setFillColor(gray: 1, alpha: 1)
    context.fillEllipse(in: CGRect(x: 78 + frame * 6, y: 540, width: 140, height: 140))
}

func writePDF(_ pdf: URL, label: String) {
    var page = canvasSize
    let document = CGContext(pdf as CFURL, mediaBox: &page, nil)!
    document.beginPDFPage(nil)
    paint(document, label: label)
    document.endPDFPage()
    document.closePDF()
}

func writeClip(_ movie: URL, label: String, photos: URL? = nil) throws {
    let writer = try AVAssetWriter(outputURL: movie, fileType: .mp4)
    let track = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
    ])
    precondition(writer.canAdd(track))
    writer.add(track)
    precondition(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let deadline = Date().addingTimeInterval(45)
    for frame in 0..<Int(fps * 3) {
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
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            paint(canvas, label: label, frame: frame)
            if let photos, frame.isMultiple(of: 12) {
                let image = photos.appendingPathComponent("Sample-\(frame / 12).jpg")
                let jpeg = CGImageDestinationCreateWithURL(image as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
                CGImageDestinationAddImage(jpeg, canvas.makeImage()!, nil)
                precondition(CGImageDestinationFinalize(jpeg))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            precondition(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: fps)))
        }
    }
    track.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    precondition(done.wait(timeout: .now() + 30) == .success && writer.status == .completed)
}

func writeSilentAudio(_ url: URL) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
    buffer.frameLength = buffer.frameCapacity
    let samples = buffer.floatChannelData![0]
    for index in 0..<Int(buffer.frameLength) {
        samples[index] = 0
    }
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1
    ])
    try file.write(from: buffer)
}

let batch = output.appendingPathComponent("P0Batch", isDirectory: true)
let photos = output.appendingPathComponent("Photos", isDirectory: true)
for dir in [batch, photos] {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
}

writePDF(batch.appendingPathComponent("Receipt-SP7513.pdf"), label: "TEST RECEIPT")
try writeClip(batch.appendingPathComponent("Clip-SP7513.mp4"), label: "TEST CLIP", photos: photos)
try writeSilentAudio(batch.appendingPathComponent("Tone-SP7513.m4a"))
try Data("Intentionally damaged test".utf8).write(to: batch.appendingPathComponent("Damaged.pdf"))
try Data().write(to: batch.appendingPathComponent("Empty.pdf"))

writePDF(output.appendingPathComponent("Fictional-Privacy.pdf"), label: "FICTIONAL PDF")
try writeClip(output.appendingPathComponent("Fictional-Motion.mp4"), label: "FICTIONAL VIDEO")
try Data("FICTIONAL TEST FILE\nNo personal data.\n".utf8)
    .write(to: output.appendingPathComponent("Demo-Checklist.txt"), options: .withoutOverwriting)
print("Created P0Batch, Photos and three preview files.")
