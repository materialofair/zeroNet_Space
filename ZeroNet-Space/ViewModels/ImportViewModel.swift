internal import Combine
import Foundation
import PhotosUI
import SwiftData
import UniformTypeIdentifiers

/// Keep provider handles only for the lifetime of the authenticated sheet.
enum ImportBatch {
    case photos([PHPickerResult])
    case files([URL])
    case livePair(LivePhotoSelection)

    var count: Int {
        switch self {
        case .photos(let picks): picks.count
        case .files(let urls): urls.count
        case .livePair: 1
        }
    }

    func name(at index: Int) -> String {
        switch self {
        case .files(let urls): return urls[index].lastPathComponent
        case .livePair(let pair): return pair.still.lastPathComponent + " + " + pair.motion.lastPathComponent
        case .photos(let picks):
            let provider = picks[index].itemProvider
            let video = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
            return provider.suggestedName ?? (video ? MediaType.video : .photo).displayName
        }
    }

    func subset(_ indices: Set<Int>) -> ImportBatch {
        let ordered = indices.filter { (0..<count).contains($0) }.sorted()
        switch self {
        case .photos(let picks): return .photos(ordered.map { picks[$0] })
        case .files(let urls): return .files(ordered.map { urls[$0] })
        case .livePair: return ordered.isEmpty ? .files([]) : self
        }
    }

    var encryptedFile: URL? {
        guard case .files(let urls) = self else { return nil }
        return urls.first { $0.pathExtension.lowercased() == "encrypted" }
    }

    var needsSeparation: Bool { count > 1 && encryptedFile != nil }
}

@MainActor
final class ImportViewModel: ObservableObject {
    @Published private(set) var quota: ImportQuota?
    @Published private(set) var batch: ImportBatch?
    @Published var selection = Set<Int>()
    @Published private(set) var saved: [MediaItem] = []
    @Published private(set) var failures: [Int: String] = [:]
    @Published private(set) var errorMessage: String?
    @Published private(set) var isImporting = false
    @Published private(set) var progress: ImportProgress?
    @Published var showPassword = false

    private weak var authentication: AuthenticationViewModel?
    private var generation: UUID?
    private var context: ModelContext?
    @Published private(set) var folderID: UUID?
    private var task: Task<Void, Never>?
    private var onComplete: (([MediaItem]) -> Void)?

    var selected: ImportBatch? { batch?.subset(selection) }

    func configure(context: ModelContext, auth: AuthenticationViewModel, folderID: UUID?,
                   onComplete: @escaping ([MediaItem]) -> Void) {
        guard generation == nil else { return }
        self.context = context
        authentication = auth
        generation = auth.presentationGeneration
        self.folderID = folderID
        self.onComplete = onComplete
        refresh()
    }

    func refresh() {
        guard active, let context else { return }
        quota = try? ImportQuota(in: context)
    }

    private var active: Bool {
        guard let generation, let context, GuestWorkspace.permits(context.container) else { return false }
        return GuestModeManager.shared.canImport && authentication?.canPresentSensitiveResult(generation) == true
    }

    func chooseFolder(_ id: UUID?) {
        guard active, !isImporting, AppSettings.shared.isVIP else { return }
        folderID = id
    }

    func receive(_ picks: ImportBatch) {
        guard active, !isImporting, picks.count > 0 else { return }
        batch = picks
        selection = Set(0..<picks.count)
        // Let the picker finish dismissing before the user opens the password sheet.
        if picks.encryptedFile == nil { submit() }
    }

    func submit(originalPassword: String? = nil) {
        guard active, !isImporting, let selected, selected.count > 0, !selected.needsSeparation,
              let context, let auth = authentication, let generation else { return }
        refresh()
        guard AppSettings.shared.isVIP || selected.count <= (quota?.remaining ?? 0) else { return }
        if selected.encryptedFile != nil && originalPassword == nil {
            showPassword = true
            return
        }
        guard let password = auth.sessionPassword else {
            errorMessage = String(localized: "import.error.noPassword")
            return
        }
        isImporting = true
        errorMessage = nil
        failures.removeAll()
        let destination = folderID
        let files = FileStorageService.shared
        let service = MediaImportService.shared
        task = Task {
            defer {
                task = nil
                progress = nil
                isImporting = false
                if active { refresh() }
            }
            do {
                guard active, !Task.isCancelled else { return }
                var failed = [Int: String]()
                let failure: (Int, Error) -> Void = { failed[$0] = $1.localizedDescription }
                let update: (ImportProgress) -> Void = { step in
                    if self.active { self.progress = step }
                }
                let items: [MediaItem]
                if let url = selected.encryptedFile, let originalPassword {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    guard url.isFileURL, scoped || FileManager.default.isReadableFile(atPath: url.path) else {
                        throw ImportError.permissionDenied
                    }
                    items = try await service.importEncryptedFileWithReencryption(
                        url: url, originalPassword: originalPassword, newPassword: password)
                } else {
                    switch selected {
                    case .photos(let picks):
                        items = try await service.importMedia(from: picks, password: password,
                                                             onFailure: failure, progress: update)
                    case .files(let urls):
                        items = try await service.importFiles(from: urls, password: password,
                                                             onFailure: failure, progress: update)
                    case .livePair(let pair):
                        update(ImportProgress(current: 0, total: 1, currentFileName: pair.still.lastPathComponent))
                        do {
                            items = [try await service.importLiveFiles(pair, password: password)]
                        } catch {
                            try Task.checkCancellation()
                            failure(0, error)
                            items = []
                        }
                    }
                }
                // Persist also owns cleanup of uncommitted ciphertext on lock, stop or quota races.
                if !items.isEmpty {
                    try MediaImportService.persist(items, in: context, folderID: destination,
                                                   authentication: auth, generation: generation, files: files)
                }
                guard active else { return }
                let retry = failed.keys.sorted()
                batch = retry.isEmpty ? nil : selected.subset(Set(retry))
                selection = Set(retry.indices)
                for (next, original) in retry.enumerated() { failures[next] = failed[original] }
                if !items.isEmpty {
                    saved.append(contentsOf: items)
                    onComplete?(items)
                }
            } catch is CancellationError {
                // Keep the selection for a user-initiated stop. Lock clears it in invalidate().
            } catch {
                guard active else { return }
                errorMessage = originalPassword != nil && error is EncryptionError
                    ? String(localized: "importError.passwordOrDamage") : error.localizedDescription
            }
        }
    }

    func stop() { task?.cancel() }

    func invalidate() {
        generation = nil
        folderID = nil
        stop()
        showPassword = false
        batch = nil
        selection.removeAll()
        saved.removeAll()
        failures.removeAll()
        errorMessage = nil
        progress = nil
        onComplete = nil
    }
}
