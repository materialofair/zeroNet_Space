import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct BackupView: View {
    enum Mode: Equatable { case create, restore, share([VaultEntry]) }
    let mode: Mode

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var auth: AuthenticationViewModel
    @State private var password = ""
    @State private var confirmation = ""
    @State private var input: URL?
    @State private var output: URL?
    @State private var preview: VerifiedBackup?
    @State private var availability: BackupAvailability?
    @State private var selection = Set<UUID>()
    @State private var filter = BackupFilter()
    @State private var choosing = false
    @State private var browsing = false
    @State private var saving = false
    @State private var sharing = false
    @State private var confirmTransfer = false
    @State private var confirmRestore = false
    @State private var saved = false
    @State private var restored: String?
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @State private var progress: BackupProgress?
    @State private var request = UUID()
    @FocusState private var field: Int?

    init(mode: Mode, input: URL? = nil) {
        self.mode = mode
        _input = State(initialValue: mode == .restore ? input : nil)
    }

    private var sharedItems: [VaultEntry]? {
        if case .share(let entries) = mode { return entries }
        return nil
    }

    private var delivery: String {
        String(format: String(localized: "packet.delivery"), String(localized: "backup.open"))
    }

    private var savedMessage: String {
        sharedItems == nil ? String(localized: "backup.saved") : String(localized: "packet.saved")
    }

    private var passwordLabel: String {
        sharedItems == nil ? String(localized: "backup.password") : String(localized: "packet.password")
    }

    private var title: String {
        switch mode {
        case .create: String(localized: "backup.create")
        case .restore: String(localized: "backup.open")
        case .share: String(localized: "packet.title")
        }
    }

    private var foldersOnly: Bool {
        guard let availability else { return false }
        return availability.eligible.isEmpty && availability.missingFolders > 0
    }

    private var restoreTitle: String {
        foldersOnly ? String(localized: "backup.restoreFolders") : String(localized: "backup.restore")
    }

    var body: some View {
        let results = work == nil ? matchingEntries() : []
        Form {
            if saved || restored != nil {
                completion
                if saved { BackupReaderExport() }
            } else if work != nil {
                activity
            } else if let preview {
                verifiedSummary(preview)
                if mode != .restore {
                    Section {
                        if sharedItems != nil {
                            primaryButton(String(localized: "packet.send"), icon: "square.and.arrow.up",
                                          id: "packet.send") { sharing = true }
                        }
                        if sharedItems == nil {
                            primaryButton(String(localized: "backup.save"), icon: "square.and.arrow.down",
                                          id: "backup.save") { saving = true }
                            Button { confirmTransfer = true } label: {
                                Label(String(localized: "transfer.send"), systemImage: "iphone.gen3.radiowaves.left.and.right")
                                    .frame(maxWidth: .infinity, minHeight: 36)
                            }
                            .buttonStyle(.bordered)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                            .accessibilityIdentifier("transfer.send")
                        } else {
                            Button { saving = true } label: {
                                Label(String(localized: "backup.save"), systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity, minHeight: 36)
                            }
                            .buttonStyle(.bordered)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                            .accessibilityIdentifier("backup.save")
                        }
                    } footer: {
                        Text(sharedItems != nil ? delivery : String(localized: "backup.notSaved"))
                    }
                    if sharedItems != nil {
                        Section {
                            ForEach(preview.manifest.entries) { item in
                                let module = FolderModule(rawValue: item.kind) ?? .document
                                let name = preview.diaryTitles[item.id] ?? item.filename
                                Label(name.isEmpty ? String(localized: "secretNote.defaultTitle") : name,
                                      systemImage: module.protectionIcon)
                                    .lineLimit(3)
                            }
                        } header: { Text(String(format: String(localized: "protection.selected"), preview.manifest.entries.count)) }
                    }
                } else if let availability {
                    review(preview, availability: availability, results: results)
                } else {
                    Section {
                        Text(String(localized: "versions.unavailable"))
                            .accessibilityIdentifier("backup.readOnly")
                        browseOriginals
                        Button(String(localized: "backup.choose")) { clear(); choosing = true }
                    }
                }
            } else {
                setup
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if work == nil, let preview, let availability, availability.hasChanges {
                if filter.active {
                    filterBar(results)
                } else {
                    restoreBar(preview, availability: availability)
                }
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .alert(String(localized: "common.error"), isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button(String(localized: "common.ok")) {}
        } message: { Text(error ?? "") }
        .alert(String(localized: "transfer.send"), isPresented: $confirmTransfer) {
            Button(String(localized: "transfer.continue")) { sharing = true }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "transfer.scope"))
        }
        .alert(restoreTitle, isPresented: $confirmRestore) {
            Button(restoreTitle) { restore() }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: {
            if foldersOnly, let availability {
                Text(String(format: String(localized: "backup.confirmFolders"), availability.missingFolders))
            } else {
                Text(String(format: String(localized: "backup.confirm"), selection.count))
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
            guard auth.isAuthenticated, GuestModeManager.shared.isOwnerMode else { return }
            switch result {
            case .success(let url):
                input = url
                password = ""
                field = 1
            case .failure: error = String(localized: "backup.invalid")
            }
        }
        .sheet(isPresented: $browsing) {
            if let preview, let input {
                BackupBrowser(backup: preview, input: input, password: password)
            }
        }
        .sheet(isPresented: $sharing) {
            if let output, mode != .restore, preview != nil, auth.isAuthenticated, GuestModeManager.shared.isOwnerMode {
                ShareSheet(items: [output])
            }
        }
        .sheet(isPresented: $saving) {
            if let output {
                FilesExportPicker(urls: [output]) { success in
                    saving = false
                    guard success, auth.isAuthenticated, GuestModeManager.shared.isOwnerMode else { return }
                    saved = true
                    clear()
                }
                .ignoresSafeArea()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            clear()
            browsing = false
            sharing = false
            confirmTransfer = false
            choosing = false
            saving = false
            confirmRestore = false
            error = nil
        }
        .onDisappear {
            if !saving && !choosing && !browsing && !sharing { clear() }
        }
    }

    @ViewBuilder private var setup: some View {
        if mode == .restore {
            Section {
                Button { choosing = true } label: {
                    Label(String(localized: "backup.choose"), systemImage: "folder")
                }
                .accessibilityIdentifier("backup.choose")
                if let input {
                    Text(input.lastPathComponent).font(.callout).lineLimit(3)
                        .accessibilityIdentifier("backup.filename")
                }
            } footer: {
                Text(String(localized: "backup.preflight"))
            }
        } else if let sharedItems {
            Section {
                Label(String(format: String(localized: "packet.count"), sharedItems.count), systemImage: "lock.doc")
                    .font(.headline).accessibilityIdentifier("packet.count")
                ModuleCounts(counts: sharedItems.reduce(into: [:]) { $0[$1.kind, default: 0] += 1 })
                Text(String(localized: "packet.contents")).font(.callout)
            } footer: { Text(delivery) }
        } else {
            Section {
                Label(String(localized: "backup.scope"), systemImage: "lock.shield")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            } footer: {
                Text(String(localized: "backup.excludes"))
            }
        }
        if mode != .restore || input != nil {
            Section {
                SecureField(passwordLabel, text: $password)
                    .accessibilityIdentifier("backup.password")
                    .focused($field, equals: 1)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(mode != .restore ? .next : .done)
                    .onSubmit { field = mode != .restore ? 2 : nil }
                if mode != .restore {
                    SecureField(String(localized: "backup.repeat"), text: $confirmation)
                        .accessibilityIdentifier("backup.repeat")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($field, equals: 2)
                        .onSubmit { field = nil }
                    if !confirmation.isEmpty && !password.utf8.elementsEqual(confirmation.utf8) {
                        Text(AppConstants.ErrorMessages.passwordMismatch).font(.caption).foregroundStyle(.red)
                    }
                    if !password.isEmpty && password == auth.sessionLoginPassword {
                        Text(String(localized: "backup.separate")).font(.caption).foregroundStyle(.red)
                    }
                }
                BackupCodeButton(generating: mode != .restore) { digits in
                    field = nil
                    password = digits
                    if mode != .restore { confirmation = digits }
                }
            } header: { Text(passwordLabel) }
            footer: {
                if sharedItems != nil {
                    Text(String(localized: "packet.help"))
                } else {
                    Text(mode != .restore ? String(localized: "backup.passwordHelp") : String(localized: "backup.separate"))
                }
            }
            Section {
                if mode != .restore {
                    primaryButton(sharedItems == nil ? String(localized: "backup.build") : String(localized: "packet.build"),
                                  icon: "lock.doc", id: "backup.build", action: create)
                        .disabled(!OwnerLibrary.validBackupPassword(password) ||
                                  !password.utf8.elementsEqual(confirmation.utf8) || password == auth.sessionLoginPassword ||
                                  auth.sessionLoginPassword == nil)
                } else {
                    primaryButton(String(localized: "backup.verify"), icon: "checkmark.shield",
                                  id: "backup.verify", action: verify)
                        .disabled(password.isEmpty || password.utf8.count > 1_024)
                }
            }
        }
    }

    private var completion: some View {
        Section {
            Label(saved ? savedMessage : restored ?? "",
                  systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(Color.vaultAccent)
                .accessibilityIdentifier("backup.completed")
            if saved {
                Text(sharedItems == nil ? String(localized: "backup.verifyCopy") : delivery)
                    .font(.callout).foregroundStyle(.secondary)
                NavigationLink {
                    BackupView(mode: .restore)
                } label: {
                    Label(String(localized: "backup.open"), systemImage: "checkmark.shield")
                }
                .accessibilityIdentifier("backup.verifyCopy")
            }
            Button(String(localized: "common.done")) { dismiss() }
        }
    }

    private var activity: some View {
        Section {
            if let progress {
                ProgressView(value: progress.fraction) {
                    switch progress.phase {
                    case .writing: Text(String(localized: "backup.writing"))
                    case .checking: Text(String(localized: "backup.checking"))
                    case .restoring: Text(String(localized: "backup.restoring"))
                    }
                } currentValueLabel: {
                    Text(String(format: String(localized: "protection.progress"), progress.completed, progress.total))
                }
                .padding(.vertical, 8)
            } else {
                ProgressView(String(localized: "common.loading"))
            }
            Button(String(localized: "common.cancel")) { work?.cancel() }
                .accessibilityIdentifier("backup.cancel")
        } footer: { Text(String(localized: "backup.stay")) }
    }

    private func verifiedSummary(_ backup: VerifiedBackup) -> some View {
        Section {
            Label(sharedItems == nil ? String(localized: "backup.verified") : String(localized: "packet.verified"),
                  systemImage: "checkmark.shield.fill")
                .foregroundStyle(Color.vaultAccent).font(.headline)
                .accessibilityIdentifier("backup.verified")
            Text(backup.manifest.created, format: .dateTime.year().month().day().hour().minute())
                .foregroundStyle(.secondary).font(.subheadline)
            ModuleCounts(counts: backup.manifest.entries.reduce(into: [:]) { $0[$1.kind, default: 0] += 1 })
                .padding(.vertical, 6)
            LabeledContent(String(localized: "backup.folders"), value: "\(backup.manifest.folders.count)")
            LabeledContent(sharedItems == nil ? String(localized: "backup.size") : String(localized: "packet.size"),
                           value: ByteCountFormatter.string(fromByteCount: backup.fileSize, countStyle: .file))
            if backup.omittedThumbnails > 0 {
                Label(String(format: String(localized: "backup.omittedPreviews"), backup.omittedThumbnails),
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("backup.omittedPreviews")
            }
        }
    }

    private func restoreBar(_ backup: VerifiedBackup, availability: BackupAvailability) -> some View {
        let tooMany = availability.mediaCount(selection, in: backup.manifest) > (availability.remaining ?? Int.max)
        return VStack(spacing: 8) {
            if tooMany, let left = availability.remaining {
                Label(String(format: String(localized: "backup.quota"), left), systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.primary).accessibilityIdentifier("backup.quota")
                if !availability.fittingSelection(selection, in: backup.manifest).isEmpty {
                    Button(String(localized: "backup.fit")) {
                        selection = availability.fittingSelection(selection, in: backup.manifest)
                    }
                    .accessibilityIdentifier("backup.fit")
                }
            } else if !availability.eligible.isEmpty {
                Text(String(format: String(localized: "protection.selected"), selection.count))
                    .font(.subheadline).monospacedDigit().accessibilityIdentifier("backup.selected")
            }
            primaryButton(restoreTitle, icon: "arrow.down.doc", id: "backup.restore") {
                confirmRestore = true
            }
            .disabled(tooMany || (selection.isEmpty && !availability.eligible.isEmpty))
            .frame(maxWidth: 520)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    private func matchingEntries() -> [VaultEntry] {
        guard let preview, let availability, !availability.eligible.isEmpty else { return [] }
        return filter.matches(in: preview, eligible: availability.eligible)
    }

    // The restore action is not available while the list hides selected rows.
    // Narrowing a selection is always an explicit action.
    private func filterBar(_ results: [VaultEntry]) -> some View {
        VStack(spacing: 8) {
            Button(String(format: String(localized: "backup.onlyMatches"), results.count)) {
                selection = Set(results.map(\.id))
                clearFilter()
            }
            .buttonStyle(.borderedProminent)
            .disabled(results.isEmpty)
            .accessibilityIdentifier("backup.onlyMatches")
            Button(String(localized: "backup.clearFilter")) { clearFilter() }
                .accessibilityIdentifier("backup.clearFilter")
                .frame(minHeight: 34)
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    private func clearFilter() {
        field = nil
        filter = BackupFilter()
    }

    private var filterControls: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(String(localized: "backup.search"), text: $filter.text)
                .focused($field, equals: 3)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { field = nil }
                .accessibilityIdentifier("backup.search")
            if !filter.text.isEmpty {
                Button { filter.text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel(String(localized: "export.clear"))
                .buttonStyle(.plain)
            }
        }
    }

    private var browseOriginals: some View {
        Button {
            field = nil
            browsing = true
        } label: {
            Label(String(localized: "originals.browse"), systemImage: "folder.badge.magnifyingglass")
                .font(.body.weight(.medium))
        }
        .accessibilityIdentifier("originals.browse")
    }

    @ViewBuilder private func review(_ backup: VerifiedBackup, availability: BackupAvailability, results: [VaultEntry]) -> some View {
        let available = availability.eligible
        Section {
            if !backup.manifest.entries.isEmpty {
                browseOriginals
            }
            if availability.localDifferences > 0 {
                Label(String(format: String(localized: "backup.changes"), availability.localDifferences),
                      systemImage: "clock.badge.exclamationmark")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("backup.changes")
            }
            if !availability.existing.isEmpty {
                Text(String(format: String(localized: "backup.skipped"), availability.existing.count))
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("backup.skipped")
            }
            if !availability.hasChanges {
                Text(String(localized: "backup.upToDate")).accessibilityIdentifier("backup.upToDate")
            }
            Button(String(localized: "backup.choose")) { clear(); choosing = true }
        } footer: { Text(String(localized: "backup.mergeHint")) }

        if !available.isEmpty {
            let folders = Dictionary(backup.manifest.folders.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            Section {
                filterControls
                Picker(String(localized: "backup.type"), selection: $filter.module) {
                    Text(String(localized: "spaces.all")).tag(nil as FolderModule?)
                    ForEach(FolderModule.allCases, id: \.rawValue) { module in
                        Label(module.protectionName, systemImage: module.protectionIcon).tag(module as FolderModule?)
                    }
                }
                .accessibilityIdentifier("backup.filter")
                if !filter.active {
                    Button(selection == available ? String(localized: "export.deselectAll") : String(localized: "common.selectAll")) {
                        selection = selection == available ? [] : available
                    }
                    .accessibilityIdentifier("backup.selectAll")
                } else if results.isEmpty {
                    Text(String(localized: "library.noMatches")).foregroundStyle(.secondary)
                }
                ForEach(results) { item in
                    let selected = selection.contains(item.id)
                    Button {
                        if !selection.insert(item.id).inserted { selection.remove(item.id) }
                    } label: {
                        HStack(spacing: 12) {
                            ProtectionSelectionIcon(selected: selected)
                            VStack(alignment: .leading, spacing: 4) {
                                let name = backup.diaryTitles[item.id] ?? item.filename
                                Text(name.isEmpty ? String(localized: "secretNote.defaultTitle") : name).lineLimit(2)
                                let module = FolderModule(rawValue: item.kind) ?? .document
                                Label(module.protectionName + " · " + item.createdAt.formatted(date: .abbreviated, time: .omitted),
                                      systemImage: module.protectionIcon)
                                    .font(.caption).foregroundStyle(.secondary)
                                if let parent = item.folderID.flatMap({ folders[$0] }) {
                                    Label(parent, systemImage: "folder")
                                        .lineLimit(2).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("backup.row.\(item.id)")
                }
            }
        }
    }

    private func primaryButton(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.headline).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier(id)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    }

    private func create() {
        guard let login = auth.sessionLoginPassword, login != password else { return }
        let secret = password, items = sharedItems
        run { library, token, update in
            let (url, result) = try await library.makeBackup(password: secret, sharing: items, progress: update)
            guard request == token, !Task.isCancelled else { BackupStorage.discard(url); return }
            output = url
            preview = result
            password = ""
            confirmation = ""
        }
    }

    private func verify() {
        guard let input else { return }
        let secret = password
        run { library, token, update in
            let result = try await library.verifyBackup(input, password: secret, progress: update)
            guard request == token, !Task.isCancelled else { return }
            let available = try library.restoreOptions(for: result)
            availability = available
            selection = available?.eligible ?? []
            preview = result
        }
    }

    private func restore() {
        guard let input, let preview else { return }
        let secret = password, chosen = selection
        run { library, token, update in
            let count = try await library.restoreBackup(input, password: secret, preview: preview,
                                                        selected: chosen, progress: update)
            guard request == token else { return }
            clear()
            restored = chosen.isEmpty ? String(localized: "backup.restoredFolders") :
                String(format: String(localized: "backup.restored"), count)
        }
    }

    private func run(_ action: @escaping @MainActor (OwnerLibrary, UUID, OwnerLibrary.Progress) async throws -> Void) {
        guard work == nil else { return }
        field = nil
        let token = UUID()
        request = token
        let generation = auth.presentationGeneration
        progress = nil
        work = Task { @MainActor in
            defer { if token == request { work = nil } }
            do {
                guard auth.canPresentSensitiveResult(generation) else { return }
                let update = BackupProgress.forDisplay { state in
                    if request == token { progress = state }
                }
                try await action(OwnerLibrary(context: context, auth: auth), token, update)
            } catch {
                guard !Task.isCancelled, request == token, auth.canPresentSensitiveResult(generation) else { return }
                if let issue = error as? BackupProblem { self.error = issue.localizedDescription }
                else if let quota = error as? ImportQuota.LimitReached { self.error = quota.localizedDescription }
                else { self.error = String(localized: "backup.saveFailed") }
                if mode == .restore {
                    preview = nil
                    password = ""
                    availability = nil
                    selection.removeAll()
                }
            }
        }
    }

    private func clear() {
        clearFilter()
        request = UUID()
        work?.cancel()
        work = nil
        password = ""
        confirmation = ""
        progress = nil
        selection.removeAll()
        preview = nil
        availability = nil
        BackupStorage.discard(output)
        output = nil
        input = nil
    }
}

/// Use the export delegate's success callback. Dismissing the picker or
/// generating a temporary archive alone never counts as saving a backup.
struct FilesExportPicker: UIViewControllerRepresentable {
    let urls: [URL]
    let completion: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let completion: (Bool) -> Void
        init(completion: @escaping (Bool) -> Void) { self.completion = completion }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completion(false) }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            completion(!urls.isEmpty)
        }
    }
}
