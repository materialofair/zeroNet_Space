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

@MainActor
struct MediaFolderScope: DynamicProperty {
    @EnvironmentObject private var guest: GuestModeManager
    @ObservedObject private var settings = AppSettings.shared
    @State var folderID: UUID?
    @State var movingItem: MediaItem?
    @State var assignment: GuestAssignment?

    var isEnabled: Bool { guest.hasLibraryAccess && settings.isVIP }
    var importFolderID: UUID? { isEnabled ? folderID : nil }

    func includes(_ item: MediaItem) -> Bool {
        guest.hasLibraryAccess && (!settings.isVIP || item.folderID == folderID)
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

private struct ImportedFolderDestination: ViewModifier {
    @Environment(\.importedLocation) private var destination
    let module: FolderModule
    @Binding var folderID: UUID?
    let resetSearch: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: destination.wrappedValue, initial: true) { _, location in
            guard let location, location.type.rawValue == module.rawValue else { return }
            resetSearch()
            folderID = location.folderID
            destination.wrappedValue = nil
        }
    }
}

extension View {
    func mediaFolderNavigation(
        _ module: FolderModule, scope: MediaFolderScope, disabled: Bool = false,
        onImported: @escaping () -> Void = {},
        onMoved: @escaping (UUID?) -> Void = { _ in },
        onScopeChange: @escaping () -> Void = {}
    ) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(ImportedFolderDestination(module: module, folderID: scope.$folderID, resetSearch: onImported))
            .safeAreaInset(edge: .top, spacing: 0) {
                VaultFolderBar(module: module, folderID: scope.$folderID)
                    .disabled(disabled)
            }
            .sheet(item: scope.$assignment) { assignment in
                GuestAssignSheet(ids: assignment.items)
            }
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
                scope.assignment = nil
            }
            .sheet(item: scope.$movingItem) { item in
                VaultMoveSheet(module: module, media: [item]) { onMoved(item.folderID) }
            }
            .onChange(of: scope.folderID) { _, _ in
                scope.movingItem = nil
                scope.assignment = nil
                onScopeChange()
            }
            .onChange(of: scope.isEnabled) { _, _ in
                scope.folderID = nil
                scope.movingItem = nil
                scope.assignment = nil
                onScopeChange()
            }
    }
}
