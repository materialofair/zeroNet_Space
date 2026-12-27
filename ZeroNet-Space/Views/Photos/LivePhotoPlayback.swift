import AVKit
import PhotosUI
import SwiftUI

/// The two resources are cleartext only for the lifetime of this presentation.
/// A dedicated process-owned folder also lets startup cleanup recover from a crash.
nonisolated final class LivePhotoFiles: Sendable {
    private let folder: URL
    let photo: URL
    let movie: URL

    init(root: URL, source: URL, password: String?, size: Int64) throws {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.protectionKey: FileProtectionType.complete])
        do {
            let package: URL
            if let password {
                package = directory.appendingPathComponent("pair")
                try EncryptionService.shared.decryptFile(inputURL: source, to: package, password: password,
                                                         isCancelled: { Task.isCancelled })
            } else {
                package = source
            }
            guard let count = try package.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  count == size
            else { throw LivePhotoPair.Problem.incomplete }
            var used = ExportService.Names()
            let result = try LivePhotoPair.extract(package, named: "Live", in: directory, used: &used)
            if password != nil { try files.removeItem(at: package) }
            folder = directory
            photo = result.photo
            movie = result.movie
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

struct LivePhotoControl: View {
    let item: MediaItem
    @State private var playing = false

    var body: some View {
        Button { playing = true } label: {
            Label(String(localized: "live.play"), systemImage: "livephoto.play")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 13).padding(.vertical, 9)
                .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white)
        }
        .accessibilityIdentifier("live.play")
        .fullScreenCover(isPresented: $playing) {
            NavigationStack {
                LivePhotoPlayback(item: item)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "common.close")) { playing = false }
                                .accessibilityIdentifier("live.close")
                        }
                    }
            }
            .preferredColorScheme(.dark)
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in playing = false }
    }
}

struct LivePhotoPlayback: View {
    let item: MediaItem
    var managedProfile: GuestProfile? = nil
    @EnvironmentObject private var auth: AuthenticationViewModel
    @State private var files: LivePhotoFiles?
    @State private var request: PHLivePhotoRequestID?
    @State private var token = UUID()
    @State private var live: PHLivePhoto?
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var replay = 0
    @State private var confirmSave = false
    @State private var saving = false
    @State private var saveResult: String?
    @ObservedObject private var guest = GuestModeManager.shared

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let live {
                NativeLiveView(photo: live, replay: replay)
            } else if let player {
                VideoPlayer(player: player).accessibilityIdentifier("live.movie")
            } else if failed {
                ContentUnavailableView(String(localized: "live.incomplete"), systemImage: "livephoto.slash")
                    .foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
        }
        .navigationTitle(String(localized: "live.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if live != nil, managedProfile == nil, guest.isOwnerMode, guest.canShare {
                ToolbarItem(placement: .primaryAction) {
                    Button { confirmSave = true } label: {
                        Label(String(localized: "live.save"), systemImage: "square.and.arrow.down")
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("live.save")
                }
            }
            if live != nil || player != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        replay += 1
                        player?.seek(to: .zero)
                        player?.play()
                    } label: { Label(String(localized: "live.play"), systemImage: "arrow.counterclockwise") }
                    .accessibilityIdentifier("live.replay")
                }
            }
        }
        .alert(String(localized: "live.save"), isPresented: $confirmSave) {
            Button(String(localized: "common.cancel"), role: .cancel) {}
            Button(String(localized: "live.save")) { Task { await saveCopy() } }
        } message: { Text(String(localized: "live.copyWarning")) }
        .alert(String(localized: "live.title"), isPresented: Binding(
            get: { saveResult != nil }, set: { if !$0 { saveResult = nil } }
        )) {
            Button(String(localized: "common.ok")) {}
        } message: { Text(saveResult ?? "") }
        .task(id: item.id) { await open() }
        .onDisappear(perform: close)
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in close() }
    }

    private func open() async {
        close()
        failed = false
        let current = token
        let generation = auth.presentationGeneration
        guard let key = auth.sessionPassword, auth.canPresentSensitiveResult(generation),
              item.isLivePhoto, item.fileSize > 0, item.fileSize <= LivePhotoPair.maximumSize else {
            failed = true
            return
        }
        do {
            let root = MediaImportService.importSession
            let size = item.fileSize
            let prepared: LivePhotoFiles
            if let managedProfile {
                let url = try await GuestTransfer.previewFile(item, in: managedProfile, auth: auth)
                defer { try? FileManager.default.removeItem(at: url) }
                prepared = try await vaultWork {
                    try LivePhotoFiles(root: root, source: url, password: nil, size: size)
                }
            } else {
                let source = FileStorageService.shared.getFileURL(for: item.encryptedPath)
                prepared = try await vaultWork {
                    try LivePhotoFiles(root: root, source: source, password: key, size: size)
                }
            }
            guard !Task.isCancelled, current == token, auth.canPresentSensitiveResult(generation) else { return }
            files = prepared
            request = PHLivePhoto.request(withResourceFileURLs: [prepared.photo, prepared.movie],
                                            placeholderImage: nil, targetSize: .zero, contentMode: .aspectFit) { value, info in
                guard info[PHLivePhotoInfoIsDegradedKey] as? Bool != true else { return }
                Task { @MainActor in
                    guard current == token, let files, auth.canPresentSensitiveResult(generation) else { return }
                    request = nil
                    if let value {
                        live = value
                    } else {
                        // Older encoders can omit metadata that PhotoKit requires.
                        // Play the supplied movie in-app without exporting it.
                        let asset = AVURLAsset(url: files.movie)
                        let playable = try? await asset.load(.isPlayable)
                        guard current == token, auth.canPresentSensitiveResult(generation) else { return }
                        guard playable == true else { failed = true; return }
                        let local = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                        local.allowsExternalPlayback = false
                        player = local
                        local.play()
                    }
                }
            }
        } catch {
            guard !Task.isCancelled, current == token, auth.canPresentSensitiveResult(generation) else { return }
            failed = true
        }
    }

    /// Use add-only access. Keep the resources alive until Photos has copied
    /// them and check the same owner session again after the system prompt.
    private func saveCopy() async {
        let current = token
        let generation = auth.presentationGeneration
        func allowed() -> Bool {
            !Task.isCancelled && current == token && managedProfile == nil && guest.canShare
                && guest.isOwnerMode && auth.canPresentSensitiveResult(generation)
        }
        guard allowed(), let files, live != nil, !saving else { return }
        saving = true
        defer { if current == token { saving = false } }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard allowed() else { return }
        guard status == .authorized || status == .limited else {
            saveResult = String(localized: "live.denied")
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: files.photo, options: nil)
                request.addResource(with: .pairedVideo, fileURL: files.movie, options: nil)
            }
            if allowed() { saveResult = String(localized: "live.saved") }
        } catch {
            if allowed() { saveResult = String(localized: "export.failed") }
        }
    }

    private func close() {
        token = UUID()
        confirmSave = false
        saving = false
        saveResult = nil
        if let request { PHLivePhoto.cancelRequest(withRequestID: request) }
        request = nil
        live = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        files = nil
    }
}

private struct NativeLiveView: UIViewRepresentable {
    let photo: PHLivePhoto
    let replay: Int

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        var played: Int?
        func livePhotoView(_ livePhotoView: PHLivePhotoView, willBeginPlaybackWith style: PHLivePhotoViewPlaybackStyle) {
            if style == .full { livePhotoView.accessibilityIdentifier = "live.started" }
        }
    }

    func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .scaleAspectFit
        view.delegate = context.coordinator
        view.isAccessibilityElement = true
        view.accessibilityLabel = String(localized: "live.title")
        view.accessibilityTraits = .image
        view.livePhoto = photo
        return view
    }

    func updateUIView(_ view: PHLivePhotoView, context: Context) {
        if context.coordinator.played != replay {
            context.coordinator.played = replay
            DispatchQueue.main.async { [weak view] in view?.startPlayback(with: .full) }
        }
    }

    static func dismantleUIView(_ view: PHLivePhotoView, coordinator: Coordinator) {
        view.delegate = nil
        view.stopPlayback()
        view.livePhoto = nil
    }
}
