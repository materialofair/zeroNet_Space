import SwiftUI

/// A standalone tool with no vault data. Never add it to a backup or to
/// outgoing shares automatically. The recipient needs an independent copy.
struct BackupReaderExport: View {
    static let resource = Bundle.main.url(forResource: "SealedPocket-Reader", withExtension: "html")
    @State private var presenting = false
    @State private var saved = false

    var body: some View {
        Section {
            if let url = Self.resource {
                Button {
                    saved = false
                    presenting = true
                } label: {
                    Label(String(localized: "reader.save"), systemImage: "laptopcomputer")
                        .frame(minHeight: 36)
                }
                .accessibilityIdentifier("reader.save")
                .sheet(isPresented: $presenting) {
                    FilesExportPicker(urls: [url]) { completed in
                        saved = completed
                        presenting = false
                    }
                }
                if saved {
                    Label(String(localized: "reader.saved"), systemImage: "checkmark.circle")
                        .font(.callout)
                        .foregroundStyle(Color.vaultAccent)
                        .accessibilityIdentifier("reader.saved")
                }
            } else {
                Text(String(localized: "reader.missing"))
            }
        } header: {
            Text(String(localized: "reader.desktop"))
        } footer: {
            Text(String(localized: "reader.instructions"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            presenting = false
            saved = false
        }
    }
}
