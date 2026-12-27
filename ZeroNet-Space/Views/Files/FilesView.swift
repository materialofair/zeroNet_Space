//
//  FilesView.swift
//  ZeroNet-Space
//
//  文件视图
//  管理和预览各种文件类型（PDF、文本等）
//

import SwiftData
import SwiftUI

struct FilesView: View {
    @Environment(\.vaultUsesSidebar) private var usesSidebar

    // MARK: - Environment

    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject var authViewModel: AuthenticationViewModel

    // 只查询文件类型的媒体
    @Query(
        filter: #Predicate<MediaItem> { item in
            item.typeRawValue == "document"
        },
        sort: \MediaItem.createdAt,
        order: .reverse
    )
    private var storedFiles: [MediaItem]

    @Query private var libraryFolders: [VaultFolder]
    private var folders = MediaFolderScope()
    private var canAccess: Bool {
        authViewModel.isAuthenticated && guestModeManager.hasLibraryAccess && GuestWorkspace.permits(modelContext.container)
    }

    // MARK: - State

    @EnvironmentObject private var guestModeManager: GuestModeManager
    @State private var pendingOperation: GuestDeletion?
    @State private var importRequest: MediaImportRequest?
    @State private var exportScope: MediaExportScope?
    @State private var selectedFile: MediaItem?
    @State private var search = MediaNameSearch()
    @State private var fileToDelete: MediaItem?

    // MARK: - Body

    var body: some View {
        let visible = search.results(in: storedFiles, type: .document, owner: canAccess,
                                     foldersEnabled: folders.isEnabled, folderID: folders.folderID, showAll: folders.section == .all)
        let paths = search.paths(in: libraryFolders, module: .document, enabled: canAccess && folders.isEnabled,
                                 showAll: folders.section == .all)
        return NavigationStack {
            VStack(spacing: 0) {
                if canAccess && folders.isEnabled && folders.section != .all {
                    MediaSearchHeader(search: $search, paths: paths)
                }
                if visible.isEmpty {
                    let others = canAccess && storedFiles.contains { $0.type == .document }
                    MediaLibraryEmptyState(photo: false, owner: canAccess, hasOtherItems: others,
                                           folderAction: folders.emptyAction(hasOtherItems: others),
                                           search: $search, request: $importRequest)
                } else {
                    fileListView(visible, paths: paths)
                }
            }
            .mediaFolderNavigation(.document, scope: folders, media: storedFiles,
                                   visibleMedia: visible, filtering: search.presented,
                                   onImported: { search = MediaNameSearch() }) {
                search.acrossFolders = true
                exportScope = nil
                selectedFile = nil
                fileToDelete = nil
            }
            .toolbar(usesSidebar ? .hidden : .automatic, for: .tabBar)
            .navigationTitle(String(localized: "files.title"))
            .vaultRestoreDestination()
            .searchable(text: $search.text, isPresented: $search.presented,
                        prompt: Text(String(localized: "gallery.search.placeholder")))
            .toolbar {
                if canAccess && !folders.selecting {
                    ToolbarItem(placement: .topBarLeading) { VaultSearchButton() }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    if guestModeManager.canShare && !visible.isEmpty && !folders.selecting {
                        Button {
                            exportScope = MediaExportScope(visible, type: .document)
                        } label: {
                            Label(String(localized: "common.export"), systemImage: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("files.export")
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
                    .environment(\.modelContext, modelContext)
                    .environmentObject(authViewModel)
            }
            .sheet(item: $importRequest) { request in
                ImportButtonsView(folderID: folders.importFolderID, folderModule: .document,
                              initialSource: request.source, onImportComplete: { _ in })
                .environment(\.modelContext, modelContext)
                .environmentObject(authViewModel)
            }
            .vaultMediaPreview(item: $selectedFile) { file in
                NavigationStack {
                    // 翻页容器：在多个文件之间左右滑动切换预览
                    FilePagerView(files: visible, initialFile: file)
                }
                .environment(\.modelContext, modelContext)
                .environmentObject(authViewModel)
            }
            .guestDeletionConfirmation($pendingOperation)
            .alert(
                String(localized: "media.delete.title"),
                isPresented: Binding(
                    get: { fileToDelete != nil },
                    set: { if !$0 { fileToDelete = nil } }
                ),
                presenting: fileToDelete
            ) { file in
                Button(String(localized: "common.delete"), role: .destructive) {
                    pendingOperation = GuestDeletion(ids: [file.id])
                }
                Button(String(localized: "common.cancel"), role: .cancel) {}
            } message: { _ in
                Text(GuestDeletion.message(String(localized: "media.delete.confirmation")))
            }
            .onChange(of: search.text) { _, _ in
                if search.query.isEmpty { search.acrossFolders = true }
                if !search.query.isEmpty { folders.receipt = nil }
            }
            .onChange(of: canAccess) { _, active in if !active { resetSession() } }
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in resetSession() }
        }
        .tint(.vaultAccent)
    }

    private func resetSession() {
        search = MediaNameSearch()
        exportScope = nil
        importRequest = nil
        selectedFile = nil
        fileToDelete = nil
    }

    // MARK: - File List

    private func fileListView(_ files: [MediaItem], paths: [UUID: String]) -> some View {
        List {
            ForEach(files) { file in
                if folders.selecting {
                    folders.selectable(file.id) {
                        FileRowView(file: file, location: search.location(for: file.folderID, paths: paths))
                    }
                } else {
                    FileRowView(file: file, location: search.location(for: file.folderID, paths: paths))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedFile = file
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { selectedFile = file }
                        .contextMenu {
                            folders.moveAction(for: file)
                            folders.assignAction(for: [file.id])
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                fileToDelete = file
                            } label: {
                                Label(String(localized: "common.delete"), systemImage: "trash")
                            }
                            folders.moveAction(for: file)
                        }
                }
            }
        }
        .listStyle(.insetGrouped)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
    }

}

// MARK: - File Row View

struct FileRowView: View {
    let file: MediaItem
    var location: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            // 文件类型图标
            fileIcon
                .font(.title2)
                .foregroundStyle(fileIconGradient)
                .frame(width: 44, height: 44)
                .background(fileIconGradient.opacity(0.1))
                .cornerRadius(10)

            // 文件信息
            VStack(alignment: .leading, spacing: 4) {
                Text(file.fileName)
                    .font(.headline)
                    .lineLimit(2)
                    .truncationMode(.middle)

                if let location {
                    Label(location, systemImage: "folder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }

                HStack(spacing: 12) {
                    Text(file.fileExtension.uppercased())
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(fileIconGradient)
                        .cornerRadius(6)

                    Text(formatFileSize(file.fileSize))
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Spacer()

                    Text(formatDate(file.createdAt))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            // 箭头
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var fileIcon: Image {
        let ext = file.fileExtension.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        switch ext {
        case "pdf":
            return Image(systemName: "doc.text.fill")
        case "txt", "md":
            return Image(systemName: "doc.plaintext.fill")
        case "zip", "rar":
            return Image(systemName: "doc.zipper.fill")
        case "doc", "docx":
            return Image(systemName: "doc.richtext.fill")
        case "xls", "xlsx":
            return Image(systemName: "tablecells.fill")
        default:
            return Image(systemName: "doc.fill")
        }
    }

    private var fileIconGradient: LinearGradient {
        let ext = file.fileExtension.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        switch ext {
        case "pdf":
            return LinearGradient(
                colors: [.red, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
        case "txt", "md":
            return LinearGradient(
                colors: [.blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
        case "zip", "rar":
            return LinearGradient(
                colors: [.purple, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)
        default:
            return LinearGradient(
                colors: [.green, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        return formatter.string(from: date)
    }
}

// MARK: - File Pager View

/// 文件预览翻页容器：在多个文件之间左右滑动切换
struct FilePagerView: View {
    @EnvironmentObject private var authViewModel: AuthenticationViewModel

    private let files: [MediaItem]
    @State private var currentIndex: Int

    init(files: [MediaItem], initialFile: MediaItem) {
        self.files = files
        if let index = files.firstIndex(where: { $0.id == initialFile.id }) {
            _currentIndex = State(initialValue: index)
        } else {
            _currentIndex = State(initialValue: 0)
        }
    }

    var body: some View {
        TabView(selection: $currentIndex) {
            ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                MediaDetailView(mediaItem: file)
                    .environmentObject(authViewModel)
                    .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }
}

// MARK: - Preview

#Preview {
    FilesView().vaultPreviewEnvironment()
}
