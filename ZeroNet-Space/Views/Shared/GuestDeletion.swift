import SwiftData
import SwiftUI

/// A guest always deletes just their own copy. Owners choose what to do with assigned copies.
@MainActor
struct GuestDeletion: Identifiable {
    let id = UUID()
    let ids: Set<UUID>
    let report: VaultCheck?
    let didRemove: @MainActor () -> Void

    init(ids: Set<UUID>, report: VaultCheck? = nil, didRemove: @escaping @MainActor () -> Void = {}) {
        self.ids = ids
        self.report = report
        self.didRemove = didRemove
    }

    static func message(_ permanent: String, count: Int = 1) -> String {
        guard GuestModeManager.shared.isOwnerMode else { return permanent }
        return String(format: String(localized: "trash.confirm"), count)
    }
}

extension View {
    func guestDeletionConfirmation(_ pending: Binding<GuestDeletion?>) -> some View {
        modifier(GuestDeletionConfirmation(pending: pending))
    }
}

private struct GuestDeletionConfirmation: ViewModifier {
    @Binding var pending: GuestDeletion?
    @EnvironmentObject private var auth: AuthenticationViewModel
    @Environment(\.modelContext) private var context
    @State private var deleting = false
    @State private var job: Task<Void, Never>?
    @State private var needsChoice = false
    @State private var failed = false
    @State private var message = ""
    @State private var generation: UUID?

    func body(content: Content) -> some View {
        content
            .disabled(deleting)
            .overlay {
                if deleting {
                    ProgressView().padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
                job?.cancel()
                pending = nil
                needsChoice = false
                failed = false
                message = ""
            }
            .onChange(of: pending?.id) { _, request in
                guard request != nil, let pending else { return }
                generation = auth.presentationGeneration
                do {
                    if GuestTransfer.hasGuests, !(try GuestTransfer.assignments(for: pending.ids, auth: auth)).isEmpty {
                        needsChoice = true
                    } else {
                        finish(withdraw: false)
                    }
                } catch {
                    self.pending = nil
                    message = String(localized: "trash.failed")
                    failed = true
                }
            }
            .alert(String(localized: "spaces.related"), isPresented: $needsChoice) {
                Button(String(localized: "spaces.withCopies"), role: .destructive) { finish(withdraw: true) }
                Button(String(localized: "spaces.originalOnly"), role: .destructive) { finish(withdraw: false) }
                Button(String(localized: "common.cancel"), role: .cancel) { pending = nil }
            } message: {
                Text(String(localized: "spaces.relatedHint"))
            }
            .alert(message, isPresented: $failed) {
                Button(String(localized: "common.ok")) {}
            }
    }

    private func finish(withdraw: Bool) {
        guard let operation = pending, let generation else { return }
        pending = nil
        deleting = true
        job = Task { @MainActor in
            defer { deleting = false; job = nil }
            guard auth.canPresentSensitiveResult(generation) else { return }
            do {
                var check: OwnerLibrary.CheckedCopies?
                if let report = operation.report {
                    check = try await OwnerLibrary(context: context, auth: auth).checkRemoval(operation.ids, in: report)
                }
                guard auth.canPresentSensitiveResult(generation) else { return }
                if withdraw {
                    let copies = try GuestTransfer.assignments(for: operation.ids, auth: auth)
                    for (profile, ids) in copies {
                        try GuestTransfer.checkRemoval(profile, ids: ids, auth: auth)
                    }
                    for (profile, ids) in copies {
                        try await GuestTransfer.revoke(ids, from: profile, auth: auth)
                    }
                }
                guard auth.canPresentSensitiveResult(generation) else { return }
                try await VaultTrash.remove(operation.ids, in: context, auth: auth, check: check)
                guard auth.canPresentSensitiveResult(generation) else { return }
                operation.didRemove()
            } catch {
                if auth.canPresentSensitiveResult(generation) {
                    message = String(localized: "trash.failed")
                    failed = true
                }
            }
        }
    }
}
