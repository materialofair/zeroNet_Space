//
//  MediaView.swift
//  ZeroNet-Space
//
//  影音视图（合并视频与音频两个子标签）
//

import SwiftUI

struct MediaView: View {
    @Environment(\.vaultUsesSidebar) private var usesSidebar

    // MARK: - Environment

    @EnvironmentObject var authViewModel: AuthenticationViewModel
    @EnvironmentObject private var guest: GuestModeManager
    @ObservedObject private var settings = AppSettings.shared

    // MARK: - State

    @Binding var selectedSection: Int
    @State private var videoPosition = FolderPosition()
    @State private var audioPosition = FolderPosition()

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ZStack {
                if selectedSection == 0 {
                    VideosView()
                        .environmentObject(authViewModel)
                        .environment(\.mediaFolderPosition, $videoPosition)
                } else {
                    AudioView()
                        .environment(\.mediaFolderPosition, $audioPosition)
                }
            }
            .toolbar(usesSidebar ? .hidden : .visible, for: .tabBar)
            .navigationTitle(String(localized: "tab.media"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("", selection: $selectedSection) {
                        Text(String(localized: "tab.videos")).tag(0)
                        Text(String(localized: "tab.audio")).tag(1)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 180)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in clearPositions() }
        .onChange(of: guest.currentMode) { _, _ in clearPositions() }
        .onChange(of: settings.isVIP) { _, _ in clearPositions() }
    }

    private func clearPositions() {
        videoPosition = FolderPosition()
        audioPosition = FolderPosition()
    }
}

// MARK: - Preview

#Preview {
    MediaView(selectedSection: .constant(0)).vaultPreviewEnvironment()
}
