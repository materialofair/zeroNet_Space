import CoreImage.CIFilterBuiltins
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import ZeroNet_Space

@MainActor
final class PhotoPrivacyTests: XCTestCase {
    func testBothDirectionsOfDragConstrainToImageAndVisionCoordinatesConvertToTopLeft() throws {
        let size = CGSize(width: 200, height: 120)
        let a = CGPoint(x: 20, y: 30)
        let b = CGPoint(x: 240, y: 90)
        let box = try XCTUnwrap(PhotoPrivacy.stroke(from: a, to: b, size: size))
        XCTAssertEqual(box, PhotoPrivacy.stroke(from: b, to: a, size: size))
        XCTAssertEqual(box.minX, 0.1, accuracy: 0.00001)
        XCTAssertEqual(box.minY, 0.25, accuracy: 0.00001)
        XCTAssertEqual(box.width, 0.9, accuracy: 0.00001)
        XCTAssertEqual(box.height, 0.5, accuracy: 0.00001)
        XCTAssertNil(PhotoPrivacy.stroke(from: a, to: a, size: size))
        XCTAssertNil(PhotoPrivacy.stroke(from: a, to: b, size: .zero))
        let face = try XCTUnwrap(PhotoPrivacy.normalized(CGRect(x: 0, y: 0.80, width: 0.3, height: 0.2), group: .faces))
        XCTAssertEqual(face.minY, 0)
        XCTAssertEqual(face.minX, 0)
        XCTAssertGreaterThan(face.width, 0.30)
        XCTAssertLessThan(face.maxY, 0.3)
        XCTAssertNil(PhotoPrivacy.normalized(CGRect(x: 3, y: 4, width: 1, height: 3), group: .text))
    }

    func testFlatteningMasksExactlyTheSelectedSideAndWhiteCompositesTransparentPixels() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let raw = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 80), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 40))
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 40, width: 60, height: 40))
        }
        let original = try XCTUnwrap(raw.cgImage)
        let image = try PhotoPrivacy.render(original, masks: [CGRect(x: 0, y: 0, width: 0.5, height: 0.5)])
        XCTAssertEqual(try pixel(image, 20, 10), [0, 0, 0, 255])
        XCTAssertEqual(try pixel(image, 86, 14), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(image, 20, 70), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(image, 85, 65), [255, 255, 255, 255])
        XCTAssertThrowsError(try PhotoPrivacy.render(original, masks: [.null]))
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let p = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { data in
            let context = try XCTUnwrap(CGContext(data: data.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(p, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
    }

    func testEncryptedTicketDetectsTextAndCodeAndExportsOnlyFlattenedPixelsWithoutGPSOrOriginalName() async throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        let bytes = try ticket()
        let media = try fixture.media(.photo, name: "PrivateJourney", data: bytes)
        let source = try PhotoPrivacy.Source(media, files: fixture.resources.files)
        let password = fixture.password
        let review = try await vaultWork { try PhotoPrivacy.load(source.read(password: password)) }
        let before = XCTAttachment(data: bytes, uniformTypeIdentifier: UTType.jpeg.identifier)
        before.name = "Fictional-ticket"
        before.lifetime = .keepAlways
        add(before)
        XCTAssertTrue(review.hasLocation)
        XCTAssertFalse(review.stillOnly)
        let text = try XCTUnwrap(review.regions[.text])
        let codes = try XCTUnwrap(review.regions[.codes])
        XCTAssertTrue(text.contains { $0.midX < 0.6 && $0.midY < 0.5 })
        XCTAssertTrue(codes.contains { $0.midX > 0.6 })
        let choices = try review.copies(masks: text + codes)
        let lossless = try XCTUnwrap(choices.first { $0.id == .png })
        let compact = try XCTUnwrap(choices.first { $0.id == .jpeg })
        let png = lossless.data
        let after = XCTAttachment(data: png, uniformTypeIdentifier: UTType.png.identifier)
        after.name = "Fictional-covered"
        after.lifetime = .keepAlways
        add(after)
        let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(imageSource) as String?, UTType.png.identifier)
        XCTAssertEqual(CGImageSourceGetCount(imageSource), 1)
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertNil(properties[kCGImagePropertyMakerAppleDictionary])
        XCTAssertNil(png.range(of: Data("Fictional Photographer".utf8)))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        for area in text + codes {
            let x = Int(area.midX * CGFloat(image.width))
            let y = Int(area.midY * CGFloat(image.height))
            XCTAssertEqual(try pixel(image, x, y), [0, 0, 0, 255])
        }
        let directory = ExportService.reserveDirectory()
        defer { ExportService.discardDirectory(directory) }
        let file = try lossless.save(to: directory)
        XCTAssertEqual(file.lastPathComponent, "Photo.png")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Photo.png"])
        XCTAssertEqual(try Data(contentsOf: file), png)
        XCTAssertThrowsError(try lossless.save(to: directory))
        XCTAssertEqual(try source.read(password: password), bytes)
        XCTAssertEqual(try fixture.library.inventory().manifest.entries.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.resources.indexURL.path))
        ExportService.shared.cleanupExportedFiles([file])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let other = try XCTUnwrap(CGImageSourceCreateWithData(compact.data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(other) as String?, UTType.jpeg.identifier)
        let tags = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(other, 0, nil) as? [CFString: Any])
        XCTAssertNil(tags[kCGImagePropertyGPSDictionary])
        XCTAssertNil(tags[kCGImagePropertyMakerAppleDictionary])
        XCTAssertNil(compact.data.range(of: Data("Fictional Photographer".utf8)))
        let jpeg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(other, 0, nil))
        for area in text + codes {
            let value = try pixel(jpeg, Int(area.midX * CGFloat(jpeg.width)), Int(area.midY * CGFloat(jpeg.height)))
            XCTAssertTrue(value.prefix(3).allSatisfy { $0 <= 8 })
        }
        let saved = try compact.save(to: directory)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Photo.jpg"])
        XCTAssertEqual(try Data(contentsOf: saved), compact.data)
        ExportService.shared.cleanupExportedFiles([saved])
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.path))
    }

    func testResamplingHappensAfterMasksAndNeitherOptionContainsCoveredSourcePixels() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 2400, height: 1200)
        func options(secret: UIColor) throws -> [PhotoPrivacy.Copy] {
            let card = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.systemOrange.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                secret.setFill()
                context.fill(CGRect(x: 1200, y: 0, width: 1200, height: 600))
            }
            let review = PhotoPrivacy(image: try XCTUnwrap(card.cgImage), regions: [:],
                                      incomplete: false, hasLocation: false, stillOnly: true)
            return try review.copies(masks: [CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)])
        }
        let first = try options(secret: .white)
        let second = try options(secret: .purple)
        XCTAssertEqual(first.count, 2)
        for (a, b) in zip(first, second) {
            XCTAssertTrue(a.data == b.data)
            let file = try XCTUnwrap(CGImageSourceCreateWithData(a.data as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(file, 0, nil))
            XCTAssertEqual(image.width, a.id == .png ? 2400 : 1600)
            XCTAssertEqual(image.height, a.id == .png ? 1200 : 800)
            let masked = try pixel(image, 3 * image.width / 4, image.height / 4)
            XCTAssertTrue(masked.prefix(3).allSatisfy { $0 < 8 })
            XCTAssertGreaterThan(try pixel(image, image.width / 4, image.height / 4)[0], 225)
        }
    }

    func testRealImageSourceRejectsWrongKeyMismatchedLengthAndNonPhotoInputs() throws {
        let fixture = try RecoveryFixture()
        defer { fixture.clean() }
        XCTAssertThrowsError(try PhotoPrivacy.load(Data("invalid".utf8)))
        let media = try fixture.media(.photo, data: try VisualLookupTests.image(.orange))
        let original = try PhotoPrivacy.Source(media, files: fixture.resources.files)
        XCTAssertThrowsError(try original.read(password: UUID().uuidString))
        media.fileSize += 1
        let mismatch = try PhotoPrivacy.Source(media, files: fixture.resources.files)
        XCTAssertThrowsError(try mismatch.read(password: fixture.password))
        let other = try fixture.media(.document)
        XCTAssertThrowsError(try PhotoPrivacy.Source(other, files: fixture.resources.files))
    }

    private func ticket() throws -> Data {
        let qr = CIFilter.qrCodeGenerator()
        qr.message = Data("TRAIN-2042".utf8)
        let output = try XCTUnwrap(qr.outputImage).transformed(by: .init(scaleX: 12, y: 12))
        let code = try XCTUnwrap(CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1100, height: 520), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1100, height: 520))
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1100, height: 36))
            ("TRAIN 2042" as NSString).draw(at: CGPoint(x: 60, y: 102),
                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 74), .foregroundColor: UIColor.black])
            UIImage(cgImage: code).draw(at: CGPoint(x: 708, y: 100))
        }
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 1.25, kCGImagePropertyGPSLatitudeRef: "N",
                                    kCGImagePropertyGPSLongitude: 2.25, kCGImagePropertyGPSLongitudeRef: "E"]
        let metadata: [CFString: Any] = [kCGImagePropertyGPSDictionary: gps,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Fictional Photographer"]]
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), metadata as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return bytes as Data
    }
}
