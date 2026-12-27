import QuickLook
import SwiftData
import SwiftUI

struct BackupBrowser: View {
    let backup: VerifiedBackup
    let input: URL
    let password: String

    @Environment(\.modelContext) private var context
    @EnvironmentObject private var auth: AuthenticationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var filter = BackupFilter()
    @State private var selected = Set<UUID>()
    @State private var work: Task<Void, Never>?
    @State private var completed = 0
    @State private var token = UUID()
    @State private var originals: RetrievedOriginals?
    @State private var presenting = false
    @State private var previewing = false
    @State private var confirm = false
    @State private var success = false
    @State private var error: String?
    @State private var versions = [UUID: VaultEntry]()
    @State private var differingOnly = false
    @State private var comparing: VaultEntry?
    @State private var copies = Set<UUID>()
    @State private var comparisonUnavailable = false

    var body: some View {
        let items = backup.manifest.entries
        NavigationStack {
            Group {
                if work != nil {
                    VStack(spacing: 24) {
                        ProgressView(value: Double(completed), total: Double(max(1, items.count))) {
                            Text(String(localized: "backup.checking"))
                        }
                        Button(String(localized: "common.cancel")) { cancel() }
                    }
                    .padding(30)
                } else {
                    let eligible = differingOnly ? Set(versions.keys) : nil
                    results(filter.matches(in: backup, eligible: eligible))
                }
            }
            .navigationTitle(String(localized: "originals.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.close")) { cancel(); dismiss() }
                        .accessibilityIdentifier("originals.close")
                }
            }
        }
        .alert(String(localized: "originals.save"), isPresented: $confirm) {
            Button(String(localized: "common.cancel"), role: .cancel) {}
            Button(String(localized: "common.save")) { extract(selected, preview: false) }
        } message: { Text(String(localized: "originals.warning")) }
        .alert(String(localized: "common.error"), isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button(String(localized: "common.ok")) {}
        } message: { Text(error ?? "") }
        .sheet(isPresented: $presenting, onDismiss: releaseFiles) {
            if let files = originals, previewing {
                OriginalPreview(urls: files.urls)
            } else if let files = originals {
                let generation = auth.presentationGeneration
                let request = token
                FilesExportPicker(urls: [files.exportURL]) { saved in
                    guard auth.canPresentSensitiveResult(generation), GuestModeManager.shared.isOwnerMode,
                          request == token else { return }
                    if saved {
                        success = true
                        selected.removeAll()
                    }
                    presenting = false
                }
                .ignoresSafeArea()
            }
        }
        .task { loadVersions() }
        .sheet(item: $comparing) { archived in
            if let local = versions[archived.id] {
                BackupVersionView(local: local, archived: archived, backup: backup, input: input,
                                  password: password, alreadySaved: copies.contains(archived.id)) {
                    copies.insert(archived.id)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            comparing = nil
            versions.removeAll()
            cancel()
            dismiss()
        }
        .onDisappear { if originals == nil { cancel() } }
    }

    private func results(_ matches: [VaultEntry]) -> some View {
        List {
            Section {
                Label(String(localized: "originals.hint"), systemImage: "externaldrive.badge.checkmark")
                    .font(.callout).foregroundStyle(.secondary)
                if success {
                    Label(String(localized: "originals.saved"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.vaultAccent).accessibilityIdentifier("originals.saved")
                }
                Picker(String(localized: "backup.type"), selection: $filter.module) {
                    Text(String(localized: "spaces.all")).tag(nil as FolderModule?)
                    ForEach(FolderModule.allCases, id: \.rawValue) { module in
                        Label(module.protectionName, systemImage: module.protectionIcon).tag(module as FolderModule?)
                    }
                }
                if !versions.isEmpty {
                    Toggle(String(format: String(localized: "versions.only"), versions.count), isOn: $differingOnly)
                        .accessibilityIdentifier("versions.filter")
                } else if comparisonUnavailable {
                    Text(String(localized: "versions.unavailable"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                if matches.isEmpty {
                    Text(String(localized: "library.noMatches")).foregroundStyle(.secondary)
                } else {
                    Button {
                        selected = selected.count == matches.count ? [] : Set(matches.map(\.id))
                    } label: {
                        HStack {
                            Text(selected.count == matches.count ? String(localized: "export.deselectAll") :
                                    String(localized: "export.selectAll"))
                            Spacer()
                            Text(matches.count, format: .number)
                                .monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                    }
                    .accessibilityValue(Text(matches.count, format: .number))
                    .accessibilityIdentifier("originals.selectAll")
                }
                ForEach(matches) { item in
                    VStack(spacing: 6) {
                        row(item)
                        if versions[item.id] != nil {
                            Button { comparing = item } label: {
                                Label(copies.contains(item.id) ? String(localized: "versions.saved") :
                                        String(localized: "versions.compare"),
                                      systemImage: copies.contains(item.id) ? "checkmark.circle" : "rectangle.split.2x1")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("versions.compare." + item.id.uuidString)
                        }
                    }
                }
            }
        }
        .searchable(text: $filter.text, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(String(localized: "backup.search")))
        .onChange(of: filter.text) { _, _ in selected.removeAll() }
        .onChange(of: filter.module) { _, _ in selected.removeAll() }
        .onChange(of: differingOnly) { _, _ in selected.removeAll() }
        .safeAreaInset(edge: .bottom) {
            if !selected.isEmpty {
                Button {
                    confirm = true
                } label: {
                    Label(String(format: String(localized: "originals.batch"), selected.count),
                          systemImage: "square.and.arrow.down")
                        .font(.headline).frame(maxWidth: 520, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
                .padding().background(.regularMaterial)
                .accessibilityIdentifier("originals.save")
            }
        }
    }

    private func loadVersions() {
        do {
            let library = try OwnerLibrary(context: context, auth: auth)
            versions = try library.availability(for: backup).versions
            comparisonUnavailable = false
        } catch {
            // A local database or folder problem must not block file retrieval.
            comparisonUnavailable = true
            differingOnly = false
            versions.removeAll()
        }
    }

    private func row(_ item: VaultEntry) -> some View {
        let title = backup.diaryTitles[item.id] ?? item.filename
        let name = title.isEmpty ? String(localized: "secretNote.defaultTitle") : title
        let module = FolderModule(rawValue: item.kind) ?? .document
        let count = backup.diarySizes[item.id] ?? item.size
        return HStack(spacing: 12) {
            Button {
                if !selected.insert(item.id).inserted { selected.remove(item.id) }
            } label: {
                ProtectionSelectionIcon(selected: selected.contains(item.id))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(name)
            .accessibilityAddTraits(selected.contains(item.id) ? .isSelected : [])
            .accessibilityIdentifier("originals.select." + item.id.uuidString)
            Button {
                extract([item.id], preview: true)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.body.weight(.medium)).lineLimit(2)
                        Label(ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
                              + " · " + item.createdAt.formatted(date: .abbreviated, time: .omitted),
                              systemImage: item.isLivePhoto ? "livephoto" : module.protectionIcon)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "eye").foregroundStyle(Color.vaultAccent)
                }
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("originals.preview." + item.id.uuidString)
        }
        .buttonStyle(.plain)
    }

    private func extract(_ ids: Set<UUID>, preview: Bool) {
        guard work == nil else { return }
        let generation = auth.presentationGeneration
        let request = UUID()
        token = request
        success = false
        completed = 0
        work = Task { @MainActor in
            defer { if token == request { work = nil } }
            do {
                let library = try OwnerLibrary(context: context, auth: auth)
                let update = BackupProgress.forDisplay {
                    if token == request { completed = $0.completed }
                }
                let result = try await library.retrieveBackup(input, password: password, preview: backup,
                                                              selected: ids, progress: update)
                guard !Task.isCancelled, token == request, auth.canPresentSensitiveResult(generation) else {
                    result.discard()
                    return
                }
                previewing = preview
                originals = result
                presenting = true
            } catch {
                guard token == request, auth.canPresentSensitiveResult(generation), !Task.isCancelled else { return }
                self.error = (error as? BackupProblem ?? .invalid).localizedDescription
            }
        }
    }

    private func cancel() {
        token = UUID()
        work?.cancel()
        work = nil
        presenting = false
        releaseFiles()
    }

    // The system may dismiss the picker before its delegate reports completion.
    // Release the files without invalidating a pending reply for this request.
    private func releaseFiles() {
        originals?.discard()
        originals = nil
    }
}

private struct OriginalPreview: View {
    let urls: [URL]
    @State private var index = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let url = urls[index]
        NavigationStack {
            Group {
                if url.pathExtension.lowercased() == "pdf" {
                    PDFReaderView(url: url)
                } else if QLPreviewController.canPreview(url as NSURL) {
                    QuickLookPreview(url: url).id(url)
                } else {
                    ContentUnavailableView(String(localized: "filePreview.unsupported"), systemImage: "doc")
                }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.done")) { dismiss() }
                        .accessibilityIdentifier("originals.done")
                }
                if urls.count > 1 {
                    ToolbarItem(placement: .bottomBar) {
                        Picker(String(localized: "originals.title"), selection: $index) {
                            ForEach(urls.indices, id: \.self) { Text(urls[$0].lastPathComponent).tag($0) }
                        }
                    }
                }
            }
        }
    }
}
