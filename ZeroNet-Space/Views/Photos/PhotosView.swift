//
//  PhotosView.swift
//  ZeroNet-Space
//
//  相片视图
//  网格展示所有图片，支持预览、缩放、搜索和批量选择
//

import SwiftData
import SwiftUI

struct PhotosView: View {
    @Environment(\.vaultUsesSidebar) private var usesSidebar

    // MARK: - Environment

    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject var authViewModel: AuthenticationViewModel

    // 只查询图片类型的媒体
    @Query(
        filter: #Predicate<MediaItem> { item in
            item.typeRawValue == "photo"
        },
        sort: \MediaItem.createdAt,
        order: .reverse
    )
    private var storedPhotos: [MediaItem]
    private var folders = MediaFolderScope()

    // MARK: - State

    @ObservedObject private var settings = AppSettings.shared
    @Query private var libraryFolders: [VaultFolder]
    private var canAccess: Bool {
        authViewModel.isAuthenticated && guestModeManager.hasLibraryAccess && GuestWorkspace.permits(modelContext.container)
    }
    @EnvironmentObject private var guestModeManager: GuestModeManager
    @State private var pendingOperation: GuestDeletion?
    @State private var importRequest: MediaImportRequest?
    @State private var exportScope: MediaExportScope?
    @State private var selectedPhoto: MediaItem?
    @State private var photoToDelete: MediaItem?
    @State private var search = MediaNameSearch()
    @State private var isSelectionMode = false
    @State private var selectedPhotoIDs: Set<UUID> = []
    @State private var batchPhotosToDelete: [MediaItem] = []
    @State private var showBatchDeleteConfirmation = false

    // MARK: - Constants

    @Environment(\.dynamicTypeSize) private var typeSize

    // MARK: - Body

    var body: some View {
        let visible = search.results(in: storedPhotos, type: .photo, owner: canAccess,
                                     foldersEnabled: folders.isEnabled, folderID: folders.folderID, showAll: folders.section == .all,
                                     sort: settings.sortOrder)
        let paths = search.paths(in: libraryFolders, module: .photo, enabled: canAccess && folders.isEnabled,
                                 showAll: folders.section == .all)
        let selected: [MediaItem] = selectedPhotoIDs.isEmpty ? [] : visible.filter { selectedPhotoIDs.contains($0.id) }
        return NavigationStack {
            VStack(spacing: 0) {
                if canAccess && folders.isEnabled && folders.section != .all {
                    MediaSearchHeader(search: $search, paths: paths)
                }
                if visible.isEmpty {
                    MediaLibraryEmptyState(photo: true, owner: canAccess, hasOtherItems: canAccess && !storedPhotos.isEmpty,
                                           folderAction: folders.emptyAction(hasOtherItems: canAccess && !storedPhotos.isEmpty),
                                           search: $search, request: $importRequest)
                } else {
                    photoGridView(visible, paths: paths)
                }
            }
            .mediaFolderNavigation(.photo, scope: folders, media: storedPhotos,
                                   filtering: search.presented, hidingBar: isSelectionMode,
                                   onImported: { search = MediaNameSearch() }) {
                search.acrossFolders = true
                resetSelection()
            }
            .toolbar(usesSidebar ? .hidden : .automatic, for: .tabBar)
            .navigationTitle(String(localized: "photos.title"))
            .vaultRestoreDestination()
            .searchable(
                text: $search.text, isPresented: $search.presented,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: Text(String(localized: "gallery.search.placeholder"))
            )
            .toolbar {
                if canAccess && !isSelectionMode {
                    ToolbarItem(placement: .topBarLeading) { VaultSearchButton() }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    if isSelectionMode && !visible.isEmpty {
                        selectAllButton(visible)
                    } else if guestModeManager.canShare && !visible.isEmpty {
                        Button {
                            exportScope = MediaExportScope(visible, type: .photo)
                        } label: {
                            Label(
                                String(localized: "photos.export"),
                                systemImage: "square.and.arrow.up")
                        }
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    if isSelectionMode {
                        cancelButton
                    } else if canAccess {
                        HStack(spacing: 16) {
                            if !visible.isEmpty {
                                selectButton
                            }
                            if guestModeManager.canImport {
                                Button {
                                    importRequest = .init()
                                } label: {
                                    Image(systemName: "plus.circle.fill")
                                        .accessibilityLabel(String(localized: "import.title"))
                                        .font(.title3)
                                        .symbolRenderingMode(.hierarchical)
                                }
                                .accessibilityIdentifier("photos.import")
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isSelectionMode && !selected.isEmpty {
                    batchActionsToolbar(selected)
                }
            }
            .sheet(item: $importRequest) { request in
                ImportButtonsView(folderID: folders.importFolderID, folderModule: .photo,
                              initialSource: request.source, onImportComplete: { _ in })
                .environment(\.modelContext, modelContext)
                .environmentObject(authViewModel)
            }
            .sheet(item: $exportScope) { scope in
                BatchExportView(visibleItemIDs: scope.ids, initialSelection: scope.initialSelection)
                    .environment(\.modelContext, modelContext)
                    .environmentObject(authViewModel)
            }
            .fullScreenCover(item: $selectedPhoto) { photo in
                PhotoDetailView(photo: photo, allPhotos: visible)
                    .environmentObject(authViewModel)
            }
            .guestDeletionConfirmation($pendingOperation)
            .alert(
                String(localized: "photo.delete.confirmTitle"),
                isPresented: Binding(
                    get: { photoToDelete != nil },
                    set: { if !$0 { photoToDelete = nil } }
                ),
                presenting: photoToDelete
            ) { photo in
                Button(String(localized: "common.delete"), role: .destructive) {
                    pendingOperation = GuestDeletion(ids: [photo.id])
                }
                Button(String(localized: "common.cancel"), role: .cancel) {}
            } message: { _ in
                Text(GuestDeletion.message(String(localized: "photo.delete.confirmMessage")))
            }
            .alert(
                String(localized: "photo.delete.confirmTitle"),
                isPresented: $showBatchDeleteConfirmation
            ) {
                Button(String(localized: "common.delete"), role: .destructive) {
                    pendingOperation = GuestDeletion(ids: Set(batchPhotosToDelete.map(\.id)), didRemove: resetSelection)
                }
                Button(String(localized: "common.cancel"), role: .cancel) {}
            } message: {
                let count = batchPhotosToDelete.count
                Text(GuestDeletion.message(String(format: String(localized: "photos.delete.multipleMessage"), count),
                                           count: count))
            }
            .onChange(of: search.text) { _, _ in
                if search.query.isEmpty { search.acrossFolders = true }
                if !search.query.isEmpty { folders.receipt = nil }
                selectedPhotoIDs.removeAll()
            }
            .onChange(of: search.acrossFolders) { _, _ in selectedPhotoIDs.removeAll() }
            .onChange(of: canAccess) { _, active in if !active { resetSession() } }
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in resetSession() }
        }
        .tint(.vaultAccent)
    }

    private func resetSelection() {
        isSelectionMode = false
        selectedPhotoIDs.removeAll()
        selectedPhoto = nil
        photoToDelete = nil
        batchPhotosToDelete = []
        showBatchDeleteConfirmation = false
        exportScope = nil
    }

    private func resetSession() {
        resetSelection()
        search = MediaNameSearch()
        importRequest = nil
    }

    // MARK: - Photo Grid

    static func gridColumns(preferred: Int, width: CGFloat, accessibility: Bool) -> Int {
        let range = AppConstants.gridColumnsRange
        let columns = min(range.upperBound, max(range.lowerBound, preferred))
        return accessibility ? min(columns, AdaptiveVaultLayout.photoColumns(width: width, accessibility: true)) : columns
    }

    private func photoGridView(_ photos: [MediaItem], paths: [UUID: String]) -> some View {
        GeometryReader { geometry in
            let count = Self.gridColumns(preferred: settings.gridColumns, width: geometry.size.width,
                                         accessibility: typeSize.isAccessibilitySize)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: count),
                          alignment: .leading, spacing: 6) {
                    ForEach(photos) { photo in
                        tile(photo, location: search.location(for: photo.folderID, paths: paths))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }

    private func tile(_ photo: MediaItem, location: String?) -> some View {
        let selected = selectedPhotoIDs.contains(photo.id)
        return Button {
            if isSelectionMode { toggleSelection(for: photo) }
            else { selectedPhoto = photo }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                GridItemView(mediaItem: photo, isSelectionMode: isSelectionMode, isSelected: selected)
                if !search.query.isEmpty {
                    Text(photo.fullFileName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let location {
                        Label(location, systemImage: "folder")
                            .font(.caption2)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(photo.isLivePhoto ? String(localized: "live.title") : photo.type.displayName)
        .accessibilityValue(location.map { photo.fileName + ", " + $0 } ?? photo.fileName)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("vault.photo.\(photo.id)")
        .contextMenu {
            if !isSelectionMode {
                folders.moveAction(for: photo)
                folders.assignAction(for: [photo.id])
                Button(role: .destructive) { photoToDelete = photo } label: {
                    Label(String(localized: "common.delete"), systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Toolbar Items

    private var selectButton: some View {
        Button {
            folders.receipt = nil
            isSelectionMode = true
        } label: {
            Text(String(localized: "common.select"))
        }
        .accessibilityIdentifier("folders.select.photo")
    }

    private func selectAllButton(_ filteredPhotos: [MediaItem]) -> some View {
        Button {
            if selectedPhotoIDs.count == filteredPhotos.count {
                selectedPhotoIDs.removeAll()
            } else {
                selectedPhotoIDs = Set(filteredPhotos.map { $0.id })
            }
        } label: {
            Text(
                selectedPhotoIDs.count == filteredPhotos.count
                    ? String(localized: "export.deselectAll")
                    : String(localized: "common.selectAll"))
        }
    }

    private var cancelButton: some View {
        Button {
            isSelectionMode = false
            selectedPhotoIDs.removeAll()
        } label: {
            Text(String(localized: "common.cancel"))
        }
    }

    // MARK: - Batch Actions Toolbar

    private func batchActionsToolbar(_ selected: [MediaItem]) -> some View {
        let count = Text(String(format: String(localized: "gallery.selectedCount"), selected.count))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        return VStack(spacing: 0) {
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    count.fixedSize()
                    Spacer(minLength: 0)
                    selectionActions(selected).fixedSize()
                }
                VStack(spacing: 6) {
                    count
                    selectionActions(selected)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
    }

    private func selectionActions(_ selected: [MediaItem]) -> some View {
        HStack(spacing: 10) {
            if guestModeManager.canShare {
                Button { exportScope = MediaExportScope(selected, type: .photo, preselect: true) } label: {
                    Label(String(localized: "photos.export"), systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("photos.exportSelected")
            }
            folders.assignAction(for: Set(selected.map(\.id)))
            if folders.isEnabled {
                VaultItemMoveButton(module: .photo, media: selected) { result in
                    folders.receipt = result
                    resetSelection()
                }
            }
            Button(role: .destructive) {
                batchPhotosToDelete = selected
                showBatchDeleteConfirmation = true
            } label: {
                Label(String(localized: "common.delete"), systemImage: "trash")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    // MARK: - Methods

    private func toggleSelection(for photo: MediaItem) {
        if selectedPhotoIDs.contains(photo.id) {
            selectedPhotoIDs.remove(photo.id)
        } else {
            selectedPhotoIDs.insert(photo.id)
        }
    }

}

// MARK: - Photo Thumbnail View

struct PhotoThumbnailView: View {
    let photo: MediaItem

    var body: some View {
        Rectangle()
            .fill(Color.gray.opacity(0.2))
            .overlay {
                // TODO: 加载真实的缩略图
                Image(systemName: "photo")
                    .foregroundColor(.gray)
            }
            .clipped()
    }
}

// MARK: - Preview

#Preview {
    PhotosView().vaultPreviewEnvironment()
}
