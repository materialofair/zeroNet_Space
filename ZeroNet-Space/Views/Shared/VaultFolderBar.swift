import SwiftData
import SwiftUI

struct VaultFolderBar: View {
    let module: FolderModule
    @Binding var folderID: UUID?
    @ObservedObject private var settings = AppSettings.shared
    @EnvironmentObject private var guest: GuestModeManager
    @Query(sort: \VaultFolder.name) private var folders: [VaultFolder]
    @State private var managing = false
    @State private var receivingFolder: FolderLocation?
    @State private var showVIPMessage = false
    @State private var resumeAfterPurchase = false

    private var current: VaultFolder? {
        folders.first { $0.moduleRawValue == module.rawValue && $0.id == folderID }
    }

    var body: some View {
        HStack(spacing: 0) {
            if guest.hasLibraryAccess && (settings.isVIP || guest.isOwnerMode) {
                Button {
                    if settings.isVIP { managing = true } else { showVIPMessage = true }
                } label: {
                    HStack {
                        Image(systemName: "folder")
                        Text((settings.isVIP ? current?.name : nil) ?? String(localized: "folders.title"))
                            .lineLimit(1)
                        if !settings.isVIP {
                            Text(verbatim: "VIP").font(.caption.bold()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: settings.isVIP ? "chevron.right" : "lock.fill")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("folders.open.\(module.rawValue)")
                .sheet(isPresented: $managing) {
                    if guest.hasLibraryAccess && settings.isVIP {
                        FolderBrowser(module: module, folderID: $folderID)
                    }
                }
                .sheet(isPresented: $showVIPMessage, onDismiss: {
                    defer { resumeAfterPurchase = false }
                    if resumeAfterPurchase && guest.isOwnerMode && settings.isVIP { managing = true }
                }) {
                    if guest.isOwnerMode { VIPPurchaseView(reason: .folders) { resumeAfterPurchase = true } }
                }

                if settings.isVIP {
                    if let current {
                        Button(String(localized: "folders.addItems")) {
                            receivingFolder = FolderLocation(id: current.id, name: current.name, path: current.name)
                        }
                        .accessibilityIdentifier("folders.addExisting")
                        .padding(.trailing)
                    } else {
                        let destinations = folderLocations(in: folders, module: module)
                        if !destinations.isEmpty {
                            Menu(String(localized: "gallery.moveToFolder")) {
                                ForEach(destinations) { destination in
                                    Button(destination.path) { receivingFolder = destination }
                                }
                            }
                            .accessibilityIdentifier("folders.moveExisting")
                            .padding(.trailing)
                        }
                    }
                }
            }
        }
        .sheet(item: $receivingFolder) { destination in
            if guest.hasLibraryAccess && settings.isVIP {
                FolderContentsPicker(module: module, folderID: destination.id) { folderID = destination.id }
            }
        }
        .onChange(of: current?.id) { _, id in if id == nil { folderID = nil } }
        .onChange(of: settings.isVIP) { _, vip in if !vip { reset() } }
        .onChange(of: guest.currentMode) { _, _ in if !guest.hasLibraryAccess { reset() } }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in reset() }
    }

    private func reset() {
        folderID = nil
        managing = false
        receivingFolder = nil
        showVIPMessage = false
        resumeAfterPurchase = false
    }
}

private enum FolderAction: Identifiable {
    case create(UUID?), rename(VaultFolder), move(VaultFolder), addItems(UUID?)
    var id: String {
        switch self {
        case .create: "create"
        case .rename(let folder): "rename-\(folder.id)"
        case .move(let folder): "move-\(folder.id)"
        case .addItems: "items"
        }
    }
}

private struct FolderBrowser: View {
    let module: FolderModule
    @Binding var folderID: UUID?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \VaultFolder.name) private var folders: [VaultFolder]
    @State private var action: FolderAction?
    @State private var deleting: VaultFolder?
    @State private var error: String?

    private var current: VaultFolder? { folders.first { $0.id == folderID && $0.moduleRawValue == module.rawValue } }
    private var children: [VaultFolder] { folders.filter { $0.moduleRawValue == module.rawValue && $0.parentID == folderID } }
    private var store: VaultFolderStore { VaultFolderStore(context: context) }

    var body: some View {
        NavigationStack {
            List {
                if let current {
                    Button { folderID = current.parentID } label: {
                        Label(String(localized: "folders.up"), systemImage: "arrow.up")
                    }.accessibilityIdentifier("folders.up")
                }
                Section {
                    ForEach(children) { child in
                        HStack {
                            Button { folderID = child.id } label: {
                                Label(child.name, systemImage: "folder")
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("folders.row.\(child.name)")
                            Menu {
                                Button { action = .rename(child) } label: {
                                    Label(String(localized: "folders.edit.title"), systemImage: "pencil")
                                }.accessibilityIdentifier("folders.rename")
                                Button { action = .move(child) } label: {
                                    Label(String(localized: "gallery.moveToFolder"), systemImage: "folder")
                                }.accessibilityIdentifier("folders.move")
                                Button(role: .destructive) { deleting = child } label: {
                                    Label(String(localized: "common.delete"), systemImage: "trash")
                                }.accessibilityIdentifier("folders.delete")
                            } label: {
                                Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
                            }.accessibilityLabel(String(localized: "folders.edit.title") + " " + child.name)
                            .accessibilityIdentifier("folders.menu.\(child.name)")
                        }
                    }
                    Button { action = .create(folderID) } label: {
                        Label(String(localized: "folders.new.title"), systemImage: "folder.badge.plus")
                    }.accessibilityIdentifier("folders.create")
                }
                Button { action = .addItems(folderID) } label: {
                    Label(String(localized: "folders.addItems"), systemImage: "plus")
                }.accessibilityIdentifier("folders.addItems")
            }
            .navigationTitle(current?.name ?? String(localized: "folders.root"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.done")) { dismiss() }.accessibilityIdentifier("folders.done")
                }
            }
            .sheet(item: $action) { command in
                switch command {
                case .create(let parentID):
                    FolderNameEditor { name in
                        folderID = try store.create(name: name, parentID: parentID, module: module).id
                    }
                case .rename(let child):
                    FolderNameEditor(initial: child.name) { try store.rename(child, to: $0) }
                case .move(let child):
                    FolderDestinationPicker(module: module, movingFolder: child) { try store.move(child, to: $0) }
                case .addItems(let destinationID):
                    FolderContentsPicker(module: module, folderID: destinationID)
                }
            }
            .confirmationDialog(String(localized: "folders.deleteExplanation"),
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { folder in
                Button(String(localized: "common.delete"), role: .destructive) {
                    do { try store.delete(folder) } catch { self.error = error.localizedDescription }
                }
            }
            .folderError($error)
        }
    }
}

private struct FolderNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var error: String?
    @FocusState private var focused: Bool
    private let editing: Bool
    let save: (String) throws -> Void

    init(initial: String? = nil, save: @escaping (String) throws -> Void) {
        _name = State(initialValue: initial ?? "")
        editing = initial != nil
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(String(localized: "folders.name.placeholder"), text: $name)
                    .autocorrectionDisabled().modifier(VaultPrivateInput())
                    .focused($focused).submitLabel(.done).onSubmit(commit)
                    .accessibilityIdentifier("folders.name")
            }
            .navigationTitle(String(localized: editing ? "folders.edit.title" : "folders.new.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.save"), action: commit)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("folders.save")
                }
            }
            .onAppear { focused = true }
            .folderError($error)
        }
    }

    private func commit() {
        do { try save(name); dismiss() } catch { self.error = error.localizedDescription }
    }
}

struct VaultMoveSheet: View {
    let module: FolderModule
    let media: [MediaItem]
    var notes: [SecretNote] = []
    var onMoved: () -> Void = {}
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var guest: GuestModeManager
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        if guest.hasLibraryAccess && settings.isVIP {
            FolderDestinationPicker(module: module, media: media, notes: notes) { id in
                try VaultFolderStore(context: context).move(media: media, notes: notes, module: module, to: id)
                onMoved()
            }
        }
    }
}

struct VaultItemMoveButton: View {
    let module: FolderModule
    let media: [MediaItem]
    var notes: [SecretNote] = []
    var onMoved: () -> Void = {}
    @ObservedObject private var settings = AppSettings.shared
    @EnvironmentObject private var guest: GuestModeManager
    @State private var showing = false

    var body: some View {
        if settings.isVIP && guest.hasLibraryAccess {
            Button { showing = true } label: {
                Label(String(localized: "gallery.moveToFolder"), systemImage: "folder")
            }
            .disabled(media.isEmpty && notes.isEmpty)
            .sheet(isPresented: $showing) {
                VaultMoveSheet(module: module, media: media, notes: notes, onMoved: onMoved)
            }
        }
    }
}

struct FolderLocation: Identifiable {
    let id: UUID
    let name: String
    let path: String
}

// Build paths iteratively so deep nesting does not consume the call stack.
func folderLocations(in folders: [VaultFolder], module: FolderModule, excluding excludedID: UUID? = nil) -> [FolderLocation] {
    let children = Dictionary(grouping: folders.filter { $0.moduleRawValue == module.rawValue }, by: \.parentID)
    var stack = (children[nil] ?? []).reversed().map { ($0, $0.name) }
    var result: [FolderLocation] = []
    while let (folder, path) = stack.popLast() {
        guard folder.id != excludedID else { continue }
        result.append(FolderLocation(id: folder.id, name: folder.name, path: path))
        for child in (children[folder.id] ?? []).reversed() {
            stack.append((child, path + " / " + child.name))
        }
    }
    return result
}


private struct FolderDestinationPicker: View {
    let module: FolderModule
    var movingFolder: VaultFolder?
    var media: [MediaItem] = []
    var notes: [SecretNote] = []
    @State private var preview: MediaItem?
    let move: (UUID?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \VaultFolder.name) private var folders: [VaultFolder]
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if !media.isEmpty || !notes.isEmpty {
                    Section(String(format: String(localized: "gallery.selectedCount"), media.count + notes.count)) {
                        if !media.isEmpty {
                            ScrollView(.horizontal) {
                                LazyHStack(alignment: .top, spacing: 12) {
                                    ForEach(media) { item in
                                        VStack {
                                            FolderMediaPreviewButton(item: item) { preview = item }
                                            Text(item.fullFileName).font(.caption).lineLimit(2)
                                        }
                                        .frame(width: 96)
                                    }
                                }
                            }
                        }
                        ForEach(notes) { note in DiaryNoteRow(note: note, showsPhotoPreview: true) }
                    }
                }
                Section {
                    Button { commit(nil) } label: { Label(String(localized: "folders.root"), systemImage: "tray") }
                        .accessibilityIdentifier("folders.destination.root")
                    ForEach(folderLocations(in: folders, module: module, excluding: movingFolder?.id)) { destination in
                        Button { commit(destination.id) } label: { Label(destination.path, systemImage: "folder") }
                            .accessibilityIdentifier("folders.destination.\(destination.name)")
                    }
                }
            }
            .vaultMediaPreview(item: $preview) { item in FolderMediaPreview(item: item) }
            .navigationTitle(String(localized: "folders.selectTarget.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(String(localized: "common.cancel")) { dismiss() } } }
            .folderError($error)
        }
    }

    private func commit(_ id: UUID?) {
        do { try move(id); dismiss() } catch { self.error = error.localizedDescription }
    }
}

private struct FolderContentsPicker: View {
    let module: FolderModule
    let folderID: UUID?
    var onMoved: () -> Void = {}
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \MediaItem.createdAt, order: .reverse) private var media: [MediaItem]
    @Query(sort: \SecretNote.modifiedAt, order: .reverse) private var notes: [SecretNote]
    @Query private var folders: [VaultFolder]
    @State private var selected: Set<UUID> = []
    @State private var preview: MediaItem?
    @State private var error: String?

    private var mediaChoices: [MediaItem] { media.filter { $0.type.rawValue == module.rawValue && $0.folderID != folderID } }
    private var noteChoices: [SecretNote] { module == .note ? notes.filter { $0.folderID != folderID } : [] }

    var body: some View {
        let paths = Dictionary(uniqueKeysWithValues: folderLocations(in: folders, module: module).map { ($0.id, $0.path) })
        return NavigationStack {
            List {
                if module == .note {
                    ForEach(noteChoices) { note in choice(note.id, source: note.folderID.flatMap { paths[$0] }) { DiaryNoteRow(note: note, showsPhotoPreview: true) } }
                } else {
                    ForEach(mediaChoices) { item in
                        HStack(spacing: 12) {
                            FolderMediaPreviewButton(item: item) { preview = item }
                            choice(item.id, source: item.folderID.flatMap { paths[$0] }) {
                                Text(item.fullFileName).lineLimit(2)
                                let details = [item.formattedDuration, item.formattedFileSize, item.formattedCreatedDate]
                                Text(details.compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .overlay {
                if mediaChoices.isEmpty && noteChoices.isEmpty {
                    ContentUnavailableView(String(localized: "folders.noItems"), systemImage: "tray")
                }
            }
            .vaultMediaPreview(item: $preview) { item in FolderMediaPreview(item: item) }
            .navigationTitle(folderID.flatMap { paths[$0] } ?? String(localized: "folders.root"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: commit) {
                        Text(String(localized: "gallery.move") + (selected.isEmpty ? "" : " (\(selected.count))"))
                    }
                    .disabled(selected.isEmpty).accessibilityIdentifier("folders.confirmItems")
                }
            }
            .folderError($error)
        }
    }

    private func choice<Content: View>(_ id: UUID, source: String?, @ViewBuilder label: () -> Content) -> some View {
        Button {
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    label()
                    Label(source ?? String(localized: "folders.root"), systemImage: "folder")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: selected.contains(id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected.contains(id) ? Color.accentColor : .secondary)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("folders.choice.\(id)")
        .accessibilityAddTraits(selected.contains(id) ? .isSelected : [])
    }

    private func commit() {
        let chosenMedia = mediaChoices.filter { selected.contains($0.id) }
        let chosenNotes = noteChoices.filter { selected.contains($0.id) }
        guard chosenMedia.count + chosenNotes.count == selected.count else {
            error = String(localized: "folders.error.item")
            return
        }
        do {
            try VaultFolderStore(context: context).move(media: chosenMedia, notes: chosenNotes, module: module, to: folderID)
            onMoved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private extension View {
    func folderError(_ error: Binding<String?>) -> some View {
        alert(String(localized: "common.error"),
              isPresented: Binding(get: { error.wrappedValue != nil }, set: { if !$0 { error.wrappedValue = nil } })) {
            Button(String(localized: "common.ok"), role: .cancel) {}
        } message: { Text(error.wrappedValue ?? "") }
    }
}
