import SwiftData
import SwiftUI

struct VaultCheckView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var auth: AuthenticationViewModel
    @Query private var folders: [VaultFolder]
    @State private var report: VaultCheck?
    @State private var selected = Set<UUID>()
    @State private var preview: MediaItem?
    @State private var job: Task<Void, Never>?
    @State private var pending: GuestDeletion?
    @State private var confirm = false
    @State private var failed = false
    @State private var completed = 0
    @State private var total = 0
    @State private var moved = false

    private var paths: [UUID: String] {
        let locations = FolderModule.allCases.flatMap { folderLocations(in: folders, module: $0) }
        return Dictionary(locations.map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a })
    }

    var body: some View {
        List {
            if moved {
                Label(String(localized: "check.moved"), systemImage: "checkmark.circle")
                    .foregroundStyle(Color.vaultAccent).accessibilityIdentifier("check.moved")
            }
            if job != nil {
                Section {
                    ProgressView(value: Double(completed), total: Double(max(1, total))) {
                        Text(String(format: String(localized: "protection.progress"), completed, total))
                    }
                    Button(String(localized: "common.cancel")) { job?.cancel() }
                } footer: { Text(String(localized: "check.help")) }
            } else if let report {
                results(report)
            } else {
                Section {
                    if failed { Text(String(localized: "protection.error")) }
                    Button(String(localized: "check.run")) { start() }
                        .accessibilityIdentifier("check.run")
                } footer: { Text(String(localized: "check.help")) }
            }
        }
        .navigationTitle(String(localized: "check.title"))
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if let report, !selected.isEmpty {
                let size = report.duplicates.flatMap(\.members).filter { selected.contains($0.id) }
                    .reduce(Int64(0)) { $0 + $1.size }
                VStack(spacing: 8) {
                    Text(String(format: String(localized: "protection.selected"), selected.count)
                         + " · " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(role: .destructive) { confirm = true } label: {
                        Label(String(localized: "check.move"), systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!VaultCheck.allowsRemoval(selected, groups: report.duplicates))
                    .accessibilityIdentifier("check.move")
                }
                .padding(12).frame(maxWidth: .infinity).background(.regularMaterial)
            }
        }
        .vaultMediaPreview(item: $preview) { item in FolderMediaPreview(item: item) }
        .guestDeletionConfirmation($pending)
        .alert(String(localized: "check.move"), isPresented: $confirm) {
            Button(String(localized: "common.delete"), role: .destructive) { removeDuplicates() }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: {
            Text(String(format: String(localized: "trash.confirm"), selected.count))
        }
        .onDisappear { job?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultLibraryChanged)) { _ in
            report = nil
            selected.removeAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            job?.cancel()
            selected.removeAll()
            report = nil
            preview = nil
            confirm = false
        }
    }

    @ViewBuilder private func results(_ report: VaultCheck) -> some View {
        let locations = paths
        Section {
            Label(String(format: String(localized: "check.readable"), report.checked - report.unreadable.count, report.checked),
                  systemImage: report.unreadable.isEmpty ? "checkmark.shield.fill" : "exclamationmark.triangle")
                .font(.headline)
                .foregroundStyle(report.unreadable.isEmpty ? Color.vaultAccent : Color.orange)
                .accessibilityIdentifier("check.result")
            if report.duplicates.isEmpty {
                Text(String(localized: "check.none")).foregroundStyle(.secondary)
            } else {
                LabeledContent(String(localized: "check.savings"),
                               value: ByteCountFormatter.string(fromByteCount: report.savings, countStyle: .file))
                    .accessibilityIdentifier("check.savings")
            }
            Button(String(localized: "check.run")) { start() }
                .accessibilityIdentifier("check.run")
        } footer: { Text(String(localized: "check.help")) }
        if !report.unreadable.isEmpty {
            Section {
                ForEach(report.unreadable) { entry in
                    description(entry, locations: locations)
                }
            } header: { Text(String(localized: "check.unreadable")) }
            footer: { Text(String(localized: "check.unreadableHint")) }
        }
        if !report.duplicates.isEmpty {
            Section {
                Button {
                    selected = selected.isEmpty ? Set(report.duplicates.flatMap { $0.members.dropLast().map(\.id) }) : []
                } label: {
                    Text(selected.isEmpty ? String(localized: "check.keepOldest") : String(localized: "export.deselectAll"))
                }
                .accessibilityIdentifier("check.suggest")
            } footer: { Text(String(localized: "check.keepHint")) }
            ForEach(report.duplicates) { group in
                let remaining = group.members.lazy.filter { !selected.contains($0.id) }.prefix(2).count
                Section {
                    ForEach(group.members) { entry in
                        HStack(spacing: 12) {
                            let chosen = selected.contains(entry.id)
                            let last = !chosen && remaining == 1
                            Button {
                                if chosen { selected.remove(entry.id) }
                                else if !last { selected.insert(entry.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    ProtectionSelectionIcon(selected: chosen)
                                    description(entry, locations: locations)
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(last)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                            .accessibilityIdentifier("check.select.\(entry.id)")
                            previewButton(entry)
                        }
                    }
                } header: {
                    Text(String(format: String(localized: "check.group"), group.members.count))
                }
            }
        }
        if !report.largest.isEmpty {
            Section(String(localized: "check.largest")) {
                ForEach(report.largest) { entry in
                    HStack {
                        description(entry, locations: locations)
                        previewButton(entry)
                    }
                }
            }
        }
    }

    private func description(_ entry: VaultEntry, locations: [UUID: String]) -> some View {
        let module = FolderModule(rawValue: entry.kind) ?? .document
        return VStack(alignment: .leading, spacing: 4) {
            Text(entry.isDiary ? module.protectionName : entry.filename).lineLimit(2)
            Label(entry.folderID.flatMap { locations[$0] } ?? String(localized: "folders.root"),
                  systemImage: module.protectionIcon)
                .lineLimit(2)
                .foregroundStyle(.secondary).font(.caption)
            let date = entry.createdAt.formatted(date: .abbreviated, time: .shortened)
            Text(entry.isDiary ? date : date + " · " + ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func previewButton(_ entry: VaultEntry) -> some View {
        Button {
            do {
                _ = try OwnerLibrary(context: context, auth: auth)
                let id = entry.id
                var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
                descriptor.fetchLimit = 1
                guard let item = try context.fetch(descriptor).first, VaultEntry(item) == entry
                else { throw BackupProblem.changed }
                preview = item
            } catch {
                report = nil
                selected.removeAll()
                failed = true
            }
        } label: {
            Image(systemName: "eye").frame(width: 44, height: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(String(localized: "folders.preview") + ", " + entry.filename)
    }

    private func removeDuplicates() {
        guard let report, VaultCheck.allowsRemoval(selected, groups: report.duplicates) else { return }
        let ids = selected
        pending = GuestDeletion(ids: ids, report: report) {
            moved = true
            self.report = nil
            selected.removeAll()
        }
    }

    private func start() {
        guard job == nil else { return }
        let generation = auth.presentationGeneration
        selected.removeAll()
        moved = false
        failed = false
        completed = 0
        total = 0
        report = nil
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let library = try OwnerLibrary(context: context, auth: auth)
                report = try await library.checkLibrary { completed = $0; total = $1 }
            } catch {
                failed = !Task.isCancelled && auth.canPresentSensitiveResult(generation)
            }
        }
    }
}
