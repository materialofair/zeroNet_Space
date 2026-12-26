import SwiftUI

/// Searching changes which folders are visible, never the active import destination.
struct MediaNameSearch {
    var text = ""
    var acrossFolders = true
    var presented = false
    var lastMove: Destination?

    struct Destination {
        let id: UUID?

        func name(in paths: [UUID: String]) -> String? {
            guard let id else { return String(localized: "folders.root") }
            return paths[id]
        }
    }

    var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    @MainActor
    func results(in items: [MediaItem], type: MediaType, owner: Bool, foldersEnabled: Bool,
                 folderID: UUID?, sort: MediaItem.SortOrder = .dateNewest) -> [MediaItem] {
        guard owner else { return [] }
        let term = query
        let scoped = foldersEnabled && (term.isEmpty || !acrossFolders)
        let matches = items.filter { item in
            item.type == type && (!scoped || item.folderID == folderID)
                && (term.isEmpty || item.fullFileName.localizedCaseInsensitiveContains(term))
        }
        if sort == .typeGrouped {
            // This list already contains a single media type. Group its formats instead.
            return matches.sorted { $0.fileExtension.localizedCaseInsensitiveCompare($1.fileExtension) == .orderedAscending }
        }
        // Both library queries are already sorted newest-first.
        return sort == .dateNewest ? matches : matches.sorted(using: sort.sortDescriptor)
    }

    @MainActor
    func paths(in folders: [VaultFolder], module: FolderModule, enabled: Bool) -> [UUID: String] {
        guard enabled, !query.isEmpty || lastMove != nil else { return [:] }
        return Dictionary(uniqueKeysWithValues: folderLocations(in: folders, module: module).map { ($0.id, $0.path) })
    }

    func location(for id: UUID?, paths: [UUID: String]) -> String? {
        guard !query.isEmpty, !paths.isEmpty else { return nil }
        return id.flatMap { paths[$0] } ?? String(localized: "folders.root")
    }
}

/// Freeze the visible IDs before presentation can dismiss the search field.
struct MediaExportScope: Identifiable {
    let id = UUID()
    let ids: Set<UUID>
    let initialSelection: Set<UUID>

    init?(_ items: [MediaItem], type: MediaType, preselect: Bool = false) {
        ids = Set(items.filter { $0.type == type }.map(\.id))
        guard !ids.isEmpty else { return nil }
        initialSelection = preselect ? ids : []
    }
}

struct MediaSearchHeader: View {
    @Binding var search: MediaNameSearch
    @Binding var folderID: UUID?
    let paths: [UUID: String]

    var body: some View {
        VStack(spacing: 4) {
            if let moved = search.lastMove, let name = moved.name(in: paths) {
                HStack {
                    Text(String(format: String(localized: "library.moved"), name))
                        .font(.subheadline).lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Button(String(localized: "library.view")) {
                        search = MediaNameSearch()
                        folderID = moved.id
                    }
                    .accessibilityIdentifier("library.viewMoved")
                    Button { search.lastMove = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(String(localized: "common.close"))
                }
                .padding(.leading)
                .background(Color.vaultAccent.opacity(0.08))
            }
            if !search.query.isEmpty && !paths.isEmpty {
                Picker(String(localized: "common.search"), selection: $search.acrossFolders) {
                    Text(String(localized: "library.allFolders")).tag(true)
                    Text(String(localized: "library.here")).tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("library.scope")
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
        }
    }
}

struct MediaImportRequest: Identifiable {
    let id = UUID()
    var source: ImportButtonsView.Source?
}

struct MediaImportChoices: View {
    let includePhotos: Bool
    @Binding var request: MediaImportRequest?

    var body: some View {
        if includePhotos {
            Button { request = .init(source: .photos) } label: {
                Label(String(localized: "library.pickPhotos"), systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .accessibilityIdentifier("library.pickPhotos")
            Button { request = .init(source: .camera) } label: {
                Label(String(localized: "camera.title"), systemImage: "camera")
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("library.camera")
            pickFiles.buttonStyle(.bordered)
        } else {
            pickFiles
            Button { request = .init(source: .scan) } label: {
                Label(String(localized: "scan.title"), systemImage: "doc.viewfinder")
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("library.scan")
        }
    }

    private var pickFiles: some View {
        Button { request = .init(source: .files) } label: {
            Label(String(localized: "library.pickFiles"), systemImage: "folder")
                .frame(maxWidth: .infinity, minHeight: 24)
        }
        .accessibilityIdentifier("library.pickFiles")
    }
}

struct VaultEmptyState<Actions: View>: View {
    let icon: String
    let title: String
    var hint: String?
    @ViewBuilder let actions: Actions

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: icon)
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Color.vaultAccent)
                    .frame(width: 80, height: 80)
                    .background(Color.vaultAccent.opacity(0.09), in: Circle())
                    .accessibilityHidden(true)
                VStack(spacing: 8) {
                    Text(title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    if let hint {
                        Text(hint)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 10) { actions }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .font(.headline)
                    .frame(maxWidth: 320)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .tint(.vaultAccent)
    }
}

struct MediaLibraryEmptyState: View {
    let photo: Bool
    let owner: Bool
    let hasOtherItems: Bool
    @Binding var search: MediaNameSearch
    @Binding var request: MediaImportRequest?
    @EnvironmentObject private var guest: GuestModeManager

    var body: some View {
        if owner && !search.query.isEmpty {
            VaultEmptyState(icon: "magnifyingglass",
                            title: String(localized: photo ? "library.noPhotos" : "library.noMatches")) {
                if !search.acrossFolders {
                    Button(String(localized: "library.searchAll")) { search.acrossFolders = true }
                }
                Button(String(localized: "library.clearSearch")) { search = MediaNameSearch() }
                    .buttonStyle(.bordered)
            }
        } else {
            VaultEmptyState(icon: photo ? "photo.stack" : "doc.text",
                            title: String(localized: photo ? "photos.empty.title" : "files.empty.title"),
                            hint: owner && GuestModeManager.shared.canImport && !hasOtherItems ? String(localized: "library.emptyHint") : nil) {
                if owner {
                    if hasOtherItems {
                        Button(String(localized: "library.searchAll")) {
                            search.acrossFolders = true
                            search.presented = true
                        }
                        .buttonStyle(.borderless)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("library.searchAll")
                    }
                    if GuestModeManager.shared.canImport {
                        MediaImportChoices(includePhotos: photo, request: $request)
                    }
                    if guest.isOwnerMode && !hasOtherItems {
                        NavigationLink(value: VaultRestoreRoute()) {
                            Label(String(localized: "backup.shortcut"), systemImage: "arrow.down.doc")
                                .frame(minHeight: 44)
                        }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("library.restore")
                    }
                }
            }
        }
    }
}
