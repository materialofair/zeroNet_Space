import SwiftData
import SwiftUI

private extension Notification.Name {
    static let inboxDidChange = Notification.Name("SealedPocket.ShareInboxDidChange")
}

/// Display a count only to an unlocked owner. Filenames require a fresh owner check.
struct ShareInboxNotice: View {
    @Environment(\.scenePhase) private var phase
    @State private var ids = Set<UUID>()
    @State private var dismissed = Set<UUID>()
    @State private var opened = false

    var body: some View {
        VStack(spacing: 0) {
            if !ids.isEmpty, ids != dismissed {
                HStack(spacing: 8) {
                    Button { opened = true } label: {
                        Label(String(format: String(localized: "tray.pending"), ids.count),
                              systemImage: "tray.and.arrow.down.fill")
                            .font(.subheadline.weight(.medium))
                    }
                    .accessibilityIdentifier("inbox.notice")
                    Spacer()
                    Button { dismissed = ids } label: {
                        Label(String(localized: "common.close"), systemImage: "xmark")
                            .labelStyle(.iconOnly).frame(width: 44, height: 44)
                    }
                }
                .foregroundStyle(Color.vaultAccent)
                .padding(.leading).padding(.trailing, 4)
                .background(Color.vaultAccent.opacity(0.08))
            }
        }
        .task(id: phase) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .inboxDidChange)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            ids = []
            opened = false
        }
        .sheet(isPresented: $opened, onDismiss: refresh) {
            NavigationStack {
                ShareInboxView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "common.close")) { opened = false }
                                .accessibilityIdentifier("inbox.close")
                        }
                    }
            }
        }
    }

    private func refresh() {
        guard phase == .active, GuestModeManager.shared.isOwnerMode else { return }
        ids = Set((try? ShareInbox.system().entries().map(\.id)) ?? [])
    }
}

struct ShareInboxView: View {
    var body: some View {
        GuestOwnerGate(hint: String(localized: "protection.verify")) { owner in
            InboxReview(owner: owner)
        }
        .navigationTitle(String(localized: "inbox.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
    }
}

private struct InboxReview: View {
    let owner: GuestOwnerSession
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @Query(sort: \VaultFolder.name) private var folders: [VaultFolder]
    @ObservedObject private var settings = AppSettings.shared
    @State private var snapshot: InboxSnapshot?
    @State private var quota: ImportQuota?
    @State private var selection = Set<UUID>()
    @State private var completed = 0
    @State private var destination: UUID?
    @State private var confirmDiscard = false
    @State private var operation: Task<Void, Never>?
    @State private var failure: String?
    @State private var canPauseAfterFailure = false
    @State private var saved: Int?

    private var chosen: [InboxItem] { snapshot?.items.filter { selection.contains($0.id) } ?? [] }
    private var available: Int { settings.isVIP ? Int.max : quota?.remaining ?? 0 }
    private var locations: [FolderLocation] {
        let modules = Set(chosen.compactMap { item in
            item.receipt.map { MediaType.from(fileExtension: ($0.name as NSString).pathExtension).rawValue }
        })
        guard settings.isVIP, modules.count == 1, let name = modules.first, let module = FolderModule(rawValue: name)
        else { return [] }
        return folderLocations(in: folders, module: module)
    }

    var body: some View {
        List {
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    Button(String(localized: "common.retry")) { perform() }
                    if canPauseAfterFailure {
                        Button(String(localized: "tray.pause")) {
                            perform { receiver, library in
                                try await receiver.setReceiving(false, library: library)
                            }
                        }
                        .accessibilityIdentifier("inbox.pause")
                    }
                }
            }
            if let saved {
                Label(String(format: String(localized: "tray.saved"), saved), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.vaultAccent).accessibilityIdentifier("inbox.saved")
            }
            if let snapshot {
                Section {
                    Toggle(isOn: Binding(get: { snapshot.enabled }, set: { value in
                        perform { receiver, library in
                            try await receiver.setReceiving(value, library: library)
                        }
                    })) {
                        Label(String(localized: "tray.enabled"), systemImage: "square.and.arrow.down")
                    }
                    .accessibilityIdentifier("inbox.enabled")
                    Text(String(localized: "tray.how")).font(.subheadline).foregroundStyle(.secondary)
                } footer: {
                    Text(String(localized: "tray.scope"))
                }
                if snapshot.items.isEmpty {
                    ContentUnavailableView(String(localized: "tray.empty"), systemImage: "tray")
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("inbox.empty")
                } else {
                    actions(snapshot)
                    Section {
                        ForEach(snapshot.items) { item in row(item) }
                    } header: { Text(String(format: String(localized: "tray.pending"), snapshot.items.count)) }
                }
            } else if failure == nil { ProgressView() }
        }
        .tint(.vaultAccent)
        .disabled(operation != nil)
        .overlay {
            if operation != nil, snapshot != nil {
                VStack(spacing: 14) {
                    if !selection.isEmpty {
                        ProgressView(value: Double(completed), total: Double(selection.count))
                        Button(String(localized: "common.cancel")) { operation?.cancel() }
                    } else { ProgressView() }
                }
                .padding().frame(maxWidth: 200).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
            }
        }
        .alert(String(localized: "tray.discard"), isPresented: $confirmDiscard) {
            Button(String(localized: "common.cancel"), role: .cancel) {}
            Button(String(localized: "tray.discard"), role: .destructive) {
                let items = chosen
                perform { receiver, library in try receiver.discard(items, library: library) }
            }
        } message: { Text(String(localized: "tray.discardHint")) }
        .onAppear { perform() }
        .onChange(of: phase) { _, next in if next == .active { perform() } }
        .onChange(of: selection) { _, _ in destination = nil }
        .onDisappear { operation?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            operation?.cancel()
            snapshot = nil
            selection = []
        }
    }

    @ViewBuilder private func actions(_ state: InboxSnapshot) -> some View {
        let items = chosen
        let all = selection.count == state.items.count
        let readable = items.allSatisfy(\.canImport)
        Section {
            HStack {
                Text(String(format: String(localized: "protection.selected"), selection.count))
                Spacer()
                Button(all ? String(localized: "export.deselectAll") : String(localized: "common.selectAll")) {
                    selection = all ? [] : Set(state.items.map(\.id))
                }
                .accessibilityIdentifier("inbox.all")
            }
            if !settings.isVIP, let quota {
                Text(String(format: String(localized: "import.slotsLeft"), quota.remaining))
                    .font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("inbox.allowance")
            }
            if !items.isEmpty {
                if !readable {
                    Text(String(localized: "tray.unreadable")).font(.footnote).foregroundStyle(.secondary)
                } else if items.count > available {
                    Text(String(format: String(localized: "import.over"), items.count - available))
                    if available > 0 {
                        Button(String(format: String(localized: "import.first"), available)) {
                            selection = Set(items.prefix(available).map(\.id))
                        }
                    }
                } else {
                    if !locations.isEmpty {
                        Picker(String(localized: "folders.selectTarget.title"), selection: $destination) {
                            Text(String(localized: "folders.root")).tag(nil as UUID?)
                            ForEach(locations) { Text($0.path).tag(Optional($0.id)) }
                        }
                    }
                    Button {
                        let target = destination
                        perform { receiver, library in
                            saved = try await receiver.accept(items, library: library, folder: target) { completed = $0 }
                        }
                    } label: {
                        Label(String(localized: "tray.import"), systemImage: "lock.fill")
                            .fontWeight(.semibold)
                    }
                    .accessibilityIdentifier("inbox.import")
                }
                Button(String(localized: "tray.discard"), role: .destructive) { confirmDiscard = true }
                    .accessibilityIdentifier("inbox.discard")
            }
        }
        .buttonStyle(.borderless)
    }

    private func row(_ item: InboxItem) -> some View {
        Button {
            if !selection.insert(item.id).inserted { selection.remove(item.id) }
        } label: {
            HStack(spacing: 12) {
                ProtectionSelectionIcon(selected: selection.contains(item.id))
                VStack(alignment: .leading, spacing: 4) {
                    if let receipt = item.receipt {
                        Text(receipt.name).font(.body.weight(.medium)).lineLimit(2).foregroundStyle(.primary)
                        let size = ByteCountFormatter.string(fromByteCount: Int64(receipt.bytes), countStyle: .file)
                        Text(size + " · " + receipt.sent.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text(String(localized: "inbox.invalid")).foregroundStyle(.secondary) }
                    if item.imported { Text(String(localized: "tray.imported")).font(.caption) }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection.contains(item.id) ? .isSelected : [])
        .accessibilityIdentifier("inbox.item.\(item.id)")
    }

    private func perform(_ action: ((OwnerInbox, OwnerLibrary) async throws -> Void)? = nil) {
        guard owner.active, operation == nil else { return }
        failure = nil
        canPauseAfterFailure = false
        completed = 0
        saved = nil
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                let library = try OwnerLibrary(context: context, auth: owner.auth)
                let receiver = try OwnerInbox.system()
                if let action { try await action(receiver, library) }
                let state = try await receiver.snapshot(library: library)
                guard owner.active, !Task.isCancelled else { return }
                quota = try ImportQuota(in: library.writer())
                snapshot = state
                selection = action != nil ? [] : selection.intersection(state.items.map(\.id))
                NotificationCenter.default.post(name: .inboxDidChange, object: nil)
            } catch {
                guard owner.active, !Task.isCancelled else { return }
                let registered = (try? OwnerInbox.system().inbox.hasRegistration) == true
                if snapshot?.enabled != registered { snapshot = nil }
                canPauseAfterFailure = registered && snapshot == nil
                failure = (error as? LocalizedError)?.errorDescription ?? String(localized: "inbox.invalid")
            }
        }
    }
}
