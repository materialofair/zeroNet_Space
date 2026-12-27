
import AVFoundation
import Photos
import SwiftUI

/// Describe what the system actually grants. Checking status must never
/// request new access or reveal a particular owner's backup destinations.
struct NetworkVerificationView: View {
    @State private var selectedTab = 0
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                Label(String(localized: "privacy.local"), systemImage: "lock.iphone")
                    .font(.headline).foregroundStyle(Color.vaultAccent)
                Text(String(localized: "privacy.offline"))
                Label(String(localized: "network.promise.zero.tracking.desc"), systemImage: "eye.slash")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker(String(localized: "network.verification.method"), selection: $selectedTab) {
                Text(String(localized: "network.tab.permissions")).tag(0)
                Text(String(localized: "network.tab.technical")).tag(1)
                Text(String(localized: "network.tab.dataFlow")).tag(2)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            switch selectedTab {
            case 0: permissions.id(phase)
            case 1: implementation
            default: dataFlow
            }
        }
        .navigationTitle(String(localized: "privacy.title"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var permissions: some View {
        Section {
            permission(String(localized: "network.permission.photos"), icon: "photo",
                       status: photoStatus(.readWrite), purpose: String(localized: "privacy.photos"))
            permission(String(localized: "live.save"), icon: "photo.badge.plus",
                       status: photoStatus(.addOnly), purpose: String(localized: "live.purpose"))
            permission(String(localized: "network.permission.camera"), icon: "camera",
                       status: status(.video), purpose: String(localized: "privacy.camera"))
            permission(String(localized: "network.permission.microphone"), icon: "mic",
                       status: status(.audio), purpose: String(localized: "privacy.mic"))
            permission(String(localized: "bio.title"), icon: "faceid",
                       status: String(localized: "privacy.optional"), purpose: String(localized: "bio.reason"))
            Button(String(localized: "privacy.system")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        } header: { Text(String(localized: "privacy.permission")) }
    }

    private func permission(_ name: String, icon: String, status: String, purpose: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent { Text(status) } label: { Label(name, systemImage: icon) }
            Text(purpose).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func status(_ type: AVMediaType) -> String {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: String(localized: "privacy.allowed")
        case .notDetermined: String(localized: "privacy.pending")
        default: String(localized: "privacy.denied")
        }
    }

    private func photoStatus(_ level: PHAccessLevel) -> String {
        switch PHPhotoLibrary.authorizationStatus(for: level) {
        case .authorized: String(localized: "privacy.allowed")
        case .limited: String(localized: "privacy.limited")
        case .notDetermined: String(localized: "privacy.pending")
        default: String(localized: "privacy.denied")
        }
    }

    @ViewBuilder private var implementation: some View {
        Section {
            LabeledContent(String(localized: "network.storage.database"),
                           value: String(localized: "network.storage.swiftdata"))
            LabeledContent(String(localized: "network.storage.encryption"), value: "AES-GCM")
            LabeledContent(String(localized: "network.encryption.keyDerivation"), value: "PBKDF2")
            Text(String(localized: "privacy.files"))
            Text(String(localized: "privacy.temp"))
        } header: { Text(String(localized: "network.storage.title")) }
        Section {
            Label(String(localized: "network.code.noAds"), systemImage: "checkmark")
            Label(String(localized: "network.code.noAnalytics"), systemImage: "checkmark")
            Label(String(localized: "network.code.noThirdPartySDK"), systemImage: "checkmark")
        }
    }

    @ViewBuilder private var dataFlow: some View {
        Section {
            Text(String(localized: "privacy.photos"))
            Text(String(localized: "live.copyWarning"))
            Text(String(localized: "network.import.cloud.notice"))
            Text(String(localized: "privacy.temp"))
            Text(String(localized: "tray.scope"))
        } header: { Text(String(localized: "network.dataFlow.title")) }
        Section {
            Text(String(localized: "auto.hint"))
            Text(String(localized: "auto.syncHint"))
            Text(String(localized: "auto.provider"))
            Text(String(localized: "auto.keep"))
        } header: {
            Text(String(localized: "auto.title") + " · " + String(localized: "privacy.optional"))
        }
    }
}

#Preview {
    NavigationStack { NetworkVerificationView() }
}
