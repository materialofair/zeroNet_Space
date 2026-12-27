import SwiftData
import SwiftUI

struct FolderContentsPicker: View {
    let module: FolderModule
    let folderID: UUID?
    let onMoved: (FolderMoveReceipt) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \MediaItem.createdAt, order: .reverse) private var media: [MediaItem]
    @Query(sort: \SecretNote.modifiedAt, order: .reverse) private var notes: [SecretNote]
    @Query private var folders: [VaultFolder]
    @State private var unfiledOnly = false
    @State private var search = ""
    @State private var selected: Set<UUID> = []
    @State private var preview: MediaItem?
    @State private var error: String?

    private var mediaChoices: [MediaItem] {
        guard module != .note else { return [] }
        return media.filter { $0.type.rawValue == module.rawValue && $0.folderID != folderID }
    }

    private var noteChoices: [SecretNote] { module == .note ? notes.filter { $0.folderID != folderID } : [] }

    var body: some View {
        let index = VaultFolderIndex(folders, module: module)
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        // Search each distinct path once, even when a folder has thousands of items.
        let matching = term.isEmpty ? [] : Set(index.matches(term).map(\.id))
        let rootMatches = term.isEmpty || String(localized: "folders.root").localizedStandardContains(term)
        func matchesSource(_ id: UUID?) -> Bool {
            guard let id else { return rootMatches }
            return !unfiledOnly && (term.isEmpty || matching.contains(id))
        }
        let visibleNotes = noteChoices.filter { matchesSource($0.folderID) }
        let visibleMedia = mediaChoices.filter { item in
            matchesSource(item.folderID) || ((!unfiledOnly || item.folderID == nil) &&
                item.fullFileName.localizedStandardContains(term))
        }
        let ids = Set(visibleNotes.map(\.id) + visibleMedia.map(\.id))
        let allSelected = ids.isSubset(of: selected)
        return NavigationStack {
            List {
                if folderID != nil {
                    Picker(String(localized: "folders.title"), selection: $unfiledOnly) {
                        Text(String(localized: "folders.all")).tag(false)
                        Text(String(localized: "folders.unfiled")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("folders.source")
                }
                if ids.isEmpty {
                    ContentUnavailableView(String(localized: "folders.noItems"), systemImage: "tray")
                } else {
                    Button(String(localized: allSelected ? "export.deselectAll" : "common.selectAll")) {
                        if allSelected { selected.subtract(ids) } else { selected.formUnion(ids) }
                    }
                    .accessibilityIdentifier("folders.chooseAll")
                }
                if module == .note {
                    ForEach(visibleNotes) { note in
                        choice(note.id, source: index.path(to: note.folderID)) {
                            DiaryNoteRow(note: note, showsPhotoPreview: true)
                        }
                    }
                } else {
                    ForEach(visibleMedia) { item in
                        HStack(spacing: 12) {
                            FolderMediaPreviewButton(item: item) { preview = item }
                            choice(item.id, source: index.path(to: item.folderID)) {
                                Text(item.fullFileName).lineLimit(2)
                                let details = [item.formattedDuration, item.formattedFileSize, item.formattedCreatedDate]
                                Text(details.compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(String(localized: module == .note ? "folders.search" : "folders.searchItems")))
            .autocorrectionDisabled()
            .modifier(VaultPrivateInput())
            .vaultMediaPreview(item: $preview) { item in FolderMediaPreview(item: item) }
            .navigationTitle(index.path(to: folderID) ?? String(localized: "folders.error.destination"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel")) { dismiss() }
                        .accessibilityIdentifier("folders.cancelItems")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 6) {
                    if !search.isEmpty, let path = index.path(to: folderID) {
                        Label(path, systemImage: "folder")
                            .font(.subheadline).lineLimit(2).truncationMode(.middle)
                    }
                    Button(action: commit) {
                        Text(String(localized: "folders.moveHere") + (selected.isEmpty ? "" : " (\(selected.count))"))
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .folderButtonLabel()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty || index.path(to: folderID) == nil)
                    .accessibilityIdentifier("folders.confirmItems")
                }
                .padding(.horizontal).padding(.vertical, 10)
                .background(.bar)
            }
            .tint(.vaultAccent)
            .folderError($error)
        }
        .folderListPresentation()
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in dismiss() }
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
        guard !selected.isEmpty, chosenMedia.count + chosenNotes.count == selected.count else {
            error = String(localized: "folders.error.item")
            return
        }
        do {
            let receipt = try VaultFolderStore(context: context)
                .move(media: chosenMedia, notes: chosenNotes, module: module, to: folderID)
            dismiss()
            if receipt.count > 0 { onMoved(receipt) }
        } catch { self.error = error.localizedDescription }
    }
}
