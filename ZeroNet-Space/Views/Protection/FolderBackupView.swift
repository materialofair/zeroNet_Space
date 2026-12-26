
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct FolderBackupView: View {
    @EnvironmentObject private var auth: AuthenticationViewModel
    @Environment(\.modelContext) private var context
    @ObservedObject private var jobs = FolderBackupCoordinator.shared
    @State private var choosing = false
    @State private var folder: URL?
    @State private var password = ""
    @State private var confirmation = ""
    @State private var sync = false
    @State private var disabling = false
    @State private var error = false
    @State private var opening: Task<Void, Never>?
    @State private var archive: Archive?
    @FocusState private var field: Int?

    private struct Archive: Identifiable {
        let id = UUID()
        let local: URL
        let preview: VerifiedBackup
        let password: String
    }

    private var library: OwnerLibrary? { try? OwnerLibrary(context: context, auth: auth) }

    var body: some View {
        Form {
            if let message = jobs.failure {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).accessibilityIdentifier("auto.failed")
                }
            }
            if jobs.running || opening != nil {
                Section {
                    if let progress = jobs.progress {
                        ProgressView(value: progress.fraction) {
                            Text(progress.phase == .writing ? String(localized: "backup.writing")
                                                            : String(localized: "backup.checking"))
                        }
                    } else { ProgressView(String(localized: "common.loading")) }
                }
            }
            if let report = jobs.report {
                status(report)
            } else if !jobs.configured && !jobs.running {
                setup
            }
            if jobs.configured {
                Section {
                    Button { if let library { jobs.run(library) } } label: {
                        Label(String(localized: "auto.now"), systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(jobs.running || opening != nil)
                    .accessibilityIdentifier("auto.now")
                    Button(String(localized: "auto.stop"), role: .destructive) { disabling = true }
                        .accessibilityIdentifier("auto.stop")
                } footer: { Text(String(localized: "auto.keep")) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(String(localized: "auto.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            if jobs.configured, jobs.report == nil, let library { jobs.run(library, manual: false) }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard library != nil else { return }
            switch result {
            case .success(let url): folder = url
            case .failure: error = true
            }
        }
        .alert(String(localized: "auto.stop"), isPresented: $disabling) {
            Button(String(localized: "auto.stop"), role: .destructive) {
                if let library { jobs.disable(library) }
            }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: { Text(String(localized: "auto.keep")) }
        .alert(String(localized: "auto.failed"), isPresented: $error) {
            Button(String(localized: "common.ok")) {}
        }
        .sheet(item: $archive) { copy in
            BackupBrowser(backup: copy.preview, input: copy.local, password: copy.password)
                .onDisappear { BackupStorage.discard(copy.local) }
        }
        .onDisappear(perform: clear)
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            clear()
            BackupStorage.discard(archive?.local)
            archive = nil
        }
    }

    @ViewBuilder private var setup: some View {
        Section {
            Label(String(localized: "auto.hint"), systemImage: "lock.icloud")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Button { field = nil; choosing = true } label: {
                Label(folder?.lastPathComponent ?? String(localized: "auto.choose"), systemImage: "folder")
                    .lineLimit(2)
            }
            .accessibilityIdentifier("auto.choose")
        } footer: { Text(String(localized: "auto.provider")) }
        Section {
            Toggle(String(localized: "auto.sync"), isOn: $sync).accessibilityIdentifier("auto.sync")
        } footer: { Text(String(localized: "auto.syncHint")) }

        Section {
            SecureField(String(localized: "backup.password"), text: $password)
                .accessibilityIdentifier("auto.password")
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($field, equals: 1).submitLabel(.next).onSubmit { field = 2 }
            SecureField(String(localized: "backup.repeat"), text: $confirmation)
                .accessibilityIdentifier("auto.confirm")
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($field, equals: 2).submitLabel(.done).onSubmit { field = nil }
            if !confirmation.isEmpty && !password.utf8.elementsEqual(confirmation.utf8) {
                Text(AppConstants.ErrorMessages.passwordMismatch).font(.caption).foregroundStyle(.red)
            }
            if !password.isEmpty && password == auth.sessionLoginPassword {
                Text(String(localized: "backup.separate")).font(.caption).foregroundStyle(.red)
            }
            BackupCodeButton(generating: true) { digits in
                field = nil
                password = digits
                confirmation = digits
            }
        } footer: {
            Text(String(localized: "backup.passwordHelp") + " " + String(localized: "auto.credential"))
        }
        Section {
            Button(action: configure) {
                Label(sync ? String(localized: "auto.syncStart") : String(localized: "auto.start"),
                      systemImage: "lock.shield")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
            }
            .accessibilityIdentifier("auto.start")
            .disabled(folder == nil || !OwnerLibrary.validBackupPassword(password) ||
                      !password.utf8.elementsEqual(confirmation.utf8) || password == auth.sessionLoginPassword)
        } footer: { Text(String(localized: "backup.excludes")) }
    }

    @ViewBuilder private func status(_ report: FolderBackupReport) -> some View {
        Section {
            Label(report.label, systemImage: "folder.badge.gearshape")
                .font(.headline).accessibilityIdentifier("auto.configured")
            if let date = report.lastCheck {
                LabeledContent(String(localized: "auto.checked")) {
                    Text(date, format: .dateTime.month().day().hour().minute())
                }
            }
            if report.sync {
                Label(String(format: String(localized: "auto.received"), report.imported),
                      systemImage: "arrow.down.circle")
                if report.deferred > 0 {
                    Text(String(format: String(localized: "auto.deferred"), report.deferred))
                        .foregroundStyle(.orange).accessibilityIdentifier("auto.deferred")
                }
            }
            if report.warning {
                Label(String(localized: "auto.warning"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        } footer: { Text(String(localized: "auto.provider")) }

        Section {
            if report.history.isEmpty {
                Text(String(localized: "auto.none")).foregroundStyle(.secondary)
            }
            ForEach(report.history, id: \.edition.nonce) { copy in
                Button { open(copy.edition) } label: {
                    HStack {
                        Label(copy.created.formatted(date: .abbreviated, time: .shortened),
                              systemImage: "checkmark.shield")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: copy.size, countStyle: .file))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("auto.snapshot")
            }
        } header: { Text(String(localized: "auto.history")) }
        footer: { Text(String(localized: "auto.hint")) }
        .disabled(opening != nil || jobs.running)

        if report.sync {
            Section {
                ForEach(report.peers, id: \.device) { edition in
                    Button { open(edition) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(String(edition.device.uuidString.prefix(6)) + " · " + String(localized: "originals.browse"),
                                  systemImage: "ipad.and.iphone")
                            if let count = report.differencesAtReceipt[edition.nonce], count > 0 {
                                Text(String(format: String(localized: "versions.received"), count))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .accessibilityIdentifier("auto.peer")
                }
            } header: { Text(String(localized: "auto.sync")) }
            footer: { Text(String(localized: "auto.syncHint")) }
            .disabled(opening != nil || jobs.running)
        }
    }

    private func configure() {
        guard let library, let folder, let login = auth.sessionLoginPassword else { error = true; return }
        let passphrase = password
        let sync = self.sync
        clear()
        jobs.run(library) { service in
            try await service.configure(folder: folder, password: passphrase, login: login, sharesAdditions: sync)
        }
    }

    private func open(_ edition: FolderEdition) {
        guard let library, opening == nil else { return }
        opening = Task { @MainActor in
            defer { opening = nil }
            do {
                let (url, preview, password) = try await FolderBackup(library: library).open(edition)
                guard (try? library.key()) != nil else { BackupStorage.discard(url); return }
                archive = Archive(local: url, preview: preview, password: password)
            } catch {
                if !Task.isCancelled { self.error = true }
            }
        }
    }

    private func clear() {
        field = nil
        password = ""
        confirmation = ""
        folder = nil
        choosing = false
        opening?.cancel()
        opening = nil
    }
}
