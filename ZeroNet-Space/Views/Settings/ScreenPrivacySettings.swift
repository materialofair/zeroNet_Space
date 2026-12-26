import SwiftUI

/// Device preferences also apply while a guest is using this phone.
struct ScreenPrivacySettings: View {
    @AppStorage(AppConstants.UserDefaultsKeys.coverCapturedScreen) private var coverCapture = false
    @AppStorage(AppConstants.UserDefaultsKeys.lockFaceDown) private var lockFaceDown = false

    var body: some View {
        Section {
            Toggle(isOn: $coverCapture) {
                Label(String(localized: "shield.capture"), systemImage: "rectangle.slash")
            }
            .accessibilityIdentifier("shield.capture")
            Toggle(isOn: $lockFaceDown) {
                Label(String(localized: "shield.flip"), systemImage: "lock.rotation")
            }
            .accessibilityIdentifier("shield.flip")
        } header: {
            Label(String(localized: "shield.title"), systemImage: "eye.slash")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "shield.captureHint"))
                Text(String(localized: "shield.flipHint"))
            }
        }
    }
}
