import SwiftData
import SwiftUI

/// A scene holds only the URL delivered by iOS. No file read, persistent grant
/// or filename on the lock screen. BackupReader still checks the regular file,
/// password, every frame, and EOF before offering any records.
struct IncomingBackup: Identifiable {
    let id = UUID()
    let url: URL

    init?(_ url: URL) {
        guard url.isFileURL, url.user == nil, url.password == nil, url.port == nil,
              url.host().map({ $0.isEmpty || $0.lowercased() == "localhost" }) ?? true,
              url.query() == nil, url.fragment() == nil, !url.hasDirectoryPath,
              url.pathExtension.lowercased() == BackupStorage.fileExtension,
              url.path().hasPrefix("/"), !url.path().contains("\0"),
              !url.pathComponents.contains("..") else { return nil }
        self.url = url
    }
}

struct IncomingBackupHandler: ViewModifier {
    @ObservedObject var auth: AuthenticationViewModel
    @ObservedObject var guest: GuestModeManager
    let library: ModelContainer
    @State private var pending: IncomingBackup?
    @State private var presented: IncomingBackup?

    private var owner: Bool { auth.isAuthenticated && guest.isOwnerMode }

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                guard !guest.isGuestMode, let request = IncomingBackup(url) else { return }
                pending = request
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if owner, let request = pending {
                    HStack(spacing: 12) {
                        Button {
                            presented = request
                            pending = nil
                        } label: {
                            Label(String(localized: "transfer.review"), systemImage: "lock.doc")
                                .font(.subheadline.weight(.medium))
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("transfer.review")
                        Spacer()
                        Button { pending = nil } label: {
                            Label(String(localized: "common.close"), systemImage: "xmark")
                                .labelStyle(.iconOnly).frame(width: 44, height: 44)
                        }
                        .accessibilityIdentifier("transfer.discard")
                    }
                    .foregroundStyle(Color.vaultAccent)
                    .padding(.leading).padding(.trailing, 4)
                    .background(.regularMaterial)
                }
            }
            .sheet(item: $presented) { request in
                if owner {
                    NavigationStack {
                        GuestOwnerGate(canCancel: true, hint: String(localized: "protection.verify")) { _ in
                            BackupView(mode: .restore, input: request.url)
                                .toolbar {
                                    ToolbarItem(placement: .cancellationAction) {
                                        Button(String(localized: "common.close")) { presented = nil }
                                            .accessibilityIdentifier("transfer.close")
                                    }
                                }
                        }
                        .navigationTitle(String(localized: "transfer.review"))
                        .navigationBarTitleDisplayMode(.inline)
                    }
                    .modelContainer(library)
                    .environmentObject(auth)
                    .environmentObject(guest)
                }
            }
            .onChange(of: guest.isGuestMode) { _, isGuest in
                if isGuest { clear() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in clear() }
    }

    private func clear() {
        pending = nil
        presented = nil
    }
}
