import SwiftUI
import VisionKit

/// A completed scan becomes one protected draft in the existing import flow.
/// Rendering one page at a time keeps the working set independent of page count.
extension CameraDraft {
    nonisolated static let pageLimit = 20

    nonisolated enum ScanFailure: Error {
        case tooManyPages
    }

    nonisolated convenience init(pageCount: Int, root: URL, page: (Int) throws -> UIImage) throws {
        guard pageCount > 0 else { throw ImportError.originalUnavailable }
        guard pageCount <= Self.pageLimit else { throw ScanFailure.tooManyPages }
        try self.init(folder: root, name: "Scan_\(UUID().uuidString.prefix(10)).pdf") { url in
            try Task.checkCancellation()
            var failure: Error?
            let defaultBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
            try UIGraphicsPDFRenderer(bounds: defaultBounds).writePDF(to: url) { renderer in
                for index in 0..<pageCount {
                    do {
                        try Task.checkCancellation()
                        try autoreleasepool {
                            let input = try page(index)
                            let size = input.size
                            let longest = max(size.width, size.height)
                            guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) >= 1,
                                  longest / min(size.width, size.height) <= 50 else {
                                throw ImportError.originalUnavailable
                            }
                            let factor = min(input.scale, 2_400 / longest)
                            let pixels = CGRect(x: 0, y: 0, width: size.width * factor, height: size.height * factor)
                            let format = UIGraphicsImageRendererFormat()
                            format.opaque = true
                            format.scale = 1
                            let data = UIGraphicsImageRenderer(bounds: pixels, format: format)
                                .jpegData(withCompressionQuality: 0.88) { context in
                                    UIColor.white.setFill()
                                    context.fill(pixels)
                                    input.draw(in: pixels)
                                }
                            guard let image = UIImage(data: data) else { throw ImportError.originalUnavailable }
                            try Task.checkCancellation()
                            let bounds = CGRect(x: 0, y: 0, width: 792 * size.width / longest, height: 792 * size.height / longest)
                            renderer.beginPage(withBounds: bounds, pageInfo: [:])
                            image.draw(in: bounds)
                        }
                    } catch {
                        failure = error
                        break
                    }
                }
            }
            if let failure { throw failure }
            try Task.checkCancellation()
        }
    }
}

struct DocumentScanner: UIViewControllerRepresentable {
    static var available: Bool { VNDocumentCameraViewController.isSupported }

    let completion: (Result<CameraDraft?, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: VNDocumentCameraViewController, coordinator: Coordinator) {
        controller.delegate = nil
        coordinator.cancel()
    }

    /// The delegate hands off the immutable scan exactly once. Its page images
    /// are read serially by one worker and never retained by the view.
    private nonisolated final class Pages: @unchecked Sendable {
        private let scan: VNDocumentCameraScan
        init(_ scan: VNDocumentCameraScan) { self.scan = scan }

        func render(root: URL) throws -> CameraDraft {
            try CameraDraft(pageCount: scan.pageCount, root: root) { scan.imageOfPage(at: $0) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let parent: DocumentScanner
        private var work: Task<Void, Never>?

        init(parent: DocumentScanner) { self.parent = parent }

        func cancel() { work?.cancel(); work = nil }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            cancel()
            parent.completion(.success(nil))
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            cancel()
            parent.completion(.failure(error))
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            guard work == nil else { return }
            let input = Pages(scan)
            let folder = MediaImportService.importSession
            let indicator = UIActivityIndicatorView(style: .large)
            indicator.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            indicator.frame = controller.view.bounds
            indicator.backgroundColor = .systemBackground.withAlphaComponent(0.8)
            indicator.accessibilityLabel = String(localized: "common.loading")
            controller.view.addSubview(indicator)
            indicator.startAnimating()
            work = Task { @MainActor [weak self] in
                do {
                    let draft = try await vaultWork { try input.render(root: folder) }
                    if !Task.isCancelled { self?.parent.completion(.success(draft)) }
                } catch {
                    if !Task.isCancelled { self?.parent.completion(.failure(error)) }
                }
            }
        }
    }
}
