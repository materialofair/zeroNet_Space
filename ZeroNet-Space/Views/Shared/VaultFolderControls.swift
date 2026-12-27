import SwiftData
import SwiftUI

struct FolderBadge: View {
    let module: FolderModule
    var pinned = false
    var appearance = FolderAppearance()

    var body: some View {
        let tint = appearance.tint.color(for: module)
        return ZStack {
            Image(systemName: "folder.fill")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(tint.gradient)
                .shadow(color: tint.opacity(0.14), radius: 3, y: 2)
            Image(systemName: appearance.symbol.icon(for: module))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.17), radius: 1, y: 1)
                .offset(y: 2)
        }
        .frame(width: 44, height: 44)
        .overlay(alignment: .topTrailing) {
            if pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 18, height: 18)
                    .background(.background, in: Circle())
                    .shadow(color: .black.opacity(0.1), radius: 1, y: 1)
            }
        }
        .accessibilityHidden(true)
    }
}

enum FolderAction: Identifiable {
    case create(UUID?), rename(VaultFolder), move(VaultFolder), addItems(UUID?), customize(VaultFolder)
    var id: String {
        switch self {
        case .create: "create"
        case .rename(let folder): "rename-\(folder.id)"
        case .move(let folder): "move-\(folder.id)"
        case .addItems: "items"
        case .customize(let folder): "customize-\(folder.id)"
        }
    }
}

struct FolderPinButton: View {
    let folder: VaultFolder
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var guest: GuestModeManager

    var body: some View {
        let pinned = settings.pinnedFolderIDs.contains(folder.id)
        Button {
            guard settings.isVIP, guest.hasLibraryAccess, GuestWorkspace.permits(context.container),
                  folder.modelContext === context, !folder.isDeleted else { return }
            settings.setPinned(!pinned, folderID: folder.id)
        } label: {
            Label(String(localized: pinned ? "folders.unpin" : "folders.pin"),
                  systemImage: pinned ? "pin.slash" : "pin")
        }
        .accessibilityIdentifier("folders.pin")
    }
}

struct FolderRenameButton: View {
    let folder: VaultFolder
    @Binding var action: FolderAction?

    var body: some View {
        Button { action = .rename(folder) } label: {
            Label(String(localized: "folders.rename"), systemImage: "pencil")
        }
        .accessibilityIdentifier("folders.rename")
    }
}

struct FolderActions: View {
    let folder: VaultFolder
    @Binding var action: FolderAction?
    @Binding var deleting: VaultFolder?

    var body: some View {
        FolderPinButton(folder: folder)
        Button { action = .customize(folder) } label: {
            Label(String(localized: "folders.customize"), systemImage: "paintpalette")
        }
        .accessibilityIdentifier("folders.customize")
        Button { action = .addItems(folder.id) } label: {
            Label(String(localized: "folders.addItems"), systemImage: "tray.and.arrow.down")
        }
        .accessibilityIdentifier("folders.collect")
        Button { action = .create(folder.id) } label: {
            Label(String(localized: "folders.newChild"), systemImage: "folder.badge.plus")
        }
        .accessibilityIdentifier("folders.createChild")
        Divider()
        FolderRenameButton(folder: folder, action: $action)
        Button { action = .move(folder) } label: {
            Label(String(localized: "gallery.moveToFolder"), systemImage: "folder")
        }
        .accessibilityIdentifier("folders.move")
        Button(role: .destructive) { deleting = folder } label: {
            Label(String(localized: "common.delete"), systemImage: "trash")
        }
        .accessibilityIdentifier("folders.delete")
    }
}

/// Quick actions and the full browser share one implementation of every mutation.
struct FolderActionPresenter: ViewModifier {
    let index: VaultFolderIndex
    @Binding var action: FolderAction?
    @Binding var deleting: VaultFolder?
    let created: (UUID) -> Void
    let deleted: (UUID, UUID?) -> Void
    let moved: (FolderMoveReceipt) -> Void
    var renamed: (VaultFolder) -> Void = { _ in }
    var relocated: (UUID, UUID?) -> Void = { _, _ in }
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var guest: GuestModeManager
    @ObservedObject private var settings = AppSettings.shared
    @State private var error: String?

    func body(content: Content) -> some View {
        let store = VaultFolderStore(context: context)
        content
            .sheet(item: $action) { command in
                if settings.isVIP && guest.hasLibraryAccess && GuestWorkspace.permits(context.container) {
                    switch command {
                    case .create(let parentID):
                        FolderNameEditor(index: index, parentID: parentID) { name in
                            created(try store.create(name: name, parentID: parentID, module: index.module).id)
                        }
                    case .rename(let child):
                        FolderNameEditor(index: index, parentID: child.parentID, editing: child) {
                            try store.rename(child, to: $0)
                            renamed(child)
                        }
                    case .move(let child):
                        FolderDestinationPicker(module: index.module, movingFolder: child) { parent in
                            try store.move(child, to: parent)
                            relocated(child.id, parent)
                        }
                    case .addItems(let id):
                        FolderContentsPicker(module: index.module, folderID: id, onMoved: moved)
                    case .customize(let child):
                        FolderAppearanceEditor(name: child.name, module: index.module,
                                               appearance: settings.appearance(for: child.id)) { style in
                            guard settings.isVIP, guest.hasLibraryAccess, GuestWorkspace.permits(context.container),
                                  child.modelContext === context, !child.isDeleted else { return }
                            settings.setAppearance(style, folderID: child.id)
                        }
                    }
                }
            }
            .confirmationDialog(deleting?.name ?? String(localized: "common.delete"),
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { folder in
                Button(String(localized: "common.delete"), role: .destructive) {
                    let id = folder.id, parent = folder.parentID
                    do {
                        try store.delete(folder)
                        settings.setPinned(false, folderID: id)
                        settings.setAppearance(FolderAppearance(), folderID: id)
                        deleted(id, parent)
                    } catch { self.error = error.localizedDescription }
                }
                Button(String(localized: "common.cancel"), role: .cancel) {}
            } message: { folder in
                Text(String(localized: "folders.deleteExplanation") + "\n" +
                     String(format: String(localized: "folders.itemCount"), index.count(in: folder.id)) +
                     " → " + (index.path(to: folder.parentID) ?? ""))
            }
            .folderError($error)
    }
}

struct FolderNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var error: String?
    @FocusState private var focused: Bool
    private let index: VaultFolderIndex
    private let parentID: UUID?
    private let editingID: UUID?
    private let appearance: FolderAppearance
    private let embedded: Bool
    let save: (String) throws -> Void

    init(index: VaultFolderIndex, parentID: UUID?, editing folder: VaultFolder? = nil,
         embedded: Bool = false, save: @escaping (String) throws -> Void) {
        _name = State(initialValue: folder?.name ?? "")
        self.index = index
        self.parentID = parentID
        editingID = folder?.id
        appearance = AppSettings.shared.appearance(for: folder?.id)
        self.embedded = embedded
        self.save = save
    }

    var body: some View {
        if embedded {
            form
        } else {
            // Keep the Save button in place when the keyboard appears or disappears.
            NavigationStack { form }
        }
    }

    private var form: some View {
        let suggestion = index.suggestedName(for: name, at: parentID, excluding: editingID)
        let canSave = suggestion == nil && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Form {
            Section {
                HStack(spacing: 12) {
                    FolderBadge(module: index.module, appearance: appearance)
                    TextField(String(localized: "folders.name.placeholder"), text: $name)
                        .autocorrectionDisabled().modifier(VaultPrivateInput())
                        .focused($focused).submitLabel(.done)
                        .onSubmit { if canSave { commit() } }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("folders.name")
                }
                if let suggestion { duplicateNameNotice(suggestion) }
            } footer: {
                if let parent = index.path(to: parentID) {
                    Label(parent, systemImage: "folder").lineLimit(3).truncationMode(.middle)
                }
            }
        }
        .navigationTitle(String(localized: editingID == nil ? "folders.new.title" : "folders.rename"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel")) { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "common.save"), action: commit)
                    .disabled(!canSave)
                    .accessibilityIdentifier("folders.save")
            }
        }
        .onAppear { focused = true }
        .folderError($error)
    }

    private func duplicateNameNotice(_ suggestion: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(String(localized: "folders.error.duplicate"), systemImage: "exclamationmark.circle")
                .font(.subheadline)
                .accessibilityIdentifier("folders.duplicate")
            Button {
                name = suggestion
                focused = true
            } label: {
                Label(String(format: String(localized: "folders.useName"), suggestion), systemImage: "pencil")
                    .font(.subheadline.weight(.semibold)).lineLimit(2).truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(.vaultAccent)
            .accessibilityIdentifier("folders.useName")
        }
    }

    private func commit() {
        do { try save(name); dismiss() } catch { self.error = error.localizedDescription }
    }
}

private struct FolderButtonLabel: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content.foregroundStyle(enabled ? Color(uiColor: .systemBackground) : .secondary)
    }
}

extension View {
    /// Give lists room for the path, item previews, and destinations on iPad.
    /// Name and appearance editors keep their smaller form presentation.
    @ViewBuilder
    func folderListPresentation() -> some View {
        if #available(iOS 18.0, *), UIDevice.current.userInterfaceIdiom == .pad {
            presentationSizing(.page)
        } else {
            self
        }
    }

    /// The app accent is deep teal in light mode and pale mint in dark mode.
    func folderButtonLabel() -> some View {
        modifier(FolderButtonLabel())
    }

    func folderError(_ error: Binding<String?>) -> some View {
        alert(String(localized: "common.error"),
              isPresented: Binding(get: { error.wrappedValue != nil }, set: { if !$0 { error.wrappedValue = nil } })) {
            Button(String(localized: "common.ok"), role: .cancel) {}
        } message: { Text(error.wrappedValue ?? "") }
    }
}
