//
//  VideosView.swift
//  ZeroNet-Space
//
//  视频视图
//  列表展示所有视频，支持播放
//

import AVKit
import SwiftData
import SwiftUI

struct VideosView: View {

    // MARK: - Environment

    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject var authViewModel: AuthenticationViewModel

    // 只查询视频类型的媒体
    @Query(
        filter: #Predicate<MediaItem> { item in
            item.typeRawValue == "video"
        },
        sort: \MediaItem.createdAt,
        order: .reverse
    )
    private var storedVideos: [MediaItem]
    private var folders = MediaFolderScope()

    private var canAccess: Bool {
        authViewModel.isAuthenticated && guestModeManager.hasLibraryAccess && GuestWorkspace.permits(modelContext.container)
    }
    private var videos: [MediaItem] { storedVideos.filter(folders.includes) }

    // MARK: - State

    @EnvironmentObject private var guestModeManager: GuestModeManager
    @State private var pendingOperation: GuestDeletion?
    @State private var importRequest: MediaImportRequest?
    @State private var exportScope: MediaExportScope?
    @State private var selectedVideo: MediaItem?
    @State private var videoToDelete: MediaItem?

    // MARK: - Body

    var body: some View {
        ZStack {
            // 访客模式下始终显示空状态
            if !canAccess || videos.isEmpty {
                emptyStateView
            } else {
                videoListView
            }
        }
        .mediaFolderNavigation(.video, scope: folders, media: storedVideos, visibleMedia: videos, onScopeChange: {
            exportScope = nil
            selectedVideo = nil
            videoToDelete = nil
        })
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if guestModeManager.canShare && !videos.isEmpty && !folders.selecting {
                    Button {
                        exportScope = MediaExportScope(videos, type: .video)
                    } label: {
                        Label(String(localized: "export.title"), systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("video.batchExport")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                if guestModeManager.canImport && !folders.selecting {
                    Button {
                        importRequest = .init()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                                    .accessibilityLabel(String(localized: "import.title"))
                            .font(.title3)
                            .symbolRenderingMode(.hierarchical)
                    }
                }
            }
        }
        .sheet(item: $exportScope) { scope in
            BatchExportView(visibleItemIDs: scope.ids)
        }
        .sheet(item: $importRequest) { request in
            ImportButtonsView(folderID: folders.importFolderID, folderModule: .video,
                              initialSource: request.source, onImportComplete: { _ in })
            .environment(\.modelContext, modelContext)
            .environmentObject(authViewModel)
        }
        .fullScreenCover(item: $selectedVideo) { video in
            VideoPlayerView(video: video)
        }
        .guestDeletionConfirmation($pendingOperation)
        .alert(
            String(localized: "video.delete.confirmTitle"),
            isPresented: Binding(
                get: { videoToDelete != nil },
                set: { if !$0 { videoToDelete = nil } }
            ),
            presenting: videoToDelete
        ) { video in
            Button(String(localized: "common.delete"), role: .destructive) {
                pendingOperation = GuestDeletion(ids: [video.id])
            }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: { _ in
            Text(GuestDeletion.message(String(localized: "video.delete.confirmMessage")))
        }
        .tint(.vaultAccent)
        .onChange(of: canAccess) { _, active in if !active { resetSession() } }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in resetSession() }
    }

    private func resetSession() {
        importRequest = nil
        exportScope = nil
        selectedVideo = nil
        videoToDelete = nil
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        let action = canAccess ? folders.emptyAction(hasOtherItems: !storedVideos.isEmpty) : nil
        return VaultEmptyState(icon: action != nil ? "folder" : "play.rectangle",
                        title: action?.title ?? String(localized: "videos.empty.title"),
                        hint: guestModeManager.canImport ? String(localized: "library.emptyHint") : nil) {
            action
            if guestModeManager.canImport && !folders.selecting {
                MediaImportChoices(includePhotos: true, request: $importRequest)
            }
        }
    }

    // MARK: - Video List

    private var videoListView: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 16) {
                ForEach(videos) { video in
                    if folders.selecting {
                        folders.selectable(video.id) { VideoCardView(video: video) }
                            .accessibilityLabel(video.fileName)
                    } else {
                        Button { selectedVideo = video } label: {
                            VideoCardView(video: video)
                        }
                            .buttonStyle(.plain)
                            .accessibilityLabel(video.type.displayName)
                            .accessibilityValue(video.fileName)
                            .contextMenu {
                                folders.moveAction(for: video)
                                folders.assignAction(for: [video.id])
                                Button(role: .destructive) {
                                    videoToDelete = video
                                } label: {
                                    Label(String(localized: "common.delete"), systemImage: "trash")
                                }
                            }
                    }
                }
            }
            .padding()
        }
    }

}

// MARK: - Video Card View

struct VideoCardView: View {
    let video: MediaItem
    @EnvironmentObject private var auth: AuthenticationViewModel
    @State private var thumbnailImage: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 视频缩略图
            ZStack {
                // 缩略图或占位背景
                if let thumbnailImage {
                    Image(uiImage: thumbnailImage)
                        .resizable()
                        .aspectRatio(16 / 9, contentMode: .fill)
                        .clipped()
                } else {
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [.pink.opacity(0.3), .orange.opacity(0.3)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .aspectRatio(16 / 9, contentMode: .fit)
                }

                // 播放图标
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 50))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.3), radius: 10)

                // 时长标签（右下角）
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(video.formattedDuration ?? "00:00")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.7))
                            .cornerRadius(6)
                            .padding(8)
                    }
                }
            }

            // 视频信息
            VStack(alignment: .leading, spacing: 6) {
                Text(video.fileName)
                    .font(.headline)
                    .lineLimit(1)

                HStack {
                    Label(
                        formatFileSize(video.fileSize),
                        systemImage: "doc"
                    )

                    Spacer()

                    Text(formatDate(video.createdAt))
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
            .padding()
        }
        .background(Color(.systemBackground))
        .cornerRadius(12)
        .shadow(color: .black.opacity(0.1), radius: 5, x: 0, y: 2)
        .task(id: video.id) {
            let generation = auth.presentationGeneration
            guard let thumbnailData = video.thumbnailData, let key = auth.sessionPassword,
                  auth.canPresentSensitiveResult(generation) else { return }
            let image = await ThumbnailImageLoader.shared.storedImage(
                for: video.id, data: thumbnailData, password: key
            )
            guard !Task.isCancelled, auth.canPresentSensitiveResult(generation) else { return }
            thumbnailImage = image
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in thumbnailImage = nil }
    }

    private func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }
}

// MARK: - Preview

#Preview {
    VideosView().vaultPreviewEnvironment()
}
