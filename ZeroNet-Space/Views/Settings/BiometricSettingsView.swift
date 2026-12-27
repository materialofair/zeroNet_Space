import SwiftData
import SwiftUI

struct BiometricSettingsView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var auth: AuthenticationViewModel
    @State private var enabled = KeychainService.shared.biometry.enabled
    @State private var busy = false
    @State private var error = false
    @State private var task: Task<Void, Never>?
    private let access = KeychainService.shared.biometry

    var body: some View {
        GuestOwnerGate(hint: String(localized: "protection.verify")) { owner in
            Form {
                Section {
                    Label(String(localized: "bio.hint"), systemImage: "lock.shield")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    if access.disguised {
                        Text(String(localized: "bio.calculator")).foregroundStyle(.secondary)
                    }
                }
                Section {
                    if busy {
                        ProgressView()
                    } else if enabled {
                        Label(String(localized: "bio.enabled"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.vaultAccent).accessibilityIdentifier("bio.enabled")
                        Button(String(localized: "bio.disable"), role: .destructive) {
                            do { try access.disable() } catch { self.error = true }
                            enabled = access.enabled
                        }
                        .accessibilityIdentifier("bio.disable")
                    } else {
                        Button(String(localized: "bio.enable")) { enable(owner) }
                            .disabled(access.disguised)
                            .accessibilityIdentifier("bio.enable")
                    }
                } footer: {
                    Text(String(localized: "bio.reset"))
                }
            }
        }
        .navigationTitle(String(localized: "bio.title"))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear(perform: cancel)
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in cancel() }
        .alert(String(localized: "bio.title"), isPresented: $error) {
            Button(String(localized: "common.ok")) {}
        } message: { Text(String(localized: "bio.failed")) }
    }

    private func enable(_ owner: GuestOwnerSession) {
        guard owner.active, !busy else { return }
        busy = true
        task = Task { @MainActor in
            defer { busy = false }
            do {
                let library = try OwnerLibrary(context: context, auth: auth)
                try await access.enable(owner: library, keychain: .shared)
            } catch {
                if owner.active && !Task.isCancelled { self.error = true }
            }
            enabled = access.enabled
        }
    }

    private func cancel() {
        if busy { task?.cancel(); access.cancel() }
        task = nil
        busy = false
    }
}
