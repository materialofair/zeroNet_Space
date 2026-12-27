import SwiftData
import SwiftUI

/// Tapping a name opens its contents immediately. The subfolder button stays
/// in the browser, allowing navigation and organization without changing the library.
struct FolderBrowser: View {
    let module: FolderModule
    let media: [MediaItem]
    let notes: [SecretNote]
    @State var currentID: UUID?
    let navigate: (FolderSection) -> Void
    let onMoved: (FolderMoveReceipt) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query private var folders: [VaultFolder]
    @ObservedObject private var settings = AppSettings.shared
    @State private var action: FolderAction?
    @State private var deleting: VaultFolder?
    @State private var search = ""
    @State private var revealAfterEdit: UUID?

    private var searching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let index = VaultFolderIndex(folders, module: module, pinned: settings.pinnedFolderIDs,
                                     media: media, notes: notes)
        return NavigationStack {
            ScrollViewReader { proxy in
                contents(index)
                    .onChange(of: action?.id) { _, actionID in
                        guard actionID == nil, let id = revealAfterEdit else { return }
                        revealAfterEdit = nil
                        proxy.scrollTo(id, anchor: .center)
                    }
            }
        }
        .folderListPresentation()
        .tint(.vaultAccent)
    }

    private func contents(_ index: VaultFolderIndex) -> some View {
        let current = index.folder(currentID)
        let rows = searching ? index.matches(search) : index.shortcuts(at: currentID)
        return List {
            if !searching {
                if let current {
                    Section {
                        breadcrumb(index, current: current)
                        HStack {
                            Button { open(current.id) } label: {
                                folderLabel(current, index: index, showParent: false)
                            }
                            .accessibilityIdentifier("folders.openCurrent")
                            menu(current)
                        }
                    }
                } else if index.canFilter {
                    Section {
                        Button { open(nil) } label: {
                            Label {
                                HStack {
                                    Text(String(localized: "folders.root"))
                                    Spacer()
                                    Text(String(format: String(localized: "folders.itemCount"), index.unfiledCount))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: "tray") }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("folders.goRoot")
                    }
                }
            }
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { row($0, in: index).id($0.id) }
                } header: {
                    if !searching {
                        Text(String(localized: current == nil ? "folders.title" : "folders.children"))
                    }
                }
            } else if searching {
                ContentUnavailableView.search(text: search)
            } else {
                VStack(spacing: 12) {
                    FolderBadge(module: module)
                    Text(String(localized: current == nil ? "folders.first" : "folders.noChildren"))
                        .font(.headline)
                    Text(String(localized: "folders.howTo"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity).padding(.vertical, 20)
            }
        }
        .buttonStyle(.plain)
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(String(localized: "folders.search")))
        .autocorrectionDisabled()
        .modifier(VaultPrivateInput())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !searching {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    Button { action = .create(currentID) } label: {
                        Label(String(localized: "folders.new.title"), systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .folderButtonLabel()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("folders.create")
                    Button { action = .addItems(currentID) } label: {
                        Label(String(localized: "folders.addItems"), systemImage: "tray.and.arrow.down")
                            .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("folders.addItems")
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal).padding(.vertical, 10)
                .background(.bar)
            }
        }
        .navigationTitle(current?.name ?? String(localized: "folders.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "common.cancel")) { dismiss() }
                    .accessibilityIdentifier("folders.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "common.done")) { open(currentID) }
                    .accessibilityIdentifier("folders.done")
            }
        }
        .modifier(FolderActionPresenter(index: index, action: $action, deleting: $deleting, created: {
            currentID = $0
            search = ""
        }, deleted: { id, parent in
            if currentID == id { currentID = parent }
        }, moved: {
            onMoved($0)
            dismiss()
        }, renamed: { folder in
            // The new name can move a row outside the visible area or invalidate a search.
            if searching {
                search = ""
                currentID = folder.parentID
            }
            if currentID != folder.id { revealAfterEdit = folder.id }
        }, relocated: { id, parent in
            search = ""
            currentID = parent
            revealAfterEdit = id
        }))
    }

    private func breadcrumb(_ index: VaultFolderIndex, current: VaultFolder) -> some View {
        HStack(spacing: 4) {
            Button { currentID = current.parentID } label: {
                Label(String(localized: "folders.up"), systemImage: "chevron.backward")
                    .labelStyle(.iconOnly).frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("folders.up")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    Button { currentID = nil } label: {
                        Text(String(localized: "folders.root"))
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("folders.breadcrumb.root")
                    ForEach(index.trail(to: current.parentID)) { ancestor in
                        Image(systemName: "chevron.forward").font(.caption2).foregroundStyle(.secondary)
                        Button { currentID = ancestor.id } label: {
                            Text(ancestor.name).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("folders.breadcrumb.\(ancestor.name)")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .font(.subheadline)
        .foregroundStyle(Color.vaultAccent)
    }

    private func row(_ folder: VaultFolder, in index: VaultFolderIndex) -> some View {
        let children = index.children(of: folder.id)
        return HStack(spacing: 4) {
            Button { open(folder.id) } label: {
                folderLabel(folder, index: index, showParent: searching || folder.parentID != currentID)
            }
            .accessibilityIdentifier("folders.row.\(folder.name)")
            .contextMenu { FolderActions(folder: folder, action: $action, deleting: $deleting) }
            if !children.isEmpty {
                Button {
                    search = ""
                    currentID = folder.id
                } label: {
                    HStack(spacing: 4) {
                        if !typeSize.isAccessibilitySize { Text("\(children.count)").monospacedDigit() }
                        Image(systemName: "chevron.forward").font(.caption.bold())
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.vaultAccent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(folder.name + ", " + String(localized: "folders.children"))
                .accessibilityIdentifier("folders.branch.\(folder.name)")
            }
            menu(folder)
        }
        // Swipe actions need the system style even though the inline row buttons are plain.
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            FolderPinButton(folder: folder)
                .buttonStyle(.automatic)
                .tint(.orange)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            FolderRenameButton(folder: folder, action: $action)
                .buttonStyle(.automatic)
                .tint(.vaultAccent)
        }
    }

    private func folderLabel(_ folder: VaultFolder, index: VaultFolderIndex, showParent: Bool) -> some View {
        let pinned = settings.pinnedFolderIDs.contains(folder.id)
        return HStack(spacing: 10) {
            FolderBadge(module: module, pinned: pinned, appearance: settings.appearance(for: folder.id))
            VStack(alignment: .leading, spacing: 4) {
                Text(folder.name).font(.body.weight(.medium)).lineLimit(2).truncationMode(.middle)
                if showParent {
                    Text(index.path(to: folder.parentID) ?? "")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                HStack(spacing: 6) {
                    if pinned { Text(String(localized: "folders.pinned")).foregroundStyle(Color.vaultAccent) }
                    Text(String(format: String(localized: "folders.itemCount"), index.count(in: folder.id)))
                        .foregroundStyle(.secondary)
                }.font(.caption)
            }
            .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func menu(_ folder: VaultFolder) -> some View {
        Menu {
            FolderActions(folder: folder, action: $action, deleting: $deleting)
        } label: {
            Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                .foregroundStyle(Color.vaultAccent)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(String(localized: "folders.edit.title") + " " + folder.name)
        .accessibilityIdentifier("folders.menu.\(folder.name)")
    }

    private func open(_ id: UUID?) {
        navigate(.folder(id))
        dismiss()
    }
}
