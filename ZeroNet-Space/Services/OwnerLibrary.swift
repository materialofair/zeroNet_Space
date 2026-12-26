import Foundation
import SwiftData

extension Notification.Name {
    static let vaultLibraryChanged = Notification.Name("SealedPocket.vaultLibraryChanged")
}

/// A handle to a particular unlocked owner session. A later owner login must
/// never authorize work started by an earlier session, even in a second window.
@MainActor
struct OwnerLibrary {
    let container: ModelContainer
    let resources: VaultResources
    let authorize: @MainActor () throws -> String

    func key() throws -> String {
        try Task.checkCancellation()
        let password = try authorize()
        guard !password.isEmpty else { throw GuestCredentialError.unavailable }
        return password
    }

    func writer() throws -> ModelContext {
        _ = try key()
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    func didChange() {
        NotificationCenter.default.post(name: .vaultLibraryChanged, object: container)
    }
}

extension OwnerLibrary {
    init(context: ModelContext, auth: AuthenticationViewModel) throws {
        let generation = auth.presentationGeneration
        let container = context.container
        self.init(container: container, resources: .owner) { [weak auth] in
            guard let auth, auth.canPresentSensitiveResult(generation),
                  GuestWorkspace.active == nil, GuestWorkspace.permits(container),
                  VaultResources.active === VaultResources.owner,
                  let key = auth.sessionPassword, GuestModeManager.shared.authenticatesOwnerKey(key)
            else { throw GuestCredentialError.unavailable }
            return key
        }
        _ = try key()
    }
}

/// Propagate cancellation into the blocking file and encryption loops.
nonisolated func vaultWork<Value: Sendable>(
    _ operation: @escaping @Sendable () throws -> Value
) async throws -> Value {
    try Task.checkCancellation()
    let work = Task.detached(priority: .userInitiated) {
        try Task.checkCancellation()
        return try operation()
    }
    return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
}
