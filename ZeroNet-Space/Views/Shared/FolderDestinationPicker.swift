import SwiftData
import SwiftUI

struct VaultMoveSheet: View {
    let module: FolderModule
    let media: [MediaItem]
    var notes: [SecretNote] = []
    var onMoved: (FolderMoveReceipt) -> Void = { _ in }
    @Environment(\.modelContext) private var context

    var body: some View {
        FolderDestinationPicker(module: module, media: media, notes: notes) { id in
            let receipt = try VaultFolderStore(context: context)
                .move(media: media, notes: notes, module: module, to: id)
            if receipt.count > 0 { onMoved(receipt) }
        }
    }
}

struct VaultItemMoveButton: View {
    let module: FolderModule
    let media: [MediaItem]
    var notes: [SecretNote] = []
    var onMoved: (FolderMoveReceipt) -> Void = { _ in }
    @ObservedObject private var settings = AppSettings.shared
    @EnvironmentObject private var guest: GuestModeManager
    @State private var showing = false

    var body: some View {
        if settings.isVIP && guest.hasLibraryAccess {
            Button { showing = true } label: {
                if module == .photo {
                    Label(String(localized: "gallery.moveToFolder"), systemImage: "folder")
                } else {
                    ViewThatFits(in: .horizontal) {
                        Label(String(localized: "gallery.move"), systemImage: "folder").fixedSize()
                        Image(systemName: "folder")
                    }
                    .folderButtonLabel()
                    .accessibilityLabel(String(localized: "gallery.moveToFolder"))
                }
            }
            .disabled(media.isEmpty && notes.isEmpty)
            .accessibilityIdentifier("folders.batchMove")
            .sheet(isPresented: $showing) {
                VaultMoveSheet(module: module, media: media, notes: notes, onMoved: onMoved)
            }
        }
    }
}

/// A checkmark is only a pending choice. The single commit button names the
/// complete destination, including the parents of identically named folders.
struct FolderDestinationPicker: View {
    let module: FolderModule
    var movingFolder: VaultFolder?
    var media: [MediaItem] = []
    var notes: [SecretNote] = []
    var choosing = false
    var initialFolderID: UUID?
    let move: (UUID?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var guest: GuestModeManager
    @ObservedObject private var settings = AppSettings.shared
    @Query private var folders: [VaultFolder]
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selected: FolderSection?
    @State private var search = ""
    @State private var creating = false
    @State private var error: String?
    @State private var preview: MediaItem?

    private var permitted: Bool {
        guest.hasLibraryAccess && settings.isVIP && GuestWorkspace.permits(context.container)
    }

    private var source: FolderSection? {
        if choosing { return .folder(initialFolderID) }
        if let movingFolder { return .folder(movingFolder.parentID) }
        let id = media.first?.folderID ?? notes.first?.folderID
        guard media.allSatisfy({ $0.folderID == id }), notes.allSatisfy({ $0.folderID == id }) else { return nil }
        return .folder(id)
    }

    var body: some View {
        Group {
            if choosing { page }
            else { NavigationStack { page }.folderListPresentation() }
        }
        .tint(.vaultAccent)
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in dismiss() }
        .onChange(of: permitted) { _, allowed in if !allowed { dismiss() } }
        .onChange(of: guest.currentMode) { _, _ in dismiss() }
    }

    @ViewBuilder
    private var page: some View {
        let index = VaultFolderIndex(folders, module: module, pinned: settings.pinnedFolderIDs,
                                     excluding: movingFolder?.id)
        if permitted {
            destinations(index)
                .navigationTitle(String(localized: choosing ? "import.saveToFolder" : "folders.selectTarget.title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if !choosing {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "common.cancel")) { dismiss() }
                                .accessibilityIdentifier("folders.cancelMove")
                        }
                    }
                }
                .navigationDestination(isPresented: $creating) {
                    let parent = (selected ?? source)?.folderID
                    // A moved folder is not a destination, but still occupies its name.
                    let namingIndex = movingFolder == nil ? index : VaultFolderIndex(folders, module: module)
                    FolderNameEditor(index: namingIndex, parentID: parent, embedded: true) { name in
                        let created = try VaultFolderStore(context: context)
                            .create(name: name, parentID: parent, module: module)
                        search = ""
                        selected = .folder(created.id)
                    }
                }
                .vaultMediaPreview(item: $preview) { item in FolderMediaPreview(item: item) }
                .folderError($error)
        }
    }

    private func destinations(_ index: VaultFolderIndex) -> some View {
        let rows = index.destinations(matching: search)
        let current = source
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List {
                    if search.isEmpty {
                        selectionSummary
                    }
                    Section {
                        if search.isEmpty { row(nil, index: index, source: current) }
                        ForEach(rows) { row($0, index: index, source: current).id($0.id) }
                    }
                    if rows.isEmpty && !search.isEmpty { ContentUnavailableView.search(text: search) }
                }
                .listStyle(.insetGrouped)
                .scrollDismissesKeyboard(.interactively)
                .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                            prompt: Text(String(localized: "folders.search")))
                .autocorrectionDisabled()
                .modifier(VaultPrivateInput())
                .onChange(of: creating) { _, editing in
                    if !editing, let id = selected?.folderID { proxy.scrollTo(id, anchor: .center) }
                }
            }
            confirmation(index, source: current)
        }
    }

    @ViewBuilder
    private var selectionSummary: some View {
        if let movingFolder {
            Label(movingFolder.name, systemImage: "folder.fill")
                .font(.headline).lineLimit(2).truncationMode(.middle)
        } else if !media.isEmpty || !notes.isEmpty {
            Section(String(format: String(localized: "gallery.selectedCount"), media.count + notes.count)) {
                if !media.isEmpty {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(media) { item in
                                VStack {
                                    FolderMediaPreviewButton(item: item) { preview = item }
                                    Text(item.fullFileName).font(.caption).lineLimit(2).truncationMode(.middle)
                                }
                                .frame(width: 96)
                            }
                        }
                    }
                }
                ForEach(notes.prefix(2)) { note in DiaryNoteRow(note: note, showsPhotoPreview: true) }
            }
        }
    }

    private func row(_ folder: VaultFolder?, index: VaultFolderIndex, source: FolderSection?) -> some View {
        let choice = FolderSection.folder(folder?.id)
        let checked = choice == selected
        return Button {
            selected = choice
        } label: {
            HStack(spacing: 10) {
                if let folder {
                    FolderBadge(module: module, pinned: settings.pinnedFolderIDs.contains(folder.id),
                                appearance: settings.appearance(for: folder.id))
                } else {
                    Image(systemName: "tray").font(.title2).foregroundStyle(Color.vaultAccent)
                        .frame(width: 44, height: 44)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(folder?.name ?? String(localized: "folders.root"))
                        .font(.body.weight(.medium)).lineLimit(2).truncationMode(.middle)
                    if let parent = folder?.parentID, let path = index.path(to: parent) {
                        Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    }
                    if choice == source {
                        Text(String(localized: "folders.current")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(checked ? Color.vaultAccent : .secondary)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(checked ? Color.vaultAccent.opacity(0.09) : Color(uiColor: .secondarySystemGroupedBackground))
        .accessibilityIdentifier("folders.destination.\(folder?.name ?? "root")")
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private func confirmation(_ index: VaultFolderIndex, source: FolderSection?) -> some View {
        let path = selected.flatMap { index.path(to: $0.folderID) }
        return VStack(spacing: 8) {
            if let path {
                Label(path, systemImage: "folder")
                    .font(.subheadline.weight(.medium)).lineLimit(3).truncationMode(.middle)
                    .accessibilityIdentifier("folders.destinationPath")
            }
            HStack(spacing: 10) {
                Button { creating = true } label: {
                    if typeSize.isAccessibilitySize {
                        Label(String(localized: "folders.new.title"), systemImage: "folder.badge.plus")
                            .labelStyle(.iconOnly).frame(minWidth: 32, minHeight: 32)
                    } else {
                        Label(String(localized: "folders.new.title"), systemImage: "folder.badge.plus")
                            .font(.subheadline.weight(.medium)).frame(minHeight: 32)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("folders.newDestination")
                Button {
                    guard let selected, selected != source, path != nil, permitted else { return }
                    do {
                        try move(selected.folderID)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                } label: {
                    Text(String(localized: choosing ? "common.done" : "folders.moveHere"))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .folderButtonLabel()
                }
                .buttonStyle(.borderedProminent)
                .disabled(path == nil || selected == source)
                .accessibilityIdentifier("folders.confirmMove")
            }
        }
        .padding(.horizontal).padding(.vertical, 10)
        .background(.bar)
    }
}

struct ImportFolderButton: View {
    let module: FolderModule
    @Binding var selection: UUID?
    @Query private var folders: [VaultFolder]
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let path = VaultFolderIndex(folders, module: module).path(to: selection)
        return NavigationLink {
            FolderDestinationPicker(module: module, choosing: true, initialFolderID: selection) { selection = $0 }
        } label: {
            HStack(spacing: 10) {
                FolderBadge(module: module, appearance: settings.appearance(for: selection))
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "import.saveToFolder")).font(.subheadline.weight(.medium))
                    Text(module.protectionName + " / " + (path ?? String(localized: "folders.error.destination")))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                }
                .multilineTextAlignment(.leading)
                Spacer()
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("folders.import.\(module.rawValue)")
    }
}
