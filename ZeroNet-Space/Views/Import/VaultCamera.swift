
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Only captures explicitly confirmed in the camera UI enter the existing
/// quota / folder import flow. Never save a second copy to Photos.
enum VaultCameraMode: String, Identifiable {
    case photo, video
    var id: String { rawValue }
    var type: UTType { self == .photo ? .image : .movie }
    var available: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera) &&
            UIImagePickerController.availableMediaTypes(for: .camera)?.contains(type.identifier) == true
    }

    func authorize() async -> Bool {
        guard available, await AVCaptureDevice.requestAccess(for: .video), !Task.isCancelled else { return false }
        if self == .video { return await AVCaptureDevice.requestAccess(for: .audio) }
        return true
    }
}

/// The directory remains alive through an import retry. A cancelled picker,
/// revoked session or successful save drops its last owner.
nonisolated final class CameraDraft: Sendable {
    let file: URL
    private let directory: URL

    init(folder: URL, name: String, write: (URL) throws -> Void) throws {
        guard folder.isFileURL, !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\0") else { throw ImportError.originalUnavailable }
        directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        file = directory.appendingPathComponent(name)
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: protection)
        do {
            try write(file)
            try manager.setAttributes(protection, ofItemAtPath: file.path)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    convenience init(image: UIImage, root: URL) throws {
        try self.init(folder: root, name: "IMG_\(UUID().uuidString.prefix(10)).jpg") { output in
            guard let data = image.jpegData(compressionQuality: 0.98), !data.isEmpty else {
                throw ImportError.originalUnavailable
            }
            try data.write(to: output, options: [.withoutOverwriting, .completeFileProtection])
        }
    }

    convenience init(video: URL, root: URL) throws {
        let info = try video.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard video.isFileURL, info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? 0) > 0,
              UTType(filenameExtension: video.pathExtension)?.conforms(to: .movie) == true
        else { throw ImportError.originalUnavailable }
        try self.init(folder: root, name: "VID_\(UUID().uuidString.prefix(10)).\(video.pathExtension)") { output in
            try FileManager.default.copyItem(at: video, to: output)
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct VaultCamera: UIViewControllerRepresentable {
    let mode: VaultCameraMode
    let completion: (Result<CameraDraft?, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let recorder = UIImagePickerController()
        recorder.delegate = context.coordinator
        guard mode.available else {
            DispatchQueue.main.async { completion(.failure(ImportError.originalUnavailable)) }
            return recorder
        }
        recorder.sourceType = .camera
        recorder.mediaTypes = [mode.type.identifier]
        recorder.cameraCaptureMode = mode == .photo ? .photo : .video
        if mode == .video { recorder.videoQuality = .typeHigh }
        return recorder
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    static func dismantleUIViewController(_ controller: UIImagePickerController, coordinator: Coordinator) {
        controller.delegate = nil
        coordinator.cancel()
    }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: VaultCamera
        private var work: Task<Void, Never>?

        init(parent: VaultCamera) { self.parent = parent }

        func cancel() { work?.cancel(); work = nil }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            cancel()
            parent.completion(.success(nil))
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard work == nil else { return }
            let folder = MediaImportService.importSession
            let image = info[.originalImage] as? UIImage
            let url = info[.mediaURL] as? URL
            let mode = parent.mode
            work = Task { @MainActor [weak self] in
                do {
                    let draft = try await vaultWork {
                        if mode == .photo, let image { return try CameraDraft(image: image, root: folder) }
                        if mode == .video, let url { return try CameraDraft(video: url, root: folder) }
                        throw ImportError.originalUnavailable
                    }
                    if !Task.isCancelled { self?.parent.completion(.success(draft)) }
                } catch {
                    if !Task.isCancelled { self?.parent.completion(.failure(error)) }
                }
            }
        }
    }
}
