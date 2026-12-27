import SwiftData
import SwiftUI

struct GuestAssignment: Identifiable {
    let id = UUID()
    let items: Set<UUID>
}

struct GuestAssignmentButton: View {
    let ids: Set<UUID>
    @Binding var assignment: GuestAssignment?
    @EnvironmentObject private var guest: GuestModeManager
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        if guest.isOwnerMode && settings.isVIP && !ids.isEmpty {
            Button {
                assignment = GuestAssignment(items: ids)
            } label: {
                Label(String(localized: "spaces.assign"), systemImage: "person.badge.plus")
            }
            .accessibilityIdentifier("spaces.assign")
        }
    }
}

/// A position can outlive a video/audio segment, but not its unlocked workspace.
/// Only identifiers are retained, never media, names, or active selections.
struct FolderPosition {
    var section: FolderSection = .folder(nil) {
        didSet {
            if section.folderID == nil { root = section }
        }
    }
    private(set) var root: FolderSection = .folder(nil)
    var receipt: FolderMoveReceipt?
}

extension EnvironmentValues {
    @Entry var mediaFolderPosition: Binding<FolderPosition>? = nil
}

@MainActor
struct MediaFolderScope: DynamicProperty {
    @EnvironmentObject private var guest: GuestModeManager
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.modelContext) private var context
    @Environment(\.mediaFolderPosition) private var mediaPosition
    @State private var localPosition = FolderPosition()
    @State var selection: Set<UUID>?
    @State var movingItem: MediaItem?
    @State var assignment: GuestAssignment?
    @State var collecting = false

    var position: Binding<FolderPosition> { mediaPosition ?? $localPosition }
    var section: FolderSection { position.wrappedValue.section }
    var receipt: FolderMoveReceipt? {
        get { position.wrappedValue.receipt }
        nonmutating set { position.wrappedValue.receipt = newValue }
    }

    var isEnabled: Bool {
        guest.hasLibraryAccess && settings.isVIP && GuestWorkspace.permits(context.container)
    }
    var folderID: UUID? { section.folderID }
    var selecting: Bool { selection != nil }
    var importFolderID: UUID? { isEnabled ? folderID : nil }

    func includes(_ item: MediaItem) -> Bool {
        guest.hasLibraryAccess && (!settings.isVIP || section.includes(item.folderID))
    }

    func clearActions() {
        movingItem = nil
        assignment = nil
        collecting = false
        selection = nil
    }

    func reset() {
        clearActions()
        position.wrappedValue = FolderPosition()
    }

    func emptyAction(hasOtherItems: Bool) -> EmptyFolderAction? {
        guard isEnabled, section != .all, folderID != nil || hasOtherItems else { return nil }
        let inFolder = folderID != nil
        return EmptyFolderAction(inFolder: inFolder, hasOtherItems: hasOtherItems) {
            if inFolder { collecting = true }
            else {
                receipt = nil
                position.wrappedValue.section = .all
            }
        }
    }

    func selectable<Content: View>(_ id: UUID, @ViewBuilder label: () -> Content) -> some View {
        let checked = selection?.contains(id) == true
        return Button {
            if checked { selection?.remove(id) } else { selection?.insert(id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(checked ? Color.vaultAccent : .secondary)
                label()
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityIdentifier("folders.pick.\(id)")
    }

    func assignAction(for ids: Set<UUID>) -> some View {
        GuestAssignmentButton(ids: ids, assignment: $assignment)
    }

    @ViewBuilder
    func moveAction(for item: MediaItem) -> some View {
        if isEnabled {
            Button {
                movingItem = item
            } label: {
                Label(String(localized: "gallery.moveToFolder"), systemImage: "folder")
            }
        }
    }
}

/// A scoped empty view must not imply that the whole library is empty.
struct EmptyFolderAction: View {
    let inFolder: Bool
    let hasOtherItems: Bool
    let action: () -> Void

    var title: String {
        if !inFolder { return String(localized: "folders.allFiled") }
        return String(localized: hasOtherItems ? "folders.emptyHere" : "folders.empty.title")
    }

    var body: some View {
        if hasOtherItems {
            Button(action: action) {
                Label(String(localized: inFolder ? "folders.addItems" : "folders.showAll"),
                      systemImage: inFolder ? "tray.and.arrow.down" : "square.grid.2x2")
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .folderButtonLabel()
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(inFolder ? "folders.emptyCollect" : "folders.emptyShowAll")
        }
    }
}

private struct ImportedFolderDestination: ViewModifier {
    @Environment(\.importedLocation) private var destination
    let module: FolderModule
    @Binding var section: FolderSection
    let resetSearch: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: destination.wrappedValue, initial: true) { _, location in
            guard let location, location.type.rawValue == module.rawValue else { return }
            resetSearch()
            section = .folder(location.folderID)
            destination.wrappedValue = nil
        }
    }
}

/// Photos already have a multi-action selection toolbar. Other libraries share
/// this one and always derive its items from the currently visible collection.
private struct FolderSelectionBar: View {
    let module: FolderModule
    @Binding var selected: Set<UUID>?
    @Binding var receipt: FolderMoveReceipt?
    let media: [MediaItem]
    let notes: [SecretNote]

    var body: some View {
        let selection = selected ?? []
        let ids = Set(media.map(\.id) + notes.map(\.id))
        let all = selection == ids
        return HStack(spacing: 12) {
            Button(String(localized: all ? "export.deselectAll" : "common.selectAll")) {
                selected = all ? [] : ids
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("folders.selectAll")
            Spacer()
            Text(String(format: String(localized: "gallery.selectedCount"), selection.count))
                .font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            VaultItemMoveButton(module: module, media: media.filter { selection.contains($0.id) },
                                notes: notes.filter { selection.contains($0.id) }) { result in
                selected = nil
                receipt = result
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!selection.isSubset(of: ids))
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
        .onChange(of: ids) { _, visible in
            selected?.formIntersection(visible)
            if visible.isEmpty { selected = nil }
        }
    }
}

extension View {
    func mediaFolderNavigation(
        _ module: FolderModule, scope: MediaFolderScope,
        media: [MediaItem] = [], notes: [SecretNote] = [],
        visibleMedia: [MediaItem] = [], visibleNotes: [SecretNote] = [],
        filtering: Bool = false, hidingBar: Bool = false, disabled: Bool = false,
        onImported: @escaping () -> Void = {},
        onScopeChange: @escaping () -> Void = {}
    ) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(ImportedFolderDestination(module: module, section: scope.position.section) {
                scope.receipt = nil
                scope.clearActions()
                onImported()
            })
            .safeAreaInset(edge: .top, spacing: 0) {
                if !scope.selecting && !hidingBar {
                    VaultFolderBar(module: module, section: scope.position.section,
                                   rootSection: scope.position.wrappedValue.root, receipt: scope.position.receipt,
                                   media: media, notes: notes, onCollect: { scope.collecting = true },
                                   searching: filtering, onNavigate: onImported)
                        .disabled(disabled)
                }
            }
            .toolbar {
                if scope.isEnabled && module != .photo {
                    ToolbarItem(placement: .topBarTrailing) {
                        if scope.selecting {
                            Button(String(localized: "common.cancel")) { scope.selection = nil }
                                .accessibilityIdentifier("folders.cancelSelection")
                        } else if !visibleMedia.isEmpty || !visibleNotes.isEmpty {
                            Button(String(localized: "common.select")) {
                                scope.receipt = nil
                                scope.selection = []
                            }
                            .disabled(disabled)
                            .accessibilityIdentifier("folders.select.\(module.rawValue)")
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if scope.selecting && scope.isEnabled {
                    FolderSelectionBar(module: module, selected: scope.$selection, receipt: scope.position.receipt,
                                       media: visibleMedia, notes: visibleNotes)
                }
            }
            .sheet(item: scope.$assignment) { assignment in
                GuestAssignSheet(ids: assignment.items)
            }
            .sheet(isPresented: scope.$collecting) {
                if scope.isEnabled, let folderID = scope.folderID {
                    FolderContentsPicker(module: module, folderID: folderID) { scope.receipt = $0 }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in scope.reset() }
            .sheet(item: scope.$movingItem) { item in
                VaultMoveSheet(module: module, media: [item]) { scope.receipt = $0 }
            }
            .onChange(of: scope.section) { _, _ in
                scope.clearActions()
                onScopeChange()
            }
            .onChange(of: scope.isEnabled) { _, _ in
                scope.reset()
                onScopeChange()
            }
    }
}
