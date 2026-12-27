//
//  SettingsView.swift
//  ZeroNet-Space
//
//  设置视图
//  应用配置、存储管理、安全设置
//

import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(\.vaultUsesSidebar) private var usesSidebar

    // MARK: - Environment

    @EnvironmentObject var authViewModel: AuthenticationViewModel
    @Environment(\.modelContext) private var modelContext
    @StateObject private var settings = AppSettings.shared
    @StateObject private var purchaseManager = PurchaseManager.shared

    // MARK: - State

    @EnvironmentObject private var guestModeManager: GuestModeManager
    @State private var showLogoutConfirmation = false
    @State private var showChangePasswordSheet = false
    @State private var showAboutSheet = false
    @State private var showGuestModeSetup = false
    @State private var showGuestModeDisableConfirmation = false
    @State private var storageInfo: StorageInfo?
    @State private var isLoadingStorage = false
    @State private var showClearCacheConfirmation = false
    @State private var quota: ImportQuota?
    @State private var showVIP = false
    @State private var exportScope: ExportSelection?
    @State private var exportUnavailable = false

    private struct ExportSelection: Identifiable {
        let id = UUID()
        let ids: Set<UUID>
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            List {
                if guestModeManager.isOwnerMode {
                    VaultProtectionLink()
                }
                if guestModeManager.hasLibraryAccess {
                    displaySection
                }
                if guestModeManager.isOwnerMode {
                    iapSection
                    storageSection
                }

                // 安全设置
                securitySection
                if guestModeManager.isOwnerMode {
                    ScreenPrivacySettings()
                }

                // 关于
                aboutSection
            }
            .toolbar(usesSidebar ? .hidden : .automatic, for: .tabBar)
            .navigationTitle(String(localized: "settings.title"))
            .vaultProtectionDestination()
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog(
            String(localized: "settings.logout.title"), isPresented: $showLogoutConfirmation
        ) {
            Button(AudioSessionController.shared.hasRecording ? String(localized: "spaces.discardLogout") :
                   String(localized: "settings.logout.confirm"), role: .destructive) {
                authViewModel.logout()
            }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: {
            Text(AudioSessionController.shared.hasRecording ? String(localized: "spaces.unsavedAudio") :
                 String(localized: "settings.logout.message"))
        }
        .sheet(isPresented: $showChangePasswordSheet) {
            ChangePasswordView()
                .environmentObject(authViewModel)
        }
        .sheet(isPresented: $showAboutSheet) {
            AboutView()
        }
        .sheet(isPresented: $showGuestModeSetup) {
            GuestModeSetupView {
                // 设置完成后启用访客模式
                settings.guestModeEnabled = true
            }
        }
        .confirmationDialog(
            String(localized: "guestMode.disable.title"),
            isPresented: $showGuestModeDisableConfirmation
        ) {
            Button(String(localized: "guestMode.disable.action"), role: .destructive) {
                disableGuestMode()
            }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "guestMode.disable.message"))
        }
        .confirmationDialog(
            String(localized: "settings.clearCache.title"), isPresented: $showClearCacheConfirmation
        ) {
            Button(String(localized: "settings.clearCache.confirm"), role: .destructive) {
                clearCache()
            }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: {
            if let cacheSize = storageInfo?.formattedCacheSize {
                Text(String(format: String(localized: "settings.clearCache.message"), cacheSize))
            }
        }
        .sheet(item: $exportScope) { scope in
            BatchExportView(visibleItemIDs: scope.ids)
        }
        .alert(String(localized: "export.failed"), isPresented: $exportUnavailable) {
            Button(String(localized: "common.ok"), role: .cancel) {}
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            exportScope = nil
            storageInfo = nil
            quota = nil
            showChangePasswordSheet = false
            showGuestModeSetup = false
            showGuestModeDisableConfirmation = false
            showClearCacheConfirmation = false
            showVIP = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultLibraryChanged)) { _ in
            guard guestModeManager.isOwnerMode else { return }
            quota = try? ImportQuota(in: modelContext)
            Task { await loadStorageInfo() }
        }
        .sheet(isPresented: $showVIP) {
            VIPPurchaseView(reason: .settings) {}
        }
        .task {
            if guestModeManager.isOwnerMode {
                quota = try? ImportQuota(in: modelContext)
                await purchaseManager.loadProducts()
                if guestModeManager.isOwnerMode { await loadStorageInfo() }
            }
        }
    }

    // MARK: - Display Section

    private var displaySection: some View {
        Section {
            // Grid columns stepper
            Stepper(
                String(format: String(localized: "settings.gridColumns"), settings.gridColumns),
                value: $settings.gridColumns,
                in: AppConstants.gridColumnsRange
            )

            // Sort order picker
            Picker(String(localized: "settings.sortBy"), selection: $settings.sortOrder) {
                ForEach(MediaItem.SortOrder.allCases) { order in
                    Text(order.displayName).tag(order)
                }
            }

            if guestModeManager.isOwnerMode {
                NavigationLink {
                    AppIconSettingsView()
                } label: {
                    Label(String(localized: "appicon.title"), systemImage: "app.badge")
                }
                .accessibilityIdentifier("settings.appIcon")
            }

        } header: {
            Label(String(localized: "settings.display"), systemImage: "rectangle.grid.3x2")
        } footer: {
            Text(String(localized: "settings.display.footer"))
        }
    }

    // MARK: - IAP Section

    private var iapSection: some View {
        Section {
            if settings.isVIP {
                Label(String(localized: "vip.title"), systemImage: "checkmark.seal.fill")
                    .font(.headline).foregroundStyle(Color.vaultAccent)
            } else {
                if let quota {
                    LabeledContent(String(localized: "import.stored"),
                                   value: "\(quota.used) / \(AppConstants.freeImportLimit)")
                        .monospacedDigit().accessibilityIdentifier("settings.inventory")
                    if quota.inTrash > 0 {
                        Text(String(format: String(localized: "trash.quota"), quota.inTrash))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Button(String(localized: "import.countRetry")) {
                        quota = try? ImportQuota(in: modelContext)
                    }
                }
                Button {
                    showVIP = true
                } label: {
                    HStack {
                        Label(String(localized: "vip.title"), systemImage: "checkmark.seal")
                            .font(.headline)
                        Spacer()
                        if let price = purchaseManager.localizedPrice {
                            Text(price).font(.subheadline.weight(.medium))
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 5)
                }
                .accessibilityIdentifier("settings.vip")
            }
            Label(String(localized: "iap.vipFolders"), systemImage: "folder")
                .accessibilityIdentifier("settings.vipFolders")
            Label(String(localized: "vip.extras"), systemImage: "doc.richtext")
            if !settings.isVIP {
                Button(String(localized: "iap.restorePurchases")) {
                    guard guestModeManager.isOwnerMode, authViewModel.isAuthenticated else { return }
                    Task { await purchaseManager.restorePurchases() }
                }
                .disabled(purchaseManager.isLoading)
            }
        } header: {
            Text("SealedPocket")
        } footer: {
            if !settings.isVIP {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "vip.restoreHint"))
                    if let error = purchaseManager.purchaseError {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
        }
        .tint(.vaultAccent)
    }

    // MARK: - Storage Section

    private var storageSection: some View {
        Section {
            // 存储空间使用
            HStack {
                Label(String(localized: "settings.storage.used"), systemImage: "internaldrive")
                Spacer()
                if isLoadingStorage {
                    ProgressView()
                        .scaleEffect(0.8)
                } else if let info = storageInfo {
                    Text(info.formattedTotalUsed)
                        .foregroundColor(.secondary)
                } else {
                    Text(String(localized: "settings.calculating"))
                        .foregroundColor(.secondary)
                }
            }

            // 设备可用空间
            if let info = storageInfo {
                HStack {
                    Label(
                        String(localized: "settings.storage.available"),
                        systemImage: "externaldrive")
                    Spacer()
                    Text(info.formattedAvailableSpace)
                        .foregroundColor(.secondary)
                }
            }

            // The old all-library selector is now an explicit, initially empty choice.
            Button {
                guard guestModeManager.isOwnerMode, authViewModel.isAuthenticated else { return }
                do {
                    let items = try modelContext.fetch(FetchDescriptor<MediaItem>())
                    exportScope = ExportSelection(ids: Set(items.map(\.id)))
                } catch {
                    exportUnavailable = true
                }
            } label: {
                Label(String(localized: "export.allLibraries"), systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("settings.exportAll")

            // 清理缓存
            Button {
                showClearCacheConfirmation = true
            } label: {
                HStack {
                    Label(String(localized: "settings.clearCache.title"), systemImage: "trash")
                    Spacer()
                    if let info = storageInfo {
                        Text(info.formattedCacheSize)
                            .foregroundColor(.secondary)
                    } else {
                        Text("0 MB")
                            .foregroundColor(.secondary)
                    }
                }
            }

        } header: {
            Label(String(localized: "settings.storage.title"), systemImage: "externaldrive")
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                Text(String(localized: "export.plainCopies"))
                Text(String(localized: "settings.storage.footer"))
            }
        }
    }

    // MARK: - Security Section

    private var securitySection: some View {
        Section {
            if guestModeManager.isOwnerMode {
                NavigationLink {
                    GuestSpacesView()
                } label: {
                    Label(String(localized: "spaces.title"), systemImage: "person.3.fill")
                }
                .accessibilityIdentifier("spaces.open")

                NavigationLink {
                    BiometricSettingsView()
                } label: {
                    Label(String(localized: "bio.title"), systemImage: "person.badge.key")
                }
                .accessibilityIdentifier("bio.open")

                // 计算器登录模式
                NavigationLink {
                    if authViewModel.sessionLoginPassword == nil {
                        GuestOwnerGate(hint: String(localized: "protection.verify")) { _ in DisguiseSettingsView() }
                    } else {
                        DisguiseSettingsView()
                    }
                } label: {
                    Label(String(localized: "settings.calculatorLogin"), systemImage: "function")
                }

                // 访客模式（仅在主人模式且已购买时显示）
                if settings.isVIP {
                    guestModeRow
                } else if KeychainService.shared.isGuestPasswordSet() {
                    Button {
                        showGuestModeDisableConfirmation = true
                    } label: {
                        Label(String(localized: "guestMode.disable.title"), systemImage: "person.badge.minus")
                    }
                }

                // 离开后自动锁定
                Picker(selection: $settings.autoLockTimeout) {
                    ForEach(AutoLockTimeout.allCases) { option in
                        Text(option.title).tag(option)
                    }
                } label: {
                    Label(String(localized: "settings.autoLock.title"), systemImage: "lock.rotation")
                }

                // 修改密码
                Button {
                    showChangePasswordSheet = true
                } label: {
                    Label(String(localized: "settings.changePassword"), systemImage: "key.fill")
                        .foregroundColor(.primary)
                }

            }

            // 退出登录
            Button {
                showLogoutConfirmation = true
            } label: {
                Label(
                    String(localized: "settings.logout.title"),
                    systemImage: "rectangle.portrait.and.arrow.right"
                )
                .foregroundColor(.red)
            }

        } header: {
            Label(String(localized: "settings.security"), systemImage: "lock.shield")
        }
    }

    // MARK: - About Section

    private var aboutSection: some View {
        Section {
            // 应用版本
            HStack {
                Label(String(localized: "settings.version"), systemImage: "info.circle")
                Spacer()
                Text(AppConstants.appVersion)
                    .foregroundColor(.secondary)
            }

            // 关于应用
            Button {
                showAboutSheet = true
            } label: {
                Label(String(localized: "settings.about.app"), systemImage: "app.badge")
                    .foregroundColor(.primary)
            }

            // 隐私与权限
            NavigationLink {
                NetworkVerificationView()
            } label: {
                Label(String(localized: "privacy.title"), systemImage: "network.slash")
            }

            PrivacyPolicyLink()
        } header: {
            Label(String(localized: "settings.about.title"), systemImage: "questionmark.circle")
        }
    }

    // MARK: - Methods

    private func loadStorageInfo() async {
        let generation = authViewModel.presentationGeneration
        guard guestModeManager.isOwnerMode, authViewModel.canPresentSensitiveResult(generation) else { return }
        isLoadingStorage = true
        defer { isLoadingStorage = false }

        let info = await StorageService.shared.getStorageInfo(modelContext: modelContext)
        guard guestModeManager.isOwnerMode, authViewModel.canPresentSensitiveResult(generation) else { return }
        storageInfo = info
    }

    private func clearCache() {
        let generation = authViewModel.presentationGeneration
        Task {
            guard guestModeManager.isOwnerMode, authViewModel.canPresentSensitiveResult(generation) else { return }
            do {
                _ = try StorageService.shared.clearCache()

                // 重新加载存储信息
                await loadStorageInfo()
            } catch {
                NSLog("Could not clear cache (%d)", (error as NSError).code)
            }
        }
    }

    // MARK: - Guest Mode

    private var guestModeRow: some View {
        VStack(spacing: 0) {
            HStack {
                Label(String(localized: "guestMode.title"), systemImage: "person.2.fill")

                Spacer()

                if KeychainService.shared.isGuestPasswordSet() {
                    // 已设置访客密码 - 显示开关
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { settings.guestModeEnabled },
                            set: { newValue in
                                if newValue {
                                    settings.guestModeEnabled = true
                                } else {
                                    showGuestModeDisableConfirmation = true
                                }
                            }
                        ))
                } else {
                    // 未设置访客密码 - 显示设置按钮
                    Button {
                        showGuestModeSetup = true
                    } label: {
                        Text(String(localized: "guestMode.setup.action"))
                            .foregroundColor(.blue)
                    }
                }
            }

            // 如果已设置访客密码，显示修改按钮
            if KeychainService.shared.isGuestPasswordSet() {
                HStack {
                    Spacer()
                    Button {
                        showGuestModeSetup = true
                    } label: {
                        Text(String(localized: "guestMode.changePassword"))
                            .font(.caption)
                            .foregroundColor(.blue)
                    }
                }
                .padding(.top, 4)
            }
            Text(String(localized: "spaces.legacy"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        }
    }

    private func disableGuestMode() {
        let generation = authViewModel.presentationGeneration
        Task {
            guard guestModeManager.isOwnerMode, authViewModel.canPresentSensitiveResult(generation) else { return }
            do {
                try KeychainService.shared.deleteGuestPassword()
                settings.guestModeEnabled = false
            } catch {
                NSLog("Could not update access settings (%d)", (error as NSError).code)
            }
        }
    }
}

// MARK: - Change Password View

struct ChangePasswordView: View {
    @EnvironmentObject var authViewModel: AuthenticationViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var errorMessage: String?
    @State private var isChanging = false

    private var isCalculatorLoginEnabled: Bool {
        UserDefaults.standard.bool(forKey: AppConstants.UserDefaultsKeys.disguiseModeEnabled)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(
                        String(localized: "settings.changePassword.current"), text: $currentPassword
                    )
                    SecureField(
                        String(localized: "settings.changePassword.new"), text: $newPassword
                    )
                    .keyboardType(isCalculatorLoginEnabled ? .decimalPad : .default)
                    SecureField(
                        String(localized: "settings.changePassword.confirm"), text: $confirmPassword
                    )
                    .keyboardType(isCalculatorLoginEnabled ? .decimalPad : .default)
                } header: {
                    Text(String(localized: "settings.changePassword"))
                } footer: {
                    if let error = errorMessage {
                        Text(error)
                            .foregroundColor(.red)
                    } else if isCalculatorLoginEnabled {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "settings.passwordRequirement"))
                            Text(String(localized: "settings.changePassword.calculatorLoginHint"))
                                .foregroundColor(.orange)
                                .fontWeight(.medium)
                        }
                    } else {
                        Text(String(localized: "settings.passwordRequirement"))
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                            Text(String(localized: "settings.importantReminder"))
                                .fontWeight(.semibold)
                        }

                        Text(String(localized: "settings.changePassword.warning"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Section {
                    Button {
                        changePassword()
                    } label: {
                        if isChanging {
                            HStack {
                                ProgressView()
                                    .progressViewStyle(.circular)
                                    .scaleEffect(0.8)
                                Text(String(localized: "settings.changingPassword"))
                                    .foregroundColor(.secondary)
                            }
                        } else {
                            Text(String(localized: "settings.confirmChange"))
                        }
                    }
                    .disabled(!isValid || isChanging)
                }
            }
            .navigationTitle(String(localized: "settings.changePassword.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(String(localized: "common.cancel")) {
                        dismiss()
                    }
                    .disabled(isChanging)
                }
            }
        }
    }

    private var isValid: Bool {
        !currentPassword.isEmpty && !newPassword.isEmpty && newPassword == confirmPassword
            && newPassword.count >= 6
    }

    private func changePassword() {
        errorMessage = nil

        // 验证当前密码
        guard authViewModel.verifyPassword(currentPassword) else {
            errorMessage = String(localized: "settings.changePassword.error.invalidCurrent")
            return
        }

        // 🎭 检查计算器登录模式限制
        let calculatorLoginEnabled = UserDefaults.standard.bool(
            forKey: AppConstants.UserDefaultsKeys.disguiseModeEnabled
        )
        if calculatorLoginEnabled {
            // 验证新密码是否符合计算器登录模式要求（仅数字和小数点）
            let allowedCharacters = CharacterSet(charactersIn: "0123456789.")
            let passwordCharacters = CharacterSet(charactersIn: newPassword)
            if !passwordCharacters.isSubset(of: allowedCharacters) {
                errorMessage = String(
                    localized: "settings.changePassword.error.calculatorLoginRestriction")
                return
            }
        }

        // 开始修改密码
        isChanging = true

        Task {
            do {
                try authViewModel.updatePassword(
                    oldPassword: currentPassword,
                    newPassword: newPassword
                )

                await MainActor.run {
                    isChanging = false
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isChanging = false
                    errorMessage = String(
                        format: String(localized: "settings.changePassword.error.generic"),
                        error.localizedDescription
                    )
                }
            }
        }
    }
}

// MARK: - About View

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // 应用图标
                    Image("AppIconDisplay")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 120, height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 26.4, style: .continuous))
                        .shadow(color: .black.opacity(0.2), radius: 15, y: 8)
                        .padding(.top, 40)

                    // 应用名称
                    VStack(spacing: 8) {
                        Text(String(localized: "settings.appName"))
                            .font(.largeTitle)
                            .fontWeight(.bold)

                        Text("SealedPocket")
                            .font(.title3)
                            .foregroundColor(.secondary)

                        Text("\(String(localized: "settings.version")) \(AppConstants.appVersion)")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .padding(.top, 4)
                    }

                    // 核心Slogan
                    VStack(spacing: 8) {
                        Text(String(localized: "privacy.local"))
                            .font(.headline)
                            .foregroundColor(.blue)

                        Text(String(localized: "settings.subtitle"))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 8)

                    // Feature introduction
                    VStack(alignment: .leading, spacing: 16) {
                        FeatureRow(
                            icon: "network.slash",
                            title: String(localized: "settings.feature.offline.title"),
                            description: String(localized: "privacy.offline")
                        )

                        FeatureRow(
                            icon: "lock.shield.fill",
                            title: String(localized: "settings.feature.encryption.title"),
                            description: String(localized: "privacy.files")
                        )

                        FeatureRow(
                            icon: "person.badge.shield.checkmark.fill",
                            title: String(localized: "settings.feature.noAccount.title"),
                            description: String(localized: "settings.feature.noAccount.desc")
                        )

                        FeatureRow(
                            icon: "app.badge.checkmark.fill",
                            title: String(localized: "settings.feature.onePurchase.title"),
                            description: String(localized: "settings.feature.onePurchase.desc")
                        )
                    }
                    .padding()
                    .background(Color(.systemGroupedBackground))
                    .cornerRadius(16)
                    .padding(.horizontal)

                    // GitHub 仓库链接
                    Button(action: {
                        if let url = URL(string: AppConstants.githubRepositoryURL) {
                            UIApplication.shared.open(url)
                        }
                    }) {
                        HStack(spacing: 12) {
                            Image(systemName: "chevron.left.forwardslash.chevron.right")
                                .font(.title2)
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [.blue, .purple],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )

                            VStack(alignment: .leading, spacing: 4) {
                                Text(String(localized: "settings.github.title"))
                                    .font(.headline)
                                    .foregroundColor(.primary)

                                Text(String(localized: "settings.github.description"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Image(systemName: "arrow.up.right.square")
                                .foregroundColor(.secondary)
                        }
                        .padding()
                        .background(Color(.systemGroupedBackground))
                        .cornerRadius(12)
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)

                    // 版权信息
                    Text(String(localized: "settings.copyright"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 20)
                }
                .padding(.bottom, 40)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(String(localized: "settings.done")) {
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Feature Row

struct FeatureRow: View {
    let icon: String
    let title: String
    let description: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(
                    LinearGradient(
                        colors: [.blue, .purple],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)

                Text(description)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Preview

#Preview {
    SettingsView()
        .environmentObject(AuthenticationViewModel())
}
