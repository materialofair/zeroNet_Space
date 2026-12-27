import AVFoundation
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ImportButtonsView: View {
    @StateObject private var model = ImportViewModel()
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var auth: AuthenticationViewModel
    @EnvironmentObject private var guest: GuestModeManager
    @Query private var folders: [VaultFolder]

    enum Source { case photos, files, camera, scan }
    @Environment(\.importedLocation) private var destination
    @State private var started = false
    var folderID: UUID? = nil
    var folderModule: FolderModule? = nil
    var initialSource: Source? = nil
    let onImportComplete: ([MediaItem]) -> Void

    @State private var photos = false
    @State private var files = false
    @State private var liveFiles = false
    @State private var invalidPair = false
    @State private var audio = false
    @State private var showVIP = false
    @State private var resume = false
    @State private var choosingCamera = false
    @State private var camera: VaultCameraMode?
    @State private var scanning = false
    @State private var scanRequest = false
    @State private var capture: CameraDraft?
    @State private var cameraError: String?
    @State private var access: Task<Void, Never>?
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                if model.isImporting {
                    progress
                } else {
                    if !model.saved.isEmpty { receipt }
                    if !settings.isVIP { inventory }
                    if let folderModule, settings.isVIP, guest.canImport,
                       model.saved.isEmpty || model.batch != nil {
                        Section {
                            ImportFolderButton(module: folderModule,
                                               selection: Binding(get: { model.folderID }, set: model.chooseFolder))
                        } footer: {
                            if model.folderID != nil {
                                Text(String(localized: "folders.mixedTypes"))
                            }
                        }
                    }
                    if let batch = model.batch {
                        review(batch)
                    } else if model.saved.isEmpty {
                        sources
                    }
                    if model.batch == nil {
                        Section {
                            Label(String(localized: "import.sourceNotice"), systemImage: "info.circle")
                            if model.saved.isEmpty {
                                DisclosureGroup(String(localized: "import.formats.title")) {
                                    Text(String(localized: "import.formats.photos"))
                                    Text(String(localized: "import.formats.videos"))
                                    Text(String(localized: "import.formats.audio"))
                                    Text(String(localized: "import.formats.documents"))
                                }
                                Text(String(localized: "network.import.cloud.notice"))
                            }
                        }
                        .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(String(localized: "import.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !model.isImporting {
                    if model.saved.isEmpty {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "common.cancel")) { dismiss() }
                        }
                    } else {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "common.done")) { dismiss() }
                                .accessibilityIdentifier("import.done")
                        }
                    }
                }
            }
        }
        .tint(.vaultAccent)
        .interactiveDismissDisabled(model.isImporting)
        .onAppear {
            guard guest.canImport, auth.isAuthenticated else { close(); return }
            guard !started else { return }
            started = true
            model.configure(context: context, auth: auth, folderID: folderID, onComplete: onImportComplete)
            photos = initialSource == .photos
            files = initialSource == .files
            if initialSource == .camera { chooseCamera() }
            if initialSource == .scan { scanDocument() }
        }
        .confirmationDialog(String(localized: "camera.title"), isPresented: $choosingCamera, titleVisibility: .visible) {
            Button(String(localized: "camera.photo")) { startCamera(.photo) }
            Button(String(localized: "camera.video")) { startCamera(.video) }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        }
        .alert(scanRequest ? String(localized: "scan.title") : String(localized: "camera.title"), isPresented: Binding(
            get: { cameraError != nil }, set: { if !$0 { cameraError = nil } }
        )) {
            if cameraError == String(localized: "camera.denied") || cameraError == String(localized: "scan.denied") {
                Button(String(localized: "privacy.system")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            Button(String(localized: "common.ok"), role: .cancel) {}
        } message: { Text(cameraError ?? "") }
        .fullScreenCover(isPresented: $scanning) {
            if guest.canImport, auth.isAuthenticated {
                DocumentScanner { result in
                    guard scanning else { return }
                    scanning = false
                    receiveDraft(result)
                }
                .ignoresSafeArea()
            }
        }
        .fullScreenCover(item: $camera) { mode in
            if guest.canImport, auth.isAuthenticated {
                VaultCamera(mode: mode) { result in
                    guard camera == mode, auth.isAuthenticated, guest.canImport else { return }
                    camera = nil
                    receiveDraft(result)
                }
                .ignoresSafeArea()
            }
        }
        .onChange(of: model.batch?.count) { _, count in if count == nil { capture = nil } }
        .sheet(isPresented: $photos) {
            if guest.canImport { PhotoPickerRepresentable(isPresented: $photos) { model.receive(.photos($0)) } }
        }
        .sheet(isPresented: $files) {
            if guest.canImport { DocumentPickerRepresentable(isPresented: $files) { model.receive(.files($0)) } }
        }
        .sheet(isPresented: $liveFiles) {
            if guest.canImport {
                DocumentPickerRepresentable(isPresented: $liveFiles, contentTypes: [.jpeg, .heic, .heif, .quickTimeMovie]) { urls in
                    guard guest.canImport, auth.isAuthenticated else { return }
                    guard let pair = try? LivePhotoSelection(urls) else { invalidPair = true; return }
                    model.receive(.livePair(pair))
                }
            }
        }
        .alert(String(localized: "pair.title"), isPresented: $invalidPair) {
            Button(String(localized: "common.ok")) {}
        } message: {
            Text(String(localized: "pair.prompt"))
        }
        .sheet(isPresented: $audio) {
            if guest.canImport { DocumentPickerRepresentable(isPresented: $audio, contentTypes: [.audio]) { model.receive(.files($0)) } }
        }
        .sheet(isPresented: $model.showPassword) {
            if let url = model.selected?.encryptedFile {
                EncryptedFilePasswordInputView(fileName: url.lastPathComponent,
                    onConfirm: { model.submit(originalPassword: $0) }, onCancel: {})
            }
        }
        .sheet(isPresented: $showVIP, onDismiss: {
            guard resume else { return }
            resume = false
            if settings.isVIP { model.submit() }
        }) {
            if guest.isOwnerMode { VIPPurchaseView(reason: .imports) { resume = true } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in close() }
        .onChange(of: guest.canImport) { _, allowed in if !allowed { close() } }
        .onDisappear { access?.cancel() }
    }

    private func receiveDraft(_ result: Result<CameraDraft?, Error>) {
        guard auth.isAuthenticated, guest.canImport, !model.isImporting else { return }
        switch result {
        case .success(let draft?):
            capture = draft
            model.receive(.files([draft.file]))
        case .success(nil): break
        case .failure(CameraDraft.ScanFailure.tooManyPages):
            cameraError = String(format: String(localized: "scan.limit"), CameraDraft.pageLimit)
        case .failure: cameraError = String(localized: "importError.originalUnavailable")
        }
    }

    private func close() {
        resume = false
        access?.cancel()
        choosingCamera = false
        camera = nil
        scanning = false
        liveFiles = false
        invalidPair = false
        capture = nil
        model.invalidate()
        dismiss()
    }

    private func canCapture() -> Bool {
        guard auth.isAuthenticated, guest.canImport, !model.isImporting, model.batch == nil else { return false }
        model.refresh()
        guard settings.isVIP || (model.quota?.remaining ?? 0) > 0 else {
            cameraError = String(format: String(localized: "import.slotsLeft"), 0)
            return false
        }
        return true
    }

    private func scanDocument() {
        scanRequest = true
        guard canCapture() else { return }
        guard DocumentScanner.available else { cameraError = String(localized: "scan.unavailable"); return }
        let generation = auth.presentationGeneration
        access?.cancel()
        access = Task { @MainActor in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled, auth.canPresentSensitiveResult(generation), canCapture() else { return }
            if allowed { scanning = true } else { cameraError = String(localized: "scan.denied") }
        }
    }

    private func chooseCamera() {
        scanRequest = false
        guard canCapture() else { return }
        guard VaultCameraMode.photo.available || VaultCameraMode.video.available else {
            cameraError = String(localized: "camera.unavailable")
            return
        }
        choosingCamera = true
    }

    private func startCamera(_ mode: VaultCameraMode) {
        guard mode.available else { cameraError = String(localized: "camera.unavailable"); return }
        let generation = auth.presentationGeneration
        access?.cancel()
        access = Task { @MainActor in
            let allowed = await mode.authorize()
            guard !Task.isCancelled, auth.canPresentSensitiveResult(generation), canCapture() else { return }
            if allowed { camera = mode } else { cameraError = String(localized: "camera.denied") }
        }
    }

    private var inventory: some View {
        Section {
            if !started {
                ProgressView(String(localized: "common.loading"))
            } else if let quota = model.quota {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(String(localized: "import.stored")).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(quota.used) / \(AppConstants.freeImportLimit)")
                            .font(.headline.monospacedDigit()).accessibilityIdentifier("import.inventory")
                    }
                    ProgressView(value: Double(min(quota.used, AppConstants.freeImportLimit)),
                                 total: Double(AppConstants.freeImportLimit))
                    Text(String(format: String(localized: "import.slotsLeft"), quota.remaining))
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    if quota.inTrash > 0 {
                        Text(String(format: String(localized: "trash.quota"), quota.inTrash))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            } else {
                Button(String(localized: "import.countRetry")) { model.refresh() }
            }
        }
    }

    private var sources: some View {
        Section {
            source("photo.on.rectangle.angled", String(localized: "import.fromPhotos.title"),
                   String(localized: "import.fromPhotos.subtitle")) { photos = true }
                .accessibilityIdentifier("import.photos")
            source("camera", String(localized: "camera.title"),
                   String(localized: "camera.hint"), action: chooseCamera)
                .accessibilityIdentifier("camera.open")
            source("folder", String(localized: "import.fromFiles.title"),
                   String(localized: "import.fromFiles.subtitle")) { files = true }
            source("doc.viewfinder", String(localized: "scan.title"),
                   String(format: String(localized: "scan.hint"), CameraDraft.pageLimit), action: scanDocument)
                .accessibilityIdentifier("scan.open")
            source("waveform", String(localized: "import.fromAudio.title"),
                   String(localized: "import.fromAudio.subtitle")) { audio = true }
            source("livephoto", String(localized: "pair.title"),
                   String(localized: "pair.prompt")) { liveFiles = true }
                .accessibilityIdentifier("import.liveFiles")
        } footer: {
            Text(String(localized: "import.selectMethod.subtitle"))
        }
    }

    private func source(_ icon: String, _ title: String, _ subtitle: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2).frame(width: 38, height: 38)
                    .background(Color.vaultAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).foregroundStyle(Color.primary)
                    Text(subtitle).font(.subheadline).foregroundStyle(Color.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 5)
        }
    }

    @ViewBuilder private func review(_ batch: ImportBatch) -> some View {
        let tooMany = !settings.isVIP && model.selection.count > (model.quota?.remaining ?? 0)
        let separate = model.selected?.needsSeparation == true
        Section {
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            if !model.failures.isEmpty {
                Button(String(localized: "import.reselect")) {
                    switch batch {
                    case .photos: photos = true
                    case .files: files = true
                    case .livePair: liveFiles = true
                    }
                }
                Label(String(format: String(localized: "import.retryCount"), model.failures.count),
                      systemImage: "exclamationmark.triangle").accessibilityIdentifier("import.failures")
            }
            if separate { Text(String(localized: "import.separate")) }
            if tooMany, let remaining = model.quota?.remaining {
                Text(String(format: String(localized: "import.over"), model.selection.count - remaining))
                    .foregroundStyle(.secondary)
                if remaining > 0 {
                    Button(String(format: String(localized: "import.first"), remaining)) {
                        model.selection = Set(model.selection.sorted().prefix(remaining))
                    }
                    .accessibilityIdentifier("import.first")
                }
                if !separate && guest.isOwnerMode {
                    Button(String(localized: "vip.imports")) { showVIP = true }
                        .accessibilityIdentifier("import.vip")
                }
            } else if !tooMany {
                Button(model.failures.isEmpty ? String(localized: "import.title") : String(localized: "common.retry")) {
                    model.submit()
                }
                .disabled(model.selection.isEmpty || separate)
                .accessibilityIdentifier("import.confirm")
            }
        } header: {
            Text(String(format: String(localized: "import.chosen"), model.selection.count))
                .accessibilityIdentifier("import.chosen")
        }
        Section {
            if model.selection.count < batch.count {
                Button(String(localized: "common.selectAll")) { model.selection = Set(0..<batch.count) }
            }
            ForEach(0..<batch.count, id: \.self) { index in
                Button {
                    if !model.selection.insert(index).inserted { model.selection.remove(index) }
                } label: {
                    HStack {
                        Image(systemName: model.selection.contains(index) ? "checkmark.circle.fill" : "circle")
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(index + 1) · \(batch.name(at: index))").foregroundStyle(.primary)
                            if let reason = model.failures[index] {
                                Text(reason).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(minHeight: 36)
                }
                .accessibilityAddTraits(model.selection.contains(index) ? .isSelected : [])
                .accessibilityIdentifier("import.pick.\(index)")
            }
        }
    }

    private var receipt: some View {
        Section {
            Label(String(format: String(localized: "import.savedCount"), model.saved.count),
                  systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(.tint).accessibilityIdentifier("import.result")
            ForEach(MediaType.allCases, id: \.rawValue) { type in
                let items = model.saved.filter { $0.type == type }
                if let first = items.first {
                    if type == .photo {
                        let live = items.filter(\.isLivePhoto).count
                        Label(String(format: String(localized: "pair.receipt"), live, items.count - live),
                              systemImage: live > 0 ? "livephoto" : "photo")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("import.motion")
                            .accessibilityValue(String(live))
                    }
                    let module = FolderModule(rawValue: type.rawValue)
                    let path = module.flatMap { module in
                        folderLocations(in: folders, module: module).first { $0.id == first.folderID }?.path
                    }
                    Button {
                        guard auth.isAuthenticated && guest.canImport else { return }
                        dismiss()
                        destination.wrappedValue = ImportedLocation(type: type, folderID: first.folderID)
                    } label: {
                        HStack {
                            Label(type.displayName + " / " + (path ?? String(localized: "folders.root")),
                                  systemImage: type.iconName)
                            Spacer()
                            Text("\(items.count)").monospacedDigit()
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }
                        .frame(minHeight: 38)
                    }
                    .accessibilityIdentifier("import.destination.\(type.rawValue)")
                }
            }
        }
    }

    private var progress: some View {
        Section {
            if let step = model.progress {
                ProgressView(value: step.percentage)
                Text(String(format: String(localized: "import.status.progress"),
                            step.current, step.total, step.currentFileName))
            } else {
                ProgressView(String(localized: "import.status.preparing"))
            }
            Button(String(localized: "import.stop"), role: .destructive) { model.stop() }
        }
    }
}
