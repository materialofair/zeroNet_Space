import SwiftData
import SwiftUI

struct VaultFolderBar: View {
    let module: FolderModule
    @Binding var section: FolderSection
    let rootSection: FolderSection
    @Binding var receipt: FolderMoveReceipt?
    let media: [MediaItem]
    let notes: [SecretNote]
    let onCollect: () -> Void
    var searching = false
    var onNavigate: () -> Void = {}
    @ObservedObject private var settings = AppSettings.shared
    @EnvironmentObject private var guest: GuestModeManager
    @Environment(\.modelContext) private var context
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query private var folders: [VaultFolder]
    @State private var managing = false
    @State private var action: FolderAction?
    @State private var deleting: VaultFolder?
    @State private var showVIPMessage = false
    @State private var resumeAfterPurchase = false
    @State private var error: String?

    var body: some View {
        Group {
            if guest.hasLibraryAccess && GuestWorkspace.permits(context.container) {
                if settings.isVIP {
                    let index = VaultFolderIndex(folders, module: module, pinned: settings.pinnedFolderIDs,
                                                 media: media, notes: notes)
                    activeBar(index)
                } else if guest.isOwnerMode {
                    browserButton(current: nil, index: nil)
                        .padding(.horizontal)
                }
            }
        }
        .sheet(isPresented: $showVIPMessage, onDismiss: {
            defer { resumeAfterPurchase = false }
            if resumeAfterPurchase && guest.isOwnerMode && settings.isVIP { managing = true }
        }) {
            if guest.isOwnerMode { VIPPurchaseView(reason: .folders) { resumeAfterPurchase = true } }
        }
        .onChange(of: settings.isVIP) { _, vip in if !vip { reset() } }
        .onChange(of: guest.currentMode) { _, _ in reset() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in reset() }
    }

    private func activeBar(_ index: VaultFolderIndex) -> some View {
        let current = index.folder(section.folderID)
        let shortcuts = index.shortcuts(at: current?.id)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let current {
                    Button { navigate(current.parentID == nil ? rootSection : .folder(current.parentID)) } label: {
                        Image(systemName: "chevron.backward")
                            .font(.body.weight(.semibold)).frame(width: 44, height: 44)
                            .background(Color.vaultAccent.opacity(0.09), in: Circle())
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("folders.back")
                    .accessibilityLabel(String(localized: "folders.up"))
                    .contextMenu {
                        ForEach(index.trail(to: current.parentID).reversed()) { ancestor in
                            Button { navigate(.folder(ancestor.id)) } label: {
                                Label(ancestor.name, systemImage: "folder")
                            }
                        }
                        Button { navigate(.folder(nil)) } label: {
                            Label(String(localized: "folders.unfiled"), systemImage: "tray")
                        }
                        Button { navigate(.all) } label: {
                            Label(String(localized: "folders.showAll"), systemImage: "square.grid.2x2")
                        }
                    }
                }
                browserButton(current: current, index: index)
                if current != nil {
                    Button(action: onCollect) {
                        Label(String(localized: "folders.addItems"), systemImage: "tray.and.arrow.down")
                            .labelStyle(.iconOnly).frame(width: 44, height: 44)
                            .foregroundStyle(Color.vaultAccent)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("folders.addExisting")
                } else if index.canFilter && !searching {
                    filter(index)
                }
                createButton(index)
            }
            .padding(.horizontal, 16)

            if let receipt, let name = index.path(to: receipt.destination) {
                feedback(receipt, name: name)
            }
            if !shortcuts.isEmpty && !searching && height != .compact {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(shortcuts) { folder in
                            shortcut(folder, index: index)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .id(section.folderID)
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $managing) {
            if guest.hasLibraryAccess && settings.isVIP && GuestWorkspace.permits(context.container) {
                FolderBrowser(module: module, media: media, notes: notes, currentID: section.folderID,
                              navigate: navigate, onMoved: received)
            }
        }
        .modifier(FolderActionPresenter(index: index, action: $action, deleting: $deleting, created: {
            navigate(.folder($0))
        }, deleted: { id, parent in
            if section.folderID == id { navigate(.folder(parent)) }
        }, moved: received, relocated: { id, _ in
            navigate(.folder(id))
        }))
        .folderError($error)
        // The selection can reach a newly saved child before @Query receives it.
        // Check for a removed folder only when the directory changes.
        .onChange(of: index.ordered.map(\.id), initial: true) { _, _ in
            if let id = section.folderID, index.folder(id) == nil { navigate(.folder(nil)) }
        }
        .onChange(of: index.canFilter, initial: true) { _, canFilter in
            if !canFilter && section == .all { section = .folder(nil) }
        }
    }

    private func browserButton(current: VaultFolder?, index: VaultFolderIndex?) -> some View {
        Button {
            if settings.isVIP { managing = true } else { showVIPMessage = true }
        } label: {
            HStack(spacing: 6) {
                if current == nil {
                    Image(systemName: "folder")
                }
                VStack(alignment: .leading, spacing: 1) {
                    if let current, let parent = index?.path(to: current.parentID) {
                        Text(parent)
                            .font(.caption).foregroundStyle(Color(uiColor: .secondaryLabel))
                            .truncationMode(.middle).lineLimit(1)
                    }
                    Text(current?.name ?? String(localized: "folders.title"))
                        .font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                }
                if !settings.isVIP {
                    Text(verbatim: "VIP").font(.caption.bold()).foregroundStyle(.secondary)
                    Spacer()
                }
                Image(systemName: settings.isVIP ? "chevron.down" : "lock.fill")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(Color.vaultAccent)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("folders.open.\(module.rawValue)")
        .contextMenu {
            if let current { FolderActions(folder: current, action: $action, deleting: $deleting) }
        }
    }

    @ViewBuilder
    private func filter(_ index: VaultFolderIndex) -> some View {
        let binding = Binding(get: { section == .all }, set: { navigate($0 ? .all : .folder(nil)) })
        let all = String(localized: "folders.all")
        let loose = String(localized: "folders.unfiled")
        if typeSize.isAccessibilitySize {
            Menu {
                Picker(String(localized: "folders.title"), selection: binding) {
                    Text(all).tag(true)
                    Text(loose).tag(false)
                }
            } label: {
                Image(systemName: "line.3.horizontal.decrease.circle").frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(binding.wrappedValue ? all : loose)
            .accessibilityIdentifier("folders.filter")
        } else {
            Picker(String(localized: "folders.title"), selection: binding) {
                Text(all).tag(true)
                Text(loose).tag(false)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 190, minHeight: 44)
            .accessibilityIdentifier("folders.filter")
            .accessibilityValue(String(format: String(localized: "folders.itemCount"),
                                       binding.wrappedValue ? index.count(in: nil) : index.unfiledCount))
        }
    }

    private func createButton(_ index: VaultFolderIndex) -> some View {
        Button { action = .create(section.folderID) } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder.badge.plus")
                if !index.canFilter && !typeSize.isAccessibilitySize {
                    Text(String(localized: "folders.new.title")).font(.subheadline).lineLimit(1)
                }
            }
            .foregroundStyle(Color.vaultAccent)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(String(localized: "folders.new.title"))
        .accessibilityIdentifier("folders.quickCreate")
    }

    private func shortcut(_ folder: VaultFolder, index: VaultFolderIndex) -> some View {
        let pinned = settings.pinnedFolderIDs.contains(folder.id)
        let appearance = settings.appearance(for: folder.id)
        let linked = section.folderID != folder.parentID
        let count = String(format: String(localized: "folders.itemCount"), index.count(in: folder.id))
        return Button {
            navigate(.folder(folder.id))
        } label: {
            HStack(spacing: 7) {
                FolderBadge(module: module, pinned: pinned, appearance: appearance)
                VStack(alignment: .leading, spacing: 3) {
                    Text(folder.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text(linked ? index.path(to: folder.parentID) ?? count : count)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(.leading, 8).padding(.trailing, 14).padding(.vertical, 7)
            .frame(minWidth: 120, maxWidth: typeSize.isAccessibilitySize ? 300 : 205,
                   minHeight: 62, alignment: .leading)
            .background(appearance.tint.color(for: module).opacity(pinned ? 0.135 : 0.075),
                        in: RoundedRectangle(cornerRadius: 15))
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("folders.shortcut.\(folder.name)")
        .accessibilityLabel(linked ? index.path(to: folder.id) ?? folder.name : folder.name)
        .accessibilityValue((pinned ? String(localized: "folders.pinned") + ", " : "") + count)
        .contextMenu { FolderActions(folder: folder, action: $action, deleting: $deleting) }
    }

    private func feedback(_ transaction: FolderMoveReceipt, name: String) -> some View {
        let message = String(format: String(localized: "library.moved"), name)
        return ViewThatFits(in: .horizontal) {
            HStack {
                Text(message).lineLimit(1).fixedSize()
                Spacer()
                feedbackActions(transaction)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(message).lineLimit(2).truncationMode(.middle)
                feedbackActions(transaction)
            }
        }
        .font(.subheadline)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.vaultAccent.opacity(0.08))
    }

    private func feedbackActions(_ transaction: FolderMoveReceipt) -> some View {
        HStack(spacing: 4) {
            if section != .folder(transaction.destination) {
                Button {
                    navigate(.folder(transaction.destination))
                    receipt = transaction
                } label: {
                    Text(String(localized: "library.view"))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("library.viewMoved")
            }
            Button {
                do {
                    try VaultFolderStore(context: context).undo(transaction)
                    receipt = nil
                } catch { self.error = error.localizedDescription }
            } label: {
                Text(String(localized: "diary.undo"))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("folders.undo")
            Button { receipt = nil } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(String(localized: "common.close"))
            .accessibilityIdentifier("folders.dismissFeedback")
        }
        .buttonStyle(.borderless)
    }

    private func received(_ result: FolderMoveReceipt) {
        navigate(.folder(result.destination))
        if result.count > 0 { receipt = result }
    }

    private func navigate(_ target: FolderSection) {
        receipt = nil
        section = target
        onNavigate()
    }

    private func reset() {
        section = .folder(nil)
        receipt = nil
        action = nil
        deleting = nil
        error = nil
        managing = false
        showVIPMessage = false
        resumeAfterPurchase = false
    }
}
