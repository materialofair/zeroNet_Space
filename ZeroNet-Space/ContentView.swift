//
//  ContentView.swift
//  ZeroNet-Space
//
//  主内容视图（已认证后显示）
//  使用 MainTabView 展示标签栏界面
//

import SwiftData
import SwiftUI

struct ContentView: View {

    @EnvironmentObject var authViewModel: AuthenticationViewModel

    @EnvironmentObject private var guest: GuestModeManager
    @State private var noticeID: UUID?
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            if guest.isOwnerMode { ShareInboxNotice() }
            if let id = noticeID, guest.profile?.id == id {
                HStack {
                    Label(String(localized: "spaces.notice"), systemImage: "info.circle")
                        .font(.footnote)
                    Spacer(minLength: 0)
                    Button(String(localized: "common.ok")) {
                        UserDefaults.standard.set(true, forKey: id.uuidString + ".notice")
                        noticeID = nil
                    }
                    .frame(minWidth: 44, minHeight: 44)
                }
                .padding(.horizontal).padding(.vertical, 4)
                .background(.regularMaterial)
            }
            MainTabView()
                .environmentObject(authViewModel)
        }
        .modifier(FolderBackupLifecycle())
        .task(id: scenePhase) {
            guard scenePhase == .active, guest.hasLibraryAccess else { return }
            if guest.isOwnerMode {
                do {
                    let library = try OwnerLibrary(context: context, auth: authViewModel)
                    try RestoreStaging.collectAbandoned(in: library)
                    try library.collectExpiredTrash()
                } catch {
                    // Committed tombstones are retryable. The trash screen exposes any remaining failure.
                }
            }
            // A failed batch stays in the pending query for the next authenticated foreground.
            try? await VaultThumbnail.migrate(in: context, auth: authViewModel)
        }
        .onAppear {
            if let id = guest.profile?.id, !UserDefaults.standard.bool(forKey: id.uuidString + ".notice") {
                noticeID = id
            }
        }
    }
}

extension View {
    func vaultPreviewEnvironment() -> some View {
        modelContainer(for: [MediaItem.self, SecretNote.self, VaultFolder.self, VaultTrashItem.self], inMemory: true)
            .environmentObject(AuthenticationViewModel())
            .environmentObject(GuestModeManager.shared)
    }
}

#Preview {
    ContentView().vaultPreviewEnvironment()
}
