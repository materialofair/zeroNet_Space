import AVFoundation
internal import Combine
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct AudioView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var auth: AuthenticationViewModel
    @EnvironmentObject private var guest: GuestModeManager
    @Query(filter: #Predicate<MediaItem> {
        $0.typeRawValue == "audio" || $0.typeRawValue == "document"
    }, sort: \MediaItem.createdAt, order: .reverse)
    private var candidates: [MediaItem]

    struct ShareAudioItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    @ObservedObject private var audio = AudioSessionController.shared
    @State private var pendingOperation: GuestDeletion?
    @State private var showImportView = false
    @State private var exportScope: MediaExportScope?
    @State private var isSaving = false
    @State private var isSharing = false
    @State private var saveFailed = false
    @State private var shareRequestID: UUID?
    @State private var saveTask: Task<Void, Never>?
    @State private var shareAudioItem: ShareAudioItem?
    @State private var showQuota = false
    @State private var renameItem: MediaItem?
    @State private var newName = ""
    @State private var deleteItem: MediaItem?
    @State private var confirmDiscard = false
    @State private var errorMessage: String?
    private let timer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    private var folders = MediaFolderScope()

    private var items: [MediaItem] {
        candidates.filter { $0.type == .audio && folders.includes($0) }
    }

    private var canAccess: Bool { auth.isAuthenticated && guest.hasLibraryAccess && GuestWorkspace.permits(modelContext.container) }
    private var busy: Bool { isSaving || isSharing || audio.isPreparingRecording }

    var body: some View {
        let visibleItems = canAccess ? items : []
        ZStack {
            if visibleItems.isEmpty && canAccess,
               let action = folders.emptyAction(hasOtherItems: candidates.contains { $0.type == .audio }) {
                VaultEmptyState(icon: "folder", title: action.title, hint: String(localized: "audio.empty.message")) {
                    action.disabled(busy || audio.hasRecording)
                }
            } else if visibleItems.isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "audio.empty.title"), systemImage: "waveform")
                } description: {
                    if guest.canImport {
                        Text(String(localized: "audio.empty.message"))
                    }
                }
            } else {
                List(visibleItems) { item in
                    if folders.selecting {
                        folders.selectable(item.id) {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.fullFileName).font(.headline).lineLimit(2).truncationMode(.middle)
                                    let details = [item.formattedDuration, item.formattedFileSize, item.formattedCreatedDate]
                                    Text(details.compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "waveform").foregroundStyle(Color.vaultAccent)
                            }
                        }
                    } else {
                        audioRow(item)
                    }
                }
                .listStyle(.plain)
            }
        }
        .mediaFolderNavigation(.audio, scope: folders, media: candidates, visibleMedia: visibleItems,
                               disabled: busy || audio.hasRecording, onScopeChange: {
            exportScope = nil
            audio.stopPlayback()
            renameItem = nil
            deleteItem = nil
        })
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if guest.canShare && !visibleItems.isEmpty && !folders.selecting {
                    Button {
                        audio.stopPlayback()
                        exportScope = MediaExportScope(visibleItems, type: .audio)
                    } label: {
                        Label(String(localized: "export.title"), systemImage: "square.and.arrow.up")
                    }
                    .disabled(busy || audio.hasRecording || shareAudioItem != nil)
                    .accessibilityIdentifier("audio.batchExport")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                if guest.canImport && !folders.selecting {
                    Button {
                        audio.stopPlayback()
                        showImportView = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.hierarchical)
                    }
                    .disabled(busy || audio.hasRecording)
                    .accessibilityIdentifier("audio.import")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if guest.hasLibraryAccess && !folders.selecting {
                recordingPanel.frame(maxWidth: 760).frame(maxWidth: .infinity)
            }
        }
        .overlay {
            if isSaving || isSharing {
                VStack(spacing: 16) {
                    ProgressView(String(localized: isSharing ? "export.preparingShare" : "audio.saving"))
                    if isSharing {
                        Button(String(localized: "common.cancel")) { cancelSharing() }
                    }
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .sheet(item: $exportScope) { scope in
            BatchExportView(visibleItemIDs: scope.ids)
        }
        .sheet(isPresented: $showImportView) {
            ImportButtonsView(folderID: folders.importFolderID, folderModule: .audio,
                              onImportComplete: { _ in })
            .environment(\.modelContext, modelContext)
            .environmentObject(auth)
        }
        .guestDeletionConfirmation($pendingOperation)
        .alert(String(localized: "audio.rename"), isPresented: Binding(
            get: { renameItem != nil }, set: { if !$0 { renameItem = nil } })
        ) {
            TextField(String(localized: "audio.name"), text: $newName)
            Button(String(localized: "common.save")) { rename() }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(String(localized: "common.cancel"), role: .cancel) {}
        }
        .alert(String(localized: "audio.delete.title"), isPresented: Binding(
            get: { deleteItem != nil }, set: { if !$0 { deleteItem = nil } }), presenting: deleteItem
        ) { item in
            Button(String(localized: "common.delete"), role: .destructive) {
                let id = item.id
                pendingOperation = GuestDeletion(ids: [id]) {
                    if audio.playingID == id { audio.stopPlayback() }
                }
            }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: { _ in Text(GuestDeletion.message(String(localized: "audio.delete.message"))) }
        .confirmationDialog(String(localized: "audio.discard.title"), isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button(String(localized: "audio.discard"), role: .destructive) { audio.discardRecording() }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        }
        .alert(String(localized: "common.error"), isPresented: Binding(
            get: { errorMessage != nil || audio.errorMessage != nil },
            set: { if !$0 { errorMessage = nil; audio.errorMessage = nil } })
        ) {
            Button(String(localized: "common.ok"), role: .cancel) {
                errorMessage = nil
                audio.errorMessage = nil
            }
        } message: { Text(errorMessage ?? audio.errorMessage ?? "") }
        .sheet(isPresented: $showQuota) {
            // Purchasing never starts the microphone. Recording requires another explicit tap.
            if guest.isOwnerMode { VIPPurchaseView(reason: .recording) {} }
        }
        .sheet(item: $shareAudioItem) { item in
            if guest.canShare { ShareSheet(items: [item.url]) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            revokeAccess()
        }
        .onChange(of: audio.playingID.map { id in visibleItems.contains { $0.id == id } }) { _, visible in
            if visible == false { audio.stopPlayback() }
        }
        .onReceive(timer) { _ in audio.tick() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                audio.pauseForInterruption()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { notification in
            if notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                audio.pauseForInterruption()
            }
        }
        .onChange(of: folders.selecting) { _, selecting in if selecting { audio.stopPlayback() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .inactive {
                if !audio.isRecording { audio.pauseForInterruption() }
            }
            if phase == .background {
                if !audio.isRecording {
                    audio.stopPlayback()
                }
            }
            if phase == .active {
                audio.tick()
            }
        }
        .onChange(of: auth.isAuthenticated) { _, authenticated in
            if !authenticated { revokeAccess() }
        }
        .onChange(of: guest.hasLibraryAccess) { _, active in
            if !active { revokeAccess() }
        }
        .onDisappear {
            cancelSharing()
            if !audio.hasRecording {
                leaveAudio()
            } else {
                audio.stopPlayback()
            }
        }
    }

    private func audioRow(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button {
                    guard canAccess, let password = auth.sessionPassword else { return }
                    audio.togglePlayback(item: item, password: password)
                } label: {
                    Group {
                        if audio.playingID == item.id && audio.isLoading {
                            ProgressView()
                        } else {
                            Image(systemName: audio.playingID == item.id && audio.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(.red)
                        }
                    }
                    .frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .disabled(busy || audio.hasRecording || (audio.playingID == item.id && audio.isLoading))
                .accessibilityLabel(String(localized: audio.playingID == item.id && audio.isPlaying ? "audio.pause" : "audio.play"))
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.fileName).font(.headline).lineLimit(2)
                    Text(item.createdAt, format: .dateTime.year().month().day().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(item.formattedDuration ?? item.formattedFileSize)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if guest.canShare {
                    Button {
                        shareAudio(item)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color.vaultAccent)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(busy || audio.hasRecording)
                    .accessibilityLabel(String(localized: "common.share"))
                    .accessibilityIdentifier("audio.share")
                }
            }
            if audio.playingID == item.id {
                if audio.isLoading {
                    ProgressView()
                } else {
                    Slider(value: Binding(get: { audio.playbackTime }, set: { audio.seek(to: $0) }),
                           in: 0...max(audio.playbackDuration, 0.1))
                        .tint(.red)
                        .accessibilityLabel(String(localized: "audio.progress"))
                    HStack {
                        Text(formatTime(audio.playbackTime))
                        Spacer()
                        Text(formatTime(audio.playbackDuration))
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 8)
        .contextMenu {
            folders.moveAction(for: item)
            folders.assignAction(for: [item.id])
            if guest.canShare {
                Button {
                    shareAudio(item)
                } label: {
                    Label(String(localized: "common.share"), systemImage: "square.and.arrow.up")
                }
            }
            Button(String(localized: "audio.rename"), systemImage: "pencil") {
                newName = item.fileName
                renameItem = item
            }
            Button(String(localized: "common.delete"), systemImage: "trash", role: .destructive) { deleteItem = item }
        }
        .swipeActions(edge: .trailing) {
            if !audio.isPlaying && audio.playingID != item.id {
                Button(String(localized: "common.delete"), role: .destructive) { deleteItem = item }
                Button(String(localized: "audio.rename")) { newName = item.fileName; renameItem = item }
                    .tint(.blue)
            }
        }
        .disabled(busy)
    }

    private var recordingPanel: some View {
        VStack(spacing: 14) {
            if audio.hasRecording {
                HStack(spacing: 3) {
                    ForEach(audio.levels.indices, id: \.self) { index in
                        Capsule().fill(.red.opacity(audio.isRecording ? 1 : 0.4))
                            .frame(height: max(3, CGFloat(audio.levels[index]) * 48))
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 48)
                .accessibilityHidden(true)
                Text(formatTime(audio.elapsed)).font(.largeTitle.monospacedDigit())
                Text(String(localized: saveFailed ? "audio.error.save" : (audio.isRecording ? "audio.recording" : "audio.paused")))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(String(localized: saveFailed ? "audio.discard" : "common.cancel")) { confirmDiscard = true }
                    Spacer()
                    if !saveFailed {
                        Button { audio.toggleRecording() } label: {
                            Label(String(localized: audio.isRecording ? "audio.pause" : "audio.resume"),
                                  systemImage: audio.isRecording ? "pause.fill" : "mic.fill")
                        }
                        .disabled(!audio.canResume)
                        Spacer()
                    }
                    Button(String(localized: saveFailed ? "common.retry" : "common.save")) { saveRecording() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("audio.save")
                }
            } else {
                Button {
                    guard canAccess, hasCapacity(for: 1) else { return }
                    saveFailed = false
                    audio.startRecording()
                } label: {
                    VStack(spacing: 8) {
                        ZStack {
                            Circle().stroke(.red.opacity(0.3), lineWidth: 3).frame(width: 68, height: 68)
                            Circle().fill(.red).frame(width: 56, height: 56)
                            Image(systemName: "mic.fill").foregroundStyle(.white).font(.title2)
                        }
                        Text(String(localized: "audio.record")).font(.subheadline.weight(.medium))
                    }
                    .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("audio.record")
            }
            Text(String(localized: "audio.localOnly"))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding()
        .background(.bar)
        .disabled(busy)
    }

    private func hasCapacity(for count: Int) -> Bool {
        do {
            try ImportQuota.check(additional: count, in: modelContext)
            return true
        } catch is ImportQuota.LimitReached {
            if audio.isRecording { audio.pauseForInterruption() }
            if guest.isOwnerMode { showQuota = true }
            else { errorMessage = String(localized: "iap.limitReached.title") }
        } catch {
            if audio.isRecording { audio.pauseForInterruption() }
            errorMessage = String(localized: "audio.quotaReadFailed")
        }
        return false
    }

    private func saveRecording() {
        guard !isSaving, canAccess, let password = auth.sessionPassword, hasCapacity(for: 1),
            let url = audio.finishRecording()
        else { return }
        let destination = folders.importFolderID
        let generation = auth.presentationGeneration
        let files = FileStorageService.shared
        saveFailed = false
        isSaving = true
        // Allow a recording already in progress to finish encrypting when entering the background.
        let backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Save audio memo") {
            saveTask?.cancel()
        }
        saveTask = Task {
            defer {
                isSaving = false
                if backgroundID != .invalid { UIApplication.shared.endBackgroundTask(backgroundID) }
            }
            do {
                guard auth.canPresentSensitiveResult(generation), !Task.isCancelled else { return }
                let item = try await AudioImportService.importFile(url: url, password: password, files: files)
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
                item.fileName = String(localized: "audio.newRecording") + " " + formatter.string(from: Date())
                try MediaImportService.persist([item], in: modelContext, folderID: destination,
                                               authentication: auth, generation: generation, files: files)
                audio.discardRecording()
            } catch is CancellationError {
                if auth.canPresentSensitiveResult(generation) { audio.discardRecording() }
            } catch {
                guard auth.canPresentSensitiveResult(generation) else { return }
                saveFailed = true
                errorMessage = String(localized: "audio.error.save")
                if !canAccess { audio.discardRecording() }
            }
        }
    }

    private func shareAudio(_ item: MediaItem) {
        let generation = auth.presentationGeneration
        guard guest.canShare, auth.canPresentSensitiveResult(generation), !busy, !audio.hasRecording, exportScope == nil,
              let password = auth.sessionPassword else { return }

        audio.stopPlayback()
        isSharing = true
        let requestID = UUID()
        shareRequestID = requestID
        ExportService.shared.exportItems([item], password: password) { result in
            guard guest.canShare, shareRequestID == requestID, auth.canPresentSensitiveResult(generation) else {
                if case .success(let urls) = result { ExportService.shared.cleanupExportedFiles(urls) }
                return
            }
            shareRequestID = nil
            isSharing = false
            switch result {
            case .success(let urls):
                if let url = urls.first { shareAudioItem = ShareAudioItem(url: url) }
            case .failure(.cancelled):
                break
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cancelSharing() {
        if shareRequestID != nil { ExportService.shared.cancelCurrentExport() }
        shareRequestID = nil
        isSharing = false
    }

    private func leaveAudio() {
        audio.stopPlayback()
        if canAccess, audio.hasRecording { saveRecording() }
        else if !isSaving { audio.discardRecording() }
    }

    private func revokeAccess() {
        showImportView = false
        exportScope = nil
        saveTask?.cancel()
        showQuota = false
        cancelSharing()
        if let item = shareAudioItem { ExportService.shared.cleanupExportedFiles([item.url]) }
        shareAudioItem = nil
        audio.stopPlayback()
        if !isSaving { audio.discardRecording() }
    }

    private func rename() {
        guard canAccess, let item = renameItem else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200, !name.contains("/"), !name.contains("\\") else {
            errorMessage = String(localized: "audio.error.name")
            return
        }
        item.fileName = name
        item.touch()
        do { try modelContext.save() }
        catch { modelContext.rollback(); errorMessage = String(localized: "audio.error.save") }
    }

    private func formatTime(_ time: Double) -> String {
        let seconds = time.isFinite ? Int(max(0, time)) : 0
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
