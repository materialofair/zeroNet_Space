
import Foundation
import SwiftData

/// Each installation publishes its own independently restorable snapshots.
/// Devices only exchange additions. Edits, moves, and deletions never overwrite
/// another vault. Identical names alone are not evidence of equal content.
@MainActor
struct FolderBackup {
    let library: OwnerLibrary
    var store = FolderBackupStore.local

    private func directory(for plan: FolderBackupPlan) async throws -> FolderDirectory {
        let folder = try await vaultWork { try FolderDirectory(root: plan.resolve()) }
        _ = try library.key()
        return folder
    }

    func settings() async throws -> FolderBackupPlan {
        let key = try library.key()
        let loaded = try await vaultWork { [store] in try store.read(key: key) }
        _ = try library.key()
        return loaded
    }

    func configure(folder: URL, password: String, login: String, sharesAdditions: Bool) async throws {
        _ = try library.key()
        guard !store.exists else { throw BackupProblem.changed }
        guard OwnerLibrary.validBackupPassword(password), !login.isEmpty, login != password else {
            throw BackupProblem.weakPassword
        }
        let plan = try await vaultWork {
            try FolderBackupPlan(folder: folder, password: password, sharesAdditions: sharesAdditions)
        }
        // A wrong password or inaccessible provider must not silently create a
        // second, incompatible sync set alongside the user's existing vaults.
        let directory = try await directory(for: plan)
        if sharesAdditions {
            let peers = try await vaultWork { try directory.peers(excluding: plan.device) }
            for peer in peers {
                let (url, _) = try await checkedCopy(peer, plan: plan, in: directory)
                BackupStorage.discard(url)
            }
        }
        guard !store.exists else { throw BackupProblem.changed }
        try await store.save(plan, library: library)
    }

    func open(_ edition: FolderEdition) async throws -> (URL, VerifiedBackup, String) {
        let plan = try await settings()
        guard plan.history.contains(where: { $0.edition == edition }) ||
                plan.received[edition.device] == edition || plan.pending[edition.device] == edition
        else { throw BackupProblem.changed }
        let directory = try await directory(for: plan)
        let (url, verified) = try await checkedCopy(edition, plan: plan, in: directory)
        return (url, verified, plan.password)
    }

    private func checkedCopy(_ edition: FolderEdition, plan: FolderBackupPlan,
                             in directory: FolderDirectory) async throws -> (URL, VerifiedBackup) {
        _ = try library.key()
        let url = try await vaultWork { try directory.read(edition) }
        do {
            let preview = try await library.verifyBackup(url, password: plan.password)
            guard preview.manifest.edition == edition else { throw BackupProblem.invalid }
            if let stored = plan.history.first(where: { $0.edition == edition }),
               stored.fingerprint != preview.fingerprint { throw BackupProblem.changed }
            return (url, preview)
        } catch {
            BackupStorage.discard(url)
            throw error
        }
    }

    private func receive(in directory: FolderDirectory, plan: inout FolderBackupPlan) async throws {
        let device = plan.device
        let peers = try await vaultWork { try directory.peers(excluding: device) }
        var waiting = Set<UUID>()
        plan.peerFailures = 0
        plan.pending = [:]
        var differences = plan.differencesAtReceipt ?? [:]
        for peer in peers {
            _ = try library.key()
            do {
                if let prior = plan.received[peer.device] {
                    if prior == peer { continue }
                    guard prior.sequence < peer.sequence else { throw BackupProblem.changed }
                }
                let (url, preview) = try await checkedCopy(peer, plan: plan, in: directory)
                defer { BackupStorage.discard(url) }
                let available = try library.availability(for: preview)
                let new = available.eligible.subtracting(plan.seen)
                let selected = available.fittingSelection(new, in: preview.manifest)
                if !selected.isEmpty {
                    plan.imported += try await library.restoreBackup(url, password: plan.password,
                                                                     preview: preview, selected: selected)
                }
                plan.seen.formUnion(selected)
                plan.seen.formUnion(available.existing)
                differences[peer.nonce] = available.versions.count
                if selected == new {
                    plan.received[peer.device] = peer
                } else {
                    waiting.formUnion(new.subtracting(selected))
                    plan.pending[peer.device] = peer
                }
            } catch {
                _ = try library.key()
                // An unreadable peer never stops protection of the local copy.
                plan.peerFailures += 1
            }
        }
        let current = Set(plan.received.values.map(\.nonce) + plan.pending.values.map(\.nonce))
        plan.differencesAtReceipt = differences.filter { current.contains($0.key) }
        plan.deferred = waiting.subtracting(plan.seen).count
    }

    private func publish(in directory: FolderDirectory, plan: inout FolderBackupPlan,
                         forceCheck: Bool, progress: OwnerLibrary.Progress) async throws {
        let current = try library.inventory().manifest
        guard !current.entries.isEmpty || !current.folders.isEmpty else { return }
        let stamp = try await vaultWork { try FolderSnapshot.stamp(current) }
        if let last = plan.history.first, last.inventory == stamp {
            let verify = forceCheck || Date().timeIntervalSince(plan.lastVerified ?? .distantPast) >= 86_400
            if try await vaultWork({ try directory.contains(last, verify: verify) }) {
                if verify { plan.lastVerified = Date() }
                return
            }
        }
        let previous = plan.history.first?.edition.sequence ?? 0
        guard previous < UInt64.max else { throw BackupProblem.save }
        let edition = FolderEdition(device: plan.device, sequence: previous + 1,
                                    sharesAdditions: plan.sharesAdditions)
        let (url, backup) = try await library.makeBackup(password: plan.password, edition: edition, progress: progress)
        defer { BackupStorage.discard(url) }
        let snapshot = FolderSnapshot(edition: edition, created: backup.manifest.created, size: backup.fileSize,
                                      fingerprint: backup.fingerprint, inventory: try FolderSnapshot.stamp(backup.manifest))
        _ = try library.key()
        try await vaultWork { try directory.publish(url, as: snapshot) }
        _ = try library.key()
        plan.history.insert(snapshot, at: 0)
        plan.lastVerified = Date()
        // Journal the new, verified copy before considering any rotation.
        try await store.save(plan, library: library)
    }

    @discardableResult
    func run(forceCheck: Bool = false, progress: OwnerLibrary.Progress = { _ in }) async throws -> FolderBackupPlan {
        var plan = try await settings()
        let directory = try await directory(for: plan)
        if plan.sharesAdditions {
            var trash = FetchDescriptor<VaultTrashItem>()
            trash.propertiesToFetch = [\.id]
            plan.seen.formUnion(try library.writer().fetch(trash).map(\.id))
            plan.seen.formUnion(try library.inventory().manifest.entries.map(\.id))
            do {
                try await receive(in: directory, plan: &plan)
            } catch {
                _ = try library.key()
                plan.peerFailures = max(plan.peerFailures, 1)
            }
            try await store.save(plan, library: library)
        }
        try await publish(in: directory, plan: &plan, forceCheck: forceCheck, progress: progress)
        plan.retentionWarning = false
        while plan.history.count > 3, let old = plan.history.last {
            _ = try library.key()
            do {
                try await vaultWork { try directory.retire(old) }
                plan.history.removeLast()
            } catch BackupProblem.changed {
                // A modified copy no longer belongs to the rotation. Leave
                // it in Files and continue managing only our own snapshots.
                plan.retentionWarning = true
                plan.history.removeLast()
            } catch {
                _ = try library.key()
                plan.retentionWarning = true
                break
            }
        }
        plan.lastCheck = Date()
        try await store.save(plan, library: library)
        return plan
    }
}
