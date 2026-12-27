import SwiftUI

/// Every entry sells the same non-consumable. Only the task to resume differs.
struct VIPPurchaseView: View {
    enum Reason {
        case folders, diary, imports, recording, settings, icons, lookup, guestSpaces

        var title: String {
            switch self {
            case .guestSpaces: String(localized: "spaces.title")
            case .folders: String(localized: "vip.folders")
            case .diary: String(localized: "vip.diary")
            case .imports: String(localized: "vip.imports")
            case .recording: String(localized: "vip.recording")
            case .settings: String(localized: "vip.title")
            case .lookup: String(localized: "lookup.vip")
            case .icons: String(localized: "appicon.vip.title")
            }
        }

        var icon: String {
            switch self {
            case .guestSpaces: "person.3.fill"
            case .folders: "folder.badge.plus"
            case .diary: "doc.richtext"
            case .imports: "square.and.arrow.down"
            case .recording: "waveform"
            case .settings: "checkmark.seal"
            case .lookup: "text.magnifyingglass"
            case .icons: "app.dashed"
            }
        }
    }

    let reason: Reason
    let onUnlocked: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var authentication: AuthenticationViewModel
    @EnvironmentObject private var guest: GuestModeManager
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var store = PurchaseManager.shared
    @State private var session: UUID?

    private var active: Bool {
        guard let session else { return false }
        return authentication.canPresentSensitiveResult(session)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Image(systemName: reason.icon)
                        .font(.largeTitle).foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(reason.title).font(.title.bold()).accessibilityIdentifier("vip.title")
                    if reason == .guestSpaces {
                        Text(String(localized: "spaces.benefit"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(String(localized: "vip.benefits"))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    actions
                    Text(String(localized: "vip.restoreHint"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 480, alignment: .leading)
                .padding(22)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(String(localized: "vip.title") + " · " + String(localized: "vip.buy"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "vip.continueFree")) { session = nil; dismiss() }
                        .accessibilityIdentifier(reason == .diary ? "diary.pdf.vipDone" : "vip.close")
                }
            }
        }
        .tint(.vaultAccent)
        .interactiveDismissDisabled(store.isLoading && store.localizedPrice != nil)
        .task {
            guard authentication.isAuthenticated, guest.isOwnerMode else { dismiss(); return }
            session = authentication.presentationGeneration
            if settings.isVIP { finish(); return }
            if !store.isLoading { await store.loadProducts() }
        }
        .onChange(of: settings.isVIP) { _, unlocked in if unlocked { finish() } }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            session = nil
            dismiss()
        }
        .onChange(of: guest.currentMode) { _, mode in if mode != .owner { session = nil; dismiss() } }
        .onDisappear { session = nil }
    }

    @ViewBuilder private var actions: some View {
        VStack(spacing: 12) {
            if let price = store.localizedPrice {
                Button {
                    guard active, !store.isLoading else { return }
                    Task { if active { _ = await store.purchase() } }
                } label: {
                    Text(((reason == .settings || reason == .guestSpaces) ? String(localized: "vip.buy") : reason.title) + " · " + price)
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.awaitingApproval)
                .accessibilityIdentifier(reason == .diary ? "diary.pdf.purchase" : "vip.purchase")
            } else if !store.isLoading {
                Button {
                    Task { if active { await store.loadProducts() } }
                } label: {
                    Label(String(localized: "common.retry"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("vip.retry")
            }
            if store.isLoading { ProgressView().frame(maxWidth: .infinity) }
            if let error = store.purchaseError, error != String(localized: "iap.error.cancelled") {
                Text(error).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("vip.error")
            }
            Button(String(localized: "iap.restorePurchases")) {
                Task { if active { await store.restorePurchases() } }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityIdentifier(reason == .diary ? "diary.pdf.restore" : "vip.restore")
        }
        .disabled(!active || store.isLoading)
    }

    private func finish() {
        guard active, settings.isVIP else { return }
        session = nil
        onUnlocked()
        dismiss()
    }
}

extension Color {
    static let vaultAccent = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.35, green: 0.83, blue: 0.78, alpha: 1)
            : UIColor(red: 0.02, green: 0.38, blue: 0.38, alpha: 1)
    })
}
