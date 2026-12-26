import AVKit
import QuickLook
import SwiftUI

extension View {
    @ViewBuilder
    func vaultMediaPreview<Preview: View>(
        item: Binding<MediaItem?>,
        @ViewBuilder content: @escaping (MediaItem) -> Preview
    ) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            self
                .sheet(item: item.previewRoute(pdf: false), content: content)
                .fullScreenCover(item: item.previewRoute(pdf: true), content: content)
        } else {
            self.sheet(item: item, content: content)
        }
    }
}

private extension Binding where Value == MediaItem? {
    func previewRoute(pdf: Bool) -> Binding<MediaItem?> {
        Binding(
            get: { wrappedValue?.isPDFDocument == pdf ? wrappedValue : nil },
            set: { selection in
                if selection?.isPDFDocument == pdf || (selection == nil && wrappedValue?.isPDFDocument == pdf) {
                    wrappedValue = selection
                }
            }
        )
    }
}

struct FolderMediaPreviewButton: View {
    let item: MediaItem
    let open: () -> Void
    @EnvironmentObject private var authentication: AuthenticationViewModel
    @State private var thumbnail: UIImage?

    var body: some View {
        Button(action: open) {
            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    item.type.iconColor.opacity(0.12)
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFill()
                    } else {
                        Image(systemName: item.type.iconName)
                            .font(.title2).foregroundStyle(item.type.iconColor)
                    }
                }
                .frame(width: 64, height: 64)
                .clipped()
                Image(systemName: "eye.fill")
                    .font(.caption2).foregroundStyle(.white)
                    .padding(4).background(.black.opacity(0.65), in: Capsule())
                    .padding(3)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "folders.preview") + ", " + item.fullFileName)
        .accessibilityIdentifier("folders.preview.\(item.id)")
        .task(id: item.id) {
            thumbnail = nil
            let generation = authentication.presentationGeneration
            guard authentication.canPresentSensitiveResult(generation) else { return }
            var result: UIImage?
            if let data = item.thumbnailData, let key = authentication.sessionPassword {
                result = await ThumbnailImageLoader.shared.storedImage(for: item.id, data: data, password: key)
            } else if item.fileExtension.lowercased() == ".pdf", item.fileSize <= 8 * 1024 * 1024,
                      let password = authentication.sessionPassword {
                // Avoid decrypting large documents just because their row scrolled into view.
                result = await ThumbnailImageLoader.shared.pdfCover(for: item.id, path: item.encryptedPath, password: password)
            }
            guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else { return }
            thumbnail = result
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in thumbnail = nil }
    }
}

/// Open only the requested original, using the same protected temporary-file path as media playback.
struct FolderMediaPreview: View {
    let item: MediaItem
    var managedProfile: GuestProfile? = nil
    @EnvironmentObject private var authentication: AuthenticationViewModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var guest = GuestModeManager.shared
    @State private var player: AVPlayer?
    @State private var url: URL?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Group {
                if item.isPDFDocument, let url {
                    PDFReaderView(url: url)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("folders.preview.content")
                } else if item.isPDFDocument, managedProfile == nil {
                    ProtectedPDFReaderView(item: item)
                        .id(item.id)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("folders.preview.content")
                } else if item.isLivePhoto, let managedProfile {
                    LivePhotoPlayback(item: item, managedProfile: managedProfile)
                        .accessibilityIdentifier("folders.preview.content")
                } else if item.isLivePhoto || (!guest.canShare && item.type == .photo) {
                    ZoomableImageView(photo: item)
                        .background(.black)
                        .accessibilityIdentifier("folders.preview.content")
                } else if let player {
                    VideoPlayer(player: player)
                        .accessibilityIdentifier("folders.preview.content")
                } else if guest.canShare, let url {
                    QuickLookPreview(url: url)
                        .accessibilityIdentifier("folders.preview.content")
                } else if let message {
                    ContentUnavailableView(message, systemImage: item.type.iconName)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(item.fullFileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.close")) { dismiss() }
                        .accessibilityIdentifier("folders.preview.close")
                }
            }
        }
        .task(id: item.id) {
            guard !item.isLivePhoto else { return }
            guard !item.isPDFDocument || managedProfile != nil else { return }
            // Only hand a file URL to Quick Look when external sharing is allowed.
            if !guest.canShare {
                if item.type == .photo { return }
                if item.type == .document {
                    message = String(localized: "spaces.restrictedPreview")
                    return
                }
            }
            let generation = authentication.presentationGeneration
            guard let password = authentication.sessionPassword,
                  authentication.canPresentSensitiveResult(generation) else { dismiss(); return }
            do {
                let temporary: URL
                if let managedProfile {
                    temporary = try await GuestTransfer.previewFile(item, in: managedProfile, auth: authentication)
                } else {
                    temporary = try await FileStorageService.shared.createDecryptedTempFileAsync(
                        path: item.encryptedPath, password: password, preferredExtension: item.fileExtension
                    )
                }
                guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else {
                    try? FileManager.default.removeItem(at: temporary)
                    return
                }
                if item.isPDFDocument {
                    url = temporary
                } else if !guest.canShare || (managedProfile != nil && (item.type == .video || item.type == .audio)) {
                    let local = AVPlayer(url: temporary)
                    local.allowsExternalPlayback = false
                    player = local
                    url = temporary
                } else if QLPreviewController.canPreview(temporary as NSURL) {
                    url = temporary
                } else {
                    try? FileManager.default.removeItem(at: temporary)
                    message = String(localized: "filePreview.unsupported")
                }
            } catch {
                guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else { return }
                message = String(localized: "filePreview.error.decrypt")
            }
        }
        .onDisappear(perform: cleanup)
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in cleanup(); dismiss() }
    }

    private func cleanup() {
        player?.pause()
        player = nil
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
    }
}
