import SwiftData
import SwiftUI

/// A batch export can only narrow the original selection. The owner screen
/// starts empty and allows selecting across all five libraries.
struct ShareSelectionView: View {
    let allowed: Set<UUID>?
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var auth: AuthenticationViewModel
    @State private var data: Source?
    @State private var selection: Set<UUID>
    @State private var filter = BackupFilter()
    @State private var failed = false
    @State private var attempt = UUID()
    @State private var reviewing = false
    @State private var showSelected = false

    init(allowed: Set<UUID>? = nil) {
        self.allowed = allowed
        _selection = State(initialValue: allowed ?? [])
    }

    private struct Source {
        let manifest: BackupManifest
        let titles: [UUID: String]
        let folders: [UUID: String]
        let eligible: Set<UUID>
        let excluded: Bool
    }

    private var chosen: [VaultEntry] {
        data?.manifest.entries.filter { selection.contains($0.id) } ?? []
    }

    var body: some View {
        Group {
            if let data {
                contents(data)
            } else if failed {
                VStack(spacing: 15) {
                    Text(String(localized: "protection.error"))
                    Button(String(localized: "common.retry")) { attempt = UUID() }
                }
            } else {
                ProgressView(String(localized: "common.loading"))
            }
        }
        .navigationTitle(String(localized: "packet.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .navigationDestination(isPresented: $reviewing) { BackupView(mode: .share(chosen)) }
        .task(id: attempt) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            selection = []
            reviewing = false
            data = nil
            filter = BackupFilter()
        }
    }

    private func contents(_ source: Source) -> some View {
        let visible = filter.matches(in: source.manifest, titles: source.titles, eligible: source.eligible)
        let items = showSelected ? chosen : visible
        let ids = Set(items.map(\.id))
        let all = ids.isSubset(of: selection)
        return List {
            if source.excluded {
                Label(String(localized: "packet.excluded"), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                if !showSelected {
                    Picker(String(localized: "backup.type"), selection: $filter.module) {
                        Text(String(localized: "spaces.all")).tag(nil as FolderModule?)
                        ForEach(FolderModule.allCases, id: \.rawValue) { module in
                            Label(module.protectionName, systemImage: module.protectionIcon).tag(module as FolderModule?)
                        }
                    }
                }
                Toggle(String(localized: "packet.only"), isOn: $showSelected)
                    .accessibilityIdentifier("packet.only")
            } footer: {
                Text(String(localized: "packet.contents"))
            }
            Section {
                if !items.isEmpty {
                    Button {
                        if all { selection.subtract(ids) } else { selection.formUnion(ids) }
                    } label: {
                        HStack {
                            Text(all ? String(localized: "export.deselectAll") : String(localized: "common.selectAll"))
                            Spacer()
                            Text(items.count, format: .number).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("packet.all")
                } else {
                    ContentUnavailableView.search
                }
                ForEach(items) { item in row(item, source: source) }
            }
        }
        .searchable(text: $filter.text, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(String(localized: "backup.search")))
        .onChange(of: filter.text) { _, next in if !next.isEmpty { showSelected = false } }
        .onChange(of: showSelected) { _, only in
            if only { filter = BackupFilter() }
        }
        .safeAreaInset(edge: .bottom) {
            Button { reviewing = true } label: {
                Label(String(format: String(localized: "packet.review"), selection.count), systemImage: "lock.doc")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .disabled(selection.isEmpty)
            .accessibilityIdentifier("packet.review")
            .padding(.horizontal, 20).padding(.vertical, 8)
            .background(.regularMaterial)
        }
        .tint(.vaultAccent)
        .scrollDismissesKeyboard(.interactively)
    }

    private func row(_ entry: VaultEntry, source: Source) -> some View {
        let module = FolderModule(rawValue: entry.kind) ?? .document
        let name = source.titles[entry.id] ?? entry.filename
        return Button {
            if !selection.insert(entry.id).inserted { selection.remove(entry.id) }
        } label: {
            HStack(spacing: 14) {
                ProtectionSelectionIcon(selected: selection.contains(entry.id))
                VStack(alignment: .leading, spacing: 5) {
                    Text(name.isEmpty ? String(localized: "secretNote.defaultTitle") : name)
                        .font(.body.weight(.medium)).lineLimit(2)
                    Label(module.protectionName + " · " + entry.createdAt.formatted(date: .abbreviated, time: .omitted),
                          systemImage: module.protectionIcon)
                        .font(.caption).foregroundStyle(.secondary)
                    if let folder = entry.folderID.flatMap({ source.folders[$0] }) {
                        Label(folder, systemImage: "folder").lineLimit(1).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("packet.item.\(entry.id)")
        .accessibilityAddTraits(selection.contains(entry.id) ? .isSelected : [])
    }

    private func load() async {
        guard data == nil else { return }
        failed = false
        do {
            let library = try OwnerLibrary(context: context, auth: auth)
            let manifest = try library.inventory().manifest
            guard Set(manifest.entries.map(\.id)).count == manifest.entries.count else { throw BackupProblem.changed }
            let storage = library.resources.diary
            let key = try library.key()
            var titles = [UUID: String]()
            var eligible = Set(manifest.entries.map(\.id))
            if let allowed {
                guard eligible.isSuperset(of: allowed) else { throw BackupProblem.changed }
                eligible = allowed
            }
            let requested = eligible.count
            for entry in manifest.entries where entry.isDiary && eligible.contains(entry.id) {
                do {
                    let source = try library.diarySource(entry.id)
                    titles[entry.id] = try await vaultWork {
                        String(try source.read(using: storage, key: key).title.prefix(256))
                    }
                } catch {
                    _ = try library.key()
                    eligible.remove(entry.id)
                }
            }
            _ = try library.key()
            let folders = Dictionary(manifest.folders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            selection.formIntersection(eligible)
            data = Source(manifest: manifest, titles: titles, folders: folders, eligible: eligible,
                          excluded: eligible.count != requested)
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
