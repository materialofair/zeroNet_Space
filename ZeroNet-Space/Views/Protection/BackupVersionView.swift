import SwiftData
import SwiftUI

/// Both documents stay encrypted at rest. Show only a short excerpt in the
/// authenticated sheet, and always write a separate, editable record.
struct BackupVersionView: View {
    let local: VaultEntry
    let archived: VaultEntry
    let backup: VerifiedBackup
    let input: URL
    let password: String
    let alreadySaved: Bool
    let didSave: () -> Void

    @Environment(\.modelContext) private var context
    @EnvironmentObject private var auth: AuthenticationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var excerpts: BackupVersions?
    @State private var loading = true
    @State private var full = false
    @State private var saved = false
    @State private var confirming = false
    @State private var failure: String?
    @State private var copying: Task<Void, Never>?
    @State private var completed = 0

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    ProgressView(String(localized: "backup.checking"))
                } else {
                    section(local, excerpt: excerpts?.local, onDevice: true)
                    section(archived, excerpt: excerpts?.archived, onDevice: false)
                    if local.folderID != archived.folderID || local.tags != archived.tags || local.pinned != archived.pinned {
                        Text(String(localized: "versions.details"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    actions
                }
            }
            .navigationTitle(String(localized: "versions.compare"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copying == nil ? String(localized: "common.close") : String(localized: "common.cancel")) {
                        close()
                    }
                    .accessibilityIdentifier("versions.close")
                }
            }
        }
        .task { await load() }
        .interactiveDismissDisabled(copying != nil)
        .alert(String(localized: "versions.keep"), isPresented: $confirming) {
            Button(String(localized: "common.cancel"), role: .cancel) {}
            Button(String(localized: "common.save")) { keep() }
        } message: {
            Text(archived.isDiary ? String(localized: "versions.notePolicy") : String(localized: "versions.filePolicy"))
        }
        .onDisappear { reset() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in close() }
    }

    private func section(_ entry: VaultEntry, excerpt: BackupVersions.Excerpt?, onDevice: Bool) -> some View {
        let fallback = entry.isDiary ? (onDevice ? "" : backup.diaryTitles[entry.id] ?? "") : entry.filename
        let name = excerpt?.title ?? fallback
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(name.isEmpty ? String(localized: "secretNote.defaultTitle") : name)
                    .font(.headline)
                Text(entry.modifiedAt, format: .dateTime.year().month().day().hour().minute().second())
                    .font(.subheadline).foregroundStyle(.secondary)
                if let excerpt {
                    if !excerpt.text.isEmpty { Text(excerpt.text) }
                    if excerpt.photos > 0 {
                        Label(String(format: String(localized: "versions.photos"), excerpt.photos), systemImage: "photo")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if !entry.isDiary {
                    Label(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file),
                          systemImage: entry.isLivePhoto ? "livephoto" : "doc")
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(onDevice ? "versions.local" : "versions.archive")
        } header: {
            Text(onDevice ? String(localized: "versions.local") : String(localized: "versions.archive"))
        }
    }

    private var actions: some View {
        Section {
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary).accessibilityIdentifier("versions.error")
            }
            if alreadySaved || saved {
                Label(String(localized: "versions.saved"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.vaultAccent)
                    .accessibilityIdentifier("versions.saved")
            } else if full {
                Label(String(localized: "versions.full"), systemImage: "externaldrive")
                    .font(.callout)
                    .accessibilityIdentifier("versions.full")
            } else if copying != nil {
                ProgressView(value: Double(completed), total: Double(max(1, backup.manifest.entries.count))) {
                    Text(String(localized: "backup.checking"))
                }
            } else if failure == nil {
                Button {
                    confirming = true
                } label: {
                    Label(String(localized: "versions.keep"), systemImage: "plus.square.on.square")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("versions.keep")
            }
        } footer: {
            if !full {
                Text(archived.isDiary ? String(localized: "versions.notePolicy") : String(localized: "versions.filePolicy"))
            }
        }
    }

    private func load() async {
        let generation = auth.presentationGeneration
        defer { loading = false }
        do {
            let library = try OwnerLibrary(context: context, auth: auth)
            if local.isDiary {
                let result = try await library.compareDiary(local, with: input, password: password, preview: backup)
                guard !Task.isCancelled, auth.canPresentSensitiveResult(generation) else { return }
                excerpts = result
            } else {
                let available = try library.availability(for: backup)
                guard available.versions[local.id] == local else { throw BackupProblem.changed }
                full = available.remaining == 0
            }
        } catch {
            guard !Task.isCancelled, auth.canPresentSensitiveResult(generation) else { return }
            failure = String(localized: "versions.unavailable")
        }
    }

    private func keep() {
        guard copying == nil, !full, !saved, !alreadySaved, !loading, failure == nil else { return }
        let generation = auth.presentationGeneration
        copying = Task { @MainActor in
            defer { copying = nil }
            do {
                let library = try OwnerLibrary(context: context, auth: auth)
                let update = BackupProgress.forDisplay { completed = $0.completed }
                try await library.restoreBackup(input, password: password, preview: backup,
                                                selected: [archived.id], copying: local, progress: update)
                guard !Task.isCancelled, auth.canPresentSensitiveResult(generation) else { return }
                saved = true
                didSave()
            } catch {
                guard !Task.isCancelled, auth.canPresentSensitiveResult(generation) else { return }
                if error is ImportQuota.LimitReached { full = true }
                else { failure = (error as? BackupProblem ?? .invalid).localizedDescription }
            }
        }
    }

    private func close() {
        reset()
        dismiss()
    }

    private func reset() {
        copying?.cancel()
        copying = nil
        confirming = false
        excerpts = nil
    }
}
