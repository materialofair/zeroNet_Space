import SwiftUI

struct PrivacyPolicyLink: View {
    var body: some View {
        if let destination = AppConstants.privacyPolicyURL {
            Link(destination: destination) {
                Label(String(localized: "privacy.policy"), systemImage: "arrow.up.right.square")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("privacy.policy")
        }
    }
}
