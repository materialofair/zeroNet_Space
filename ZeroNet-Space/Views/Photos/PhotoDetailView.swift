//
//  PhotoDetailView.swift
//  ZeroNet-Space
//
//  相片详细预览视图
//  支持缩放、滑动切换、手势交互
//

import SwiftUI

struct PhotoDetailView: View {

    // MARK: - Properties

    let photo: MediaItem

    @EnvironmentObject var authViewModel: AuthenticationViewModel
    @Environment(\.dismiss) private var dismiss

    // 本地副本：删除成功后先从数组移除，避免 dismiss 动画期间渲染已删除的对象
    @ObservedObject private var guest = GuestModeManager.shared
    @State private var pendingOperation: GuestDeletion?
    @State private var photos: [MediaItem]
    @State private var currentIndex: Int
    @State private var showControls = true
    @State private var showDeleteAlert = false
    @State private var isExporting = false
    @State private var exportedURLs: [URL] = []
    @State private var exportRequestID = UUID()
    @State private var showShareSheet = false
    @State private var privacyPhoto: MediaItem?
    @State private var exportError: String?
    @State private var showExportError = false

    // MARK: - Initialization

    init(photo: MediaItem, allPhotos: [MediaItem]) {
        self.photo = photo
        _photos = State(initialValue: allPhotos)

        // 找到当前图片的索引
        if let index = allPhotos.firstIndex(where: { $0.id == photo.id }) {
            _currentIndex = State(initialValue: index)
        } else {
            _currentIndex = State(initialValue: 0)
        }
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            // 黑色背景
            Color.black
                .ignoresSafeArea()

            // 图片浏览器
            TabView(selection: $currentIndex) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                    ZoomableImageView(photo: photo)
                        .environmentObject(authViewModel)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            // 顶部控制栏
            VStack {
                topBar
                Spacer()
            }
            .opacity(showControls ? 1 : 0)
            .animation(.easeInOut(duration: 0.2), value: showControls)

            // 底部信息栏
            if let current = currentPhoto {
                VStack {
                    Spacer()
                    bottomBar(for: current)
                }
                .opacity(showControls ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: showControls)
            }
        }
        .statusBar(hidden: !showControls)
        .onTapGesture {
            withAnimation {
                showControls.toggle()
            }
        }
        .guestDeletionConfirmation($pendingOperation)
        .alert(String(localized: "photo.delete.confirmTitle"), isPresented: $showDeleteAlert) {
            Button(String(localized: "common.cancel"), role: .cancel) {}
            Button(String(localized: "common.delete"), role: .destructive) {
                if let photo = currentPhoto {
                    pendingOperation = GuestDeletion(ids: [photo.id]) {
                        photos.removeAll()
                        dismiss()
                    }
                }
            }
        } message: {
            Text(GuestDeletion.message(String(localized: "photo.delete.confirmMessage")))
        }
        .alert(String(localized: "export.failed"), isPresented: $showExportError) {
            Button(String(localized: "common.ok"), role: .cancel) {}
        } message: {
            Text(exportError ?? String(localized: "common.unknownError"))
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            exportRequestID = UUID()
            showShareSheet = false
            privacyPhoto = nil
            ExportService.shared.cleanupExportedFiles(exportedURLs)
            exportedURLs.removeAll()
        }
        .onDisappear { exportRequestID = UUID() }
        .fullScreenCover(item: $privacyPhoto) { item in
            if guest.canShare {
                PrivacyCopyView(photo: item)
                    .environmentObject(authViewModel)
            }
        }
        .sheet(
            isPresented: $showShareSheet,
            onDismiss: {
                ExportService.shared.cleanupExportedFiles(exportedURLs)
                exportedURLs.removeAll()
            }
        ) {
            if guest.canShare { ShareSheet(items: exportedURLs) }
        }
        .loadingOverlay(
            isShowing: isExporting, message: String(localized: "photo.decrypting")
        )
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack {
            // 关闭按钮
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.title3)
                    .fontWeight(.semibold)
                    .foregroundColor(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.6))
                    .clipShape(Circle())
            }

            .accessibilityLabel(String(localized: "common.close"))
            .accessibilityIdentifier("xmark")

            Spacer()

            // 操作按钮
            HStack(spacing: 16) {
                if guest.canShare {
                    // 分享按钮
                    Button {
                        sharePhoto()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.title3)
                            .foregroundColor(isExporting ? .gray.opacity(0.6) : .white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.6))
                            .clipShape(Circle())
                    }
                    .disabled(isExporting)
                    .accessibilityLabel(String(localized: "common.share"))
                    .accessibilityIdentifier("square.and.arrow.up")
                }

                // 删除按钮
                Button(role: .destructive) {
                    showDeleteAlert = true
                } label: {
                    Image(systemName: "trash")
                        .font(.title3)
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.red.opacity(0.8))
                        .clipShape(Circle())
                }
                .accessibilityLabel(String(localized: "common.delete"))
                .accessibilityIdentifier("trash")
            }
        }
        .padding()
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.6), Color.clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
    }

    // MARK: - Bottom Bar

    private func bottomBar(for photo: MediaItem) -> some View {
        VStack(spacing: 12) {
            if guest.canShare {
                Button {
                    privacyPhoto = photo
                } label: {
                    Label(String(localized: "mask.title"), systemImage: "eye.slash")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(Color.black.opacity(0.72), in: Capsule())
                }
                .disabled(isExporting)
                .accessibilityIdentifier("mask.open")
            }
            // 文件信息
            VStack(spacing: 4) {
                Text(photo.fileName)
                    .font(.headline)
                    .foregroundColor(.white)
                    .lineLimit(1)

                HStack(spacing: 16) {
                    // 文件大小
                    Label(
                        formatFileSize(photo.fileSize),
                        systemImage: "doc"
                    )

                    // 创建日期
                    Label(
                        formatDate(photo.createdAt),
                        systemImage: "calendar"
                    )
                }
                .font(.caption)
                .foregroundColor(.white.opacity(0.8))
            }

            // 页码指示器
            if photos.count > 1 {
                Text("\(currentIndex + 1) / \(photos.count)")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.6))
                    .padding(.top, 4)
            }

            // 手势提示
            Text(String(localized: "photo.gestureHint"))
                .font(.caption2)
                .foregroundColor(.white.opacity(0.45))
                .padding(.top, 2)
        }
        .padding()
        .background(
            LinearGradient(
                colors: [Color.clear, Color.black.opacity(0.6)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    // MARK: - Computed Properties

    private var currentPhoto: MediaItem? {
        guard photos.indices.contains(currentIndex) else {
            return photos.first
        }
        return photos[currentIndex]
    }

    // MARK: - Methods

    private func sharePhoto() {
        guard guest.canShare, !isExporting else { return }
        guard let item = currentPhoto else { return }

        guard let password = authViewModel.sessionPassword, !password.isEmpty else {
            exportError = String(localized: "photo.error.noPassword")
            showExportError = true
            return
        }

        isExporting = true

        let generation = authViewModel.presentationGeneration
        let requestID = UUID()
        exportRequestID = requestID
        ExportService.shared.exportItems([item], password: password) { result in
            guard guest.canShare, authViewModel.canPresentSensitiveResult(generation), exportRequestID == requestID else {
                if case .success(let urls) = result { ExportService.shared.cleanupExportedFiles(urls) }
                return
            }
            switch result {
            case .success(let urls):
                exportedURLs = urls
                showShareSheet = true
            case .failure(let error):
                exportError = error.localizedDescription
                showExportError = true
            }

            isExporting = false
        }
    }

    private func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

// MARK: - Zoomable Image View

struct ZoomableImageView: View {
    let photo: MediaItem

    @EnvironmentObject var authViewModel: AuthenticationViewModel
    @State private var loadedImage: UIImage?
    @State private var isLoading = false
    @State private var loadError: String?
    // 缩放/平移状态归每页私有，避免翻页时把上一张的缩放带到下一张
    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastScale: CGFloat = 1.0
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image = loadedImage {
                    // 显示加载的图片
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .accessibilityLabel(String(localized: "mediaType.photo"))
                        .accessibilityIdentifier("vault.photo.loaded")
                } else if isLoading {
                    // 加载中
                    ProgressView()
                        .scaleEffect(1.5)
                        .tint(.white)
                } else if let error = loadError {
                    // 加载失败
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 60))
                            .foregroundColor(.red)
                        Text(String(localized: "media.loadFailed"))
                            .font(.headline)
                            .foregroundColor(.white)
                        Text(error)
                            .font(.caption)
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)

                        // 重试按钮
                        Button {
                            Task { await loadImage() }
                        } label: {
                            Label(
                                String(localized: "common.retry"),
                                systemImage: "arrow.clockwise")
                                .font(.headline)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.2))
                                .foregroundColor(.white)
                                .cornerRadius(10)
                        }
                    }
                } else {
                    // 初始占位
                    Rectangle()
                        .fill(Color.gray.opacity(0.2))
                        .overlay {
                            Image(systemName: "photo")
                                .font(.system(size: 80))
                                .foregroundColor(.gray)
                        }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .scaleEffect(scale)
            .offset(offset)
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        let delta = value / lastScale
                        lastScale = value
                        scale *= delta

                        // 限制缩放范围
                        scale = min(max(scale, 1.0), 5.0)
                    }
                    .onEnded { _ in
                        lastScale = 1.0

                        // 如果缩放小于1，重置
                        if scale < 1.0 {
                            withAnimation(.spring()) {
                                scale = 1.0
                                offset = .zero
                                lastOffset = .zero
                            }
                        } else {
                            // 缩放结束后把偏移收敛到放大图像的边界内
                            offset = clampedOffset(offset, containerSize: geometry.size)
                            lastOffset = offset
                        }
                    }
            )
            // 平移手势只在放大(scale > 1)时挂载；
            // 未放大时不挂载，把左右滑动让给外层 TabView 完成翻页，
            // 否则 DragGesture 会抢占页面切换手势导致无法左右滑动
            .simultaneousGesture(
                scale > 1.0
                    ? AnyGesture(
                        DragGesture()
                            .onChanged { value in
                                let proposed = CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height
                                )
                                offset = clampedOffset(proposed, containerSize: geometry.size)
                            }
                            .onEnded { _ in
                                lastOffset = offset
                            }
                    )
                    : nil
            )
            .onTapGesture(count: 2) {
                // 双击缩放
                withAnimation(.spring()) {
                    if scale > 1.0 {
                        scale = 1.0
                        offset = .zero
                        lastOffset = .zero
                    } else {
                        scale = 2.0
                    }
                }
            }
            .task {
                await loadImage()
            }
            .overlay(alignment: .topLeading) {
                if photo.isLivePhoto, loadedImage != nil {
                    LivePhotoControl(item: photo)
                        .padding(.leading, 16)
                        .padding(.top, min(112, geometry.size.height * 0.23))
                }
            }
        }
    }

    /// 将平移偏移限制在放大图像的边界内，避免图片被拖出屏幕
    private func clampedOffset(_ proposed: CGSize, containerSize: CGSize) -> CGSize {
        guard scale > 1.0, let image = loadedImage else {
            return .zero
        }

        // 图片按 aspectFit 显示在容器内，先算出未缩放的显示尺寸
        let imageAspect = image.size.width / image.size.height
        let containerAspect = containerSize.width / containerSize.height
        let displayedSize: CGSize
        if imageAspect >= containerAspect {
            displayedSize = CGSize(
                width: containerSize.width,
                height: containerSize.width / imageAspect)
        } else {
            displayedSize = CGSize(
                width: containerSize.height * imageAspect,
                height: containerSize.height)
        }

        // 缩放后超出容器的部分就是允许平移的范围
        let scaledWidth = displayedSize.width * scale
        let scaledHeight = displayedSize.height * scale
        let maxX = max(0, (scaledWidth - containerSize.width) / 2)
        let maxY = max(0, (scaledHeight - containerSize.height) / 2)

        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY))
    }

    private func loadImage() async {
        let generation = authViewModel.presentationGeneration
        isLoading = true
        loadError = nil

        do {
            let image = try await MediaLoaderService.shared.loadImage(
                from: photo,
                password: authViewModel.sessionPassword ?? ""
            )
            await MainActor.run {
                guard authViewModel.canPresentSensitiveResult(generation), !Task.isCancelled else { return }
                self.loadedImage = image
                self.isLoading = false
            }
        } catch {
            await MainActor.run {
                self.loadError = error.localizedDescription
                self.isLoading = false
            }
        }
    }
}

// MARK: - Preview

#Preview {
    let samplePhoto = MediaItem(
        fileName: "sample.jpg",
        fileExtension: "jpg",
        fileSize: 1_024_000,
        type: .photo,
        encryptedPath: "/path/to/file"
    )

    return PhotoDetailView(photo: samplePhoto, allPhotos: [samplePhoto])
        .environmentObject(AuthenticationViewModel())
}
