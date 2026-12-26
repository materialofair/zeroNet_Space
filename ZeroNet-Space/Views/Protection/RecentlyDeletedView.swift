import SwiftData
import SwiftUI

struct RecentlyDeletedView: View {
    @EnvironmentObject private var auth: AuthenticationViewModel
    @Environment(\.modelContext) private var context
    @Query(sort: \VaultTrashItem.deletedAt, order: .reverse) private var items: [VaultTrashItem]
    @State private var selected = Set<UUID>()
    @State private var confirmPurge = false
    @State private var job: Task<Void, Never>?
    @State private var errorText: String?
    @State private var cleanupFailed = false

    private var available: [VaultTrashItem] { items.filter { !$0.purging && $0.expiresAt > Date() } }
    private var selectedRows: [VaultTrashItem] { available.filter { selected.contains($0.id) } }

    var body: some View {
        List {
            if cleanupFailed {
                Section {
                    Text(String(localized: "trash.cleanupFailed")).foregroundStyle(.secondary)
                    Button(String(localized: "common.retry"), action: clean)
                }
            }
            if available.isEmpty {
                ContentUnavailableView(String(localized: "trash.empty"), systemImage: "trash",
                                       description: Text(String(localized: "trash.help")))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(available, id: \.id) { row in
                        Button {
                            if !selected.insert(row.id).inserted { selected.remove(row.id) }
                        } label: {
                            TrashRow(row: row, selected: selected.contains(row.id))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected.contains(row.id) ? .isSelected : [])
                        .accessibilityIdentifier("trash.row.\(row.id)")
                    }
                } header: {
                    Text(String(localized: "trash.help")).textCase(nil)
                } footer: {
                    Text(String(localized: "trash.folderHint"))
                }
            }
        }
        .navigationTitle(String(localized: "trash.title"))
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !available.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selected.count == available.count ? String(localized: "export.deselectAll") :
                            String(localized: "common.selectAll")) {
                        selected = selected.count == available.count ? [] : Set(available.map(\.id))
                    }
                    .accessibilityIdentifier("trash.selectAll")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selected.isEmpty {
                VStack(spacing: 10) {
                    let bytes = selectedRows.reduce(Int64(0)) { $0 + $1.byteCount }
                    Text(String(format: String(localized: "protection.selected"), selected.count)
                         + " · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) { actions.fixedSize() }
                        VStack { actions }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(12)
                .background(.regularMaterial)
            }
        }
        .disabled(job != nil)
        .overlay {
            if job != nil {
                ProgressView().padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .alert(String(localized: "trash.purge"), isPresented: $confirmPurge) {
            Button(String(localized: "trash.purge"), role: .destructive) { perform(purge: true) }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: {
            Text(String(format: String(localized: "trash.warning"), selected.count))
        }
        .alert(String(localized: "common.error"), isPresented: Binding(
            get: { errorText != nil }, set: { if !$0 { errorText = nil } }
        )) {
            Button(String(localized: "common.ok")) {}
        } message: { Text(errorText ?? "") }
        .onAppear(perform: clean)
        .onChange(of: items.map(\.id)) { _, ids in selected.formIntersection(ids) }
        .onDisappear { job?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            job?.cancel()
            selected.removeAll()
            errorText = nil
            confirmPurge = false
        }
    }

    @ViewBuilder private var actions: some View {
        Button(role: .destructive) { confirmPurge = true } label: {
            Text(String(localized: "trash.purge"))
        }
        .accessibilityIdentifier("trash.purge")
        Button { perform(purge: false) } label: {
            Label(String(localized: "trash.restore"), systemImage: "arrow.uturn.backward")
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("trash.restore")
    }

    private func clean() {
        do {
            try OwnerLibrary(context: context, auth: auth).collectExpiredTrash()
            cleanupFailed = false
        } catch { cleanupFailed = true }
    }

    private func perform(purge: Bool) {
        let ids = selected
        let generation = auth.presentationGeneration
        guard job == nil, !ids.isEmpty else { return }
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let library = try OwnerLibrary(context: context, auth: auth)
                if purge { try library.purgeTrash(ids) }
                else { try await library.restoreTrash(ids) }
                selected.removeAll()
            } catch {
                guard !Task.isCancelled, auth.canPresentSensitiveResult(generation) else { return }
                errorText = String(localized: "trash.failed")
                cleanupFailed = items.contains(where: \.purging)
            }
        }
    }
}

private struct TrashRow: View {
    let row: VaultTrashItem
    let selected: Bool
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var auth: AuthenticationViewModel
    @State private var title: String?

    var body: some View {
        HStack(spacing: 12) {
            ProtectionSelectionIcon(selected: selected)
            VStack(alignment: .leading, spacing: 5) {
                Text(title ?? String(localized: "common.loading")).font(.body.weight(.medium)).lineLimit(2)
                let expiry = row.expiresAt.formatted(date: .abbreviated, time: .shortened)
                Text(String(format: String(localized: "trash.expires"), expiry))
                    .font(.caption).foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: row.byteCount, countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine)
        .task(id: row.id) {
            do {
                let name = try await OwnerLibrary(context: context, auth: auth).trashTitle(row)
                title = name.isEmpty ? String(localized: "secretNote.defaultTitle") : name
            } catch {
                if !Task.isCancelled { title = String(localized: "spaces.unreadable") }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in title = nil }
    }
}
