//
//  ZeroNetSpaceApp.swift
//  零网络空间 (ZeroNet Space)
//
//  Created by WangQiao on 2025/11/5.
//  Modified: 添加认证流程和MediaItem数据模型
//

import SwiftData
import SwiftUI

extension ModelConfiguration {
    /// Adding the inbox entitlement must not move an existing owner's default.store
    /// into the extension's App Group, or make the vault part of CloudKit.
    static func privateVault(schema: Schema) -> ModelConfiguration {
        ModelConfiguration(schema: schema, groupContainer: .none, cloudKitDatabase: .none)
    }
}

@main
struct Private_AlbumApp: App {

    // MARK: - State

    @StateObject private var authViewModel = AuthenticationViewModel()
    @StateObject private var guestModeManager = GuestModeManager.shared
    @State private var showLaunchScreen = true

    @Environment(\.scenePhase) private var scenePhase

    // MARK: - SwiftData Container

    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            MediaItem.self,  // 媒体项模型
            SecretNote.self,  // 私密笔记模型
            VaultFolder.self,
            VaultTrashItem.self,
        ])
        let modelConfiguration = ModelConfiguration.privateVault(schema: schema)

        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    // A legacy blank password must never cause a fetch of the owner store.
    private let emptyContainer = try? ModelContainer(
        for: MediaItem.self, SecretNote.self, VaultFolder.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true))

    init() {
        FileStorageService.shared.removePreviousPDFSessions()
        MediaImportService.removePreviousImportSessions()
        ExportService.cleanupAbandonedExports()
        BackupStorage.cleanAbandonedFiles()
    }

    // MARK: - Scene

    var body: some Scene {
        WindowGroup {
            ZStack {
                // 根据认证状态显示不同界面
                Group {
                    if authViewModel.isAuthenticated
                        && guestModeManager.currentMode != .unauthenticated
                    {
                        // 已认证且模式不为未认证状态 - 显示主应用
                        if let container = guestModeManager.isOwnerMode ? sharedModelContainer :
                            (guestModeManager.profile == nil ? emptyContainer : GuestWorkspace.active?.container) {
                            ContentView()
                                .modelContainer(container)
                                .environmentObject(authViewModel)
                                .environmentObject(guestModeManager)
                                .id(authViewModel.presentationGeneration)
                        } else {
                            Color.clear.onAppear { authViewModel.logout() }
                        }
                    } else {
                        // 未认证 - 显示认证界面
                        let disguiseModeEnabled = UserDefaults.standard.bool(
                            forKey: AppConstants.UserDefaultsKeys.disguiseModeEnabled)

                        // 仅当伪装密码确实存在时才展示计算器，
                        // 否则用户会被锁死在没有解锁路径的计算器界面
                        if disguiseModeEnabled && KeychainService.shared.isDisguisePasswordSet() {
                            // 伪装模式启用 - 显示计算器界面
                            CalculatorView()
                                .environmentObject(authViewModel)
                                .environmentObject(guestModeManager)
                        } else if authViewModel.isPasswordSet {
                            // 已设置密码 - 显示登录界面
                            LoginView()
                                .environmentObject(authViewModel)
                                .environmentObject(guestModeManager)
                        } else {
                            // 未设置密码 - 显示设置密码界面
                            SetupPasswordView()
                                .environmentObject(authViewModel)
                                .environmentObject(guestModeManager)
                        }
                    }
                }
                .onAppear {
                    // 应用启动时检查密码状态
                    authViewModel.checkPasswordStatus()
                    print("🚀 零网络空间启动 - 离线加密私密空间")
                    print("📱 认证状态: \(authViewModel.isAuthenticated ? "已认证" : "未认证")")
                    print("🔐 密码状态: \(authViewModel.isPasswordSet ? "已设置" : "未设置")")
                }

                // 启动页
                if showLaunchScreen {
                    LaunchScreenView()
                        .transition(.opacity)
                        .zIndex(1)
                }

            }
            .modifier(IncomingBackupHandler(auth: authViewModel, guest: guestModeManager, library: sharedModelContainer))
            .background(PrivacySceneObserver(authentication: authViewModel))
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                FileStorageService.shared.removePreviousPDFSessions()
                MediaImportService.removePreviousImportSessions()
                ExportService.cleanupAbandonedExports()
                BackupStorage.cleanAbandonedFiles()
            }
            .task {
                // 显示启动页1.5秒
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                withAnimation(.easeOut(duration: 0.5)) {
                    showLaunchScreen = false
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active { AudioSessionController.shared.tick() }
            }
        }
    }

}
