
internal import Combine
import Foundation
import SwiftData
import SwiftUI

/// A presentation snapshot has no bookmark, passphrase or catalogue of IDs.
struct FolderBackupReport {
    let label: String
    let sync: Bool
    let history: [FolderSnapshot]
    let peers: [FolderEdition]
    let differencesAtReceipt: [UUID: Int]
    let lastCheck: Date?
    let imported: Int
    let deferred: Int
    let warning: Bool

    init(_ plan: FolderBackupPlan) {
        label = plan.label
        sync = plan.sharesAdditions
        history = plan.history
        let current = plan.received.merging(plan.pending) { _, pending in pending }
        peers = current.values.sorted { $0.device.uuidString < $1.device.uuidString }
        differencesAtReceipt = plan.differencesAtReceipt ?? [:]
        lastCheck = plan.lastCheck
        imported = plan.imported
        deferred = plan.deferred
        warning = plan.peerFailures > 0 || plan.retentionWarning
    }
}

@MainActor
final class FolderBackupCoordinator: ObservableObject {
    static let shared = FolderBackupCoordinator()
    @Published private(set) var report: FolderBackupReport?
    @Published private(set) var running = false
    @Published private(set) var progress: BackupProgress?
    @Published private(set) var failure: String?

    private let store: FolderBackupStore
    private var scenes = Set<UUID>()
    private var operation: Task<Void, Never>?
    private var scheduled: Task<Void, Never>?
    private var token = UUID()
    private var queued = false

    init(store: FolderBackupStore = .local) { self.store = store }

    var configured: Bool { store.exists }

    func active(_ scene: UUID, library: OwnerLibrary) {
        scenes.insert(scene)
        if configured { schedule(library, after: 2) }
    }

    func inactive(_ scene: UUID) {
        scenes.remove(scene)
        if scenes.isEmpty { cancel() }
    }

    func locked() {
        scenes.removeAll()
        cancel()
        report = nil
        failure = nil
    }

    func changed(_ library: OwnerLibrary) {
        guard configured, !scenes.isEmpty else { return }
        if running { queued = true } else { schedule(library, after: 12) }
    }

    private func schedule(_ library: OwnerLibrary, after delay: Int) {
        scheduled?.cancel()
        scheduled = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
                _ = try library.key()
                guard let self, !self.scenes.isEmpty, self.configured else { return }
                self.run(library, manual: false)
            } catch { return }
        }
    }

    func run(_ library: OwnerLibrary, manual: Bool = true,
             configure: (@MainActor (FolderBackup) async throws -> Void)? = nil) {
        guard !running, !scenes.isEmpty, (try? library.key()) != nil else { return }
        scheduled?.cancel()
        let id = UUID()
        token = id
        running = true
        failure = nil
        let service = FolderBackup(library: library, store: store)
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.token == id {
                    self.progress = nil
                    self.running = false
                    self.operation = nil
                    if self.queued || self.failure != nil || self.report?.sync == true {
                        self.schedule(library, after: self.queued ? 12 : 180)
                    }
                    self.queued = false
                }
            }
            do {
                try await configure?(service)
                if self.report == nil {
                    let loaded = try await service.settings()
                    if self.token == id { self.report = FolderBackupReport(loaded) }
                }
                let update = BackupProgress.forDisplay { state in
                    if self.token == id { self.progress = state }
                }
                let plan = try await service.run(forceCheck: manual, progress: update)
                _ = try library.key()
                if self.token == id { self.report = FolderBackupReport(plan) }
            } catch {
                guard self.token == id, (try? library.key()) != nil else { return }
                self.failure = (error as? BackupProblem)?.errorDescription ?? String(localized: "auto.failed")
            }
        }
    }

    func disable(_ library: OwnerLibrary) {
        cancel()
        do {
            try store.forget(library: library)
            report = nil
            failure = nil
        } catch { failure = String(localized: "auto.failed") }
    }

    private func cancel() {
        token = UUID()
        scheduled?.cancel()
        scheduled = nil
        operation?.cancel()
        operation = nil
        queued = false
        progress = nil
        running = false
    }
}

/// All app windows share a single job. Only an active, authenticated owner
/// window schedules work. Guest saves, previews and locked scenes don't.
struct FolderBackupLifecycle: ViewModifier {
    @EnvironmentObject private var auth: AuthenticationViewModel
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @State private var id = UUID()
    private let jobs = FolderBackupCoordinator.shared

    func body(content: Content) -> some View {
        content
            .onChange(of: phase, initial: true) { _, phase in
                if phase == .active, let library = try? OwnerLibrary(context: context, auth: auth) {
                    jobs.active(id, library: library)
                } else if phase == .background {
                    jobs.inactive(id)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { event in
                guard phase == .active, let source = event.object as? ModelContext,
                      source.container === context.container, jobs.configured,
                      let owner = try? OwnerLibrary(context: context, auth: auth) else { return }
                jobs.changed(owner)
            }
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in jobs.locked() }
            .onDisappear { jobs.inactive(id) }
    }
}
