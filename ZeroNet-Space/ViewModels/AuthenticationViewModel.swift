//
//  AuthenticationViewModel.swift
//  ZeroNet-Space
//
//  认证逻辑视图模型
//  管理登录、设置密码、认证状态
//

internal import Combine
import Foundation
import SwiftUI

/// 认证视图模型
@MainActor
final class AuthenticationViewModel: ObservableObject {

    // MARK: - Published Properties

    /// 是否已认证
    @Published var isAuthenticated: Bool = false
    private(set) var presentationGeneration = UUID()
    private var sessionProfileID: UUID?

    func canPresentSensitiveResult(_ generation: UUID) -> Bool {
        isAuthenticated && generation == presentationGeneration
            && GuestModeManager.shared.hasLibraryAccess
            && sessionProfileID == GuestModeManager.shared.profile?.id
    }

    /// 是否已设置密码
    @Published var isPasswordSet: Bool = false

    /// 当前输入的密码
    @Published var password: String = ""

    /// 确认密码（设置时使用）
    @Published var confirmPassword: String = ""

    /// 错误消息
    @Published var errorMessage: String?

    /// 是否正在处理
    @Published var isProcessing: Bool = false

    /// 是否显示密码
    @Published var showPassword: Bool = false

    /// 加密用密码（引用语义容器，置换/登出时就地清零）
    @Published private(set) var sessionPasswordData: SecureBytes? {
        willSet {
            // 零化旧密码内存
            sessionPasswordData?.wipe()
        }
    }

    /// 当前登录密码（用户本次输入，用于显示/修改配置）
    @Published private(set) var sessionLoginPassword: String?

    /// 获取会话密码（String格式，仅在需要时转换）
    var sessionPassword: String? {
        sessionPasswordData?.string
    }

    /// 登录失败次数
    @Published private(set) var failedAttempts: Int = 0

    /// 锁定截止时间
    @Published private(set) var lockoutUntil: Date?

    private let keychainService = KeychainService.shared
    private var biometricRequest: UUID?

    var offersBiometricUnlock: Bool {
        isPasswordSet && !isAuthenticated && keychainService.biometry.enabled && !keychainService.biometry.disguised
    }

    func unlockWithBiometrics() {
        guard offersBiometricUnlock, !isProcessing else { return }
        clearFields()
        showPassword = false
        let generation = presentationGeneration
        let request = UUID()
        biometricRequest = request
        isProcessing = true
        Task { @MainActor in
            guard biometricRequest == request else { return }
            defer {
                if biometricRequest == request { biometricRequest = nil; isProcessing = false }
            }
            do {
                let key = try await keychainService.biometry.unlock(keychain: keychainService)
                guard biometricRequest == request, presentationGeneration == generation, offersBiometricUnlock,
                      UIApplication.shared.applicationState != .background else { return }
                GuestWorkspace.close()
                GuestModeManager.shared.startOwnerSession(key: key)
                GuestWorkspace.cleanRetiredSpaces()
                sessionProfileID = nil
                sessionPasswordData = SecureBytes(key)
                sessionLoginPassword = nil
                isAuthenticated = true
            } catch {
                guard biometricRequest == request, presentationGeneration == generation else { return }
                if error is GuestCredentials.LoginFailure { reportFailure(error) }
                else { errorMessage = String(localized: "bio.failed") }
            }
        }
    }

    func cancelBiometricRequest() {
        keychainService.biometry.cancel()
        if biometricRequest != nil {
            biometricRequest = nil
            isProcessing = false
        }
    }

    init() {
        detectAndClearOrphanedKeychain()
        checkPasswordStatus()
    }

    // MARK: - Public Methods

    /// 检测并清理孤立的Keychain数据（卸载重装场景）
    private func detectAndClearOrphanedKeychain() {
        let defaults = UserDefaults.standard
        let isAppInitialized = defaults.bool(forKey: AppConstants.UserDefaultsKeys.appInitialized)
        let hasKeychainPassword = keychainService.isPasswordSet()

        // 如果应用未初始化但Keychain有密码 → 说明是卸载重装 → 清空Keychain
        if !isAppInitialized && hasKeychainPassword {
            print("🔄 检测到卸载重装，清空旧的Keychain数据")
            keychainService.clearAllKeychainData()
        }

        // 如果是全新安装，设置初始化标记
        if !isAppInitialized {
            defaults.set(true, forKey: AppConstants.UserDefaultsKeys.appInitialized)
            print("✅ 应用初始化标记已设置")
        }
    }

    /// 检查密码设置状态
    func checkPasswordStatus() {
        isPasswordSet = keychainService.isPasswordSet()
        print("📱 密码状态检查: \(isPasswordSet ? "已设置" : "未设置")")
    }

    /// 设置密码（首次）
    func setupPassword() {
        guard !isProcessing, !isAuthenticated, !isPasswordSet else { return }

        // 清除之前的错误
        errorMessage = nil

        // 验证密码
        let validation = KeychainService.validatePasswordStrength(password)
        guard validation.isValid else {
            errorMessage = validation.message
            return
        }

        // 检查密码匹配
        guard password == confirmPassword else {
            errorMessage = AppConstants.ErrorMessages.passwordMismatch
            return
        }

        isProcessing = true

        // 检查是否为演示密码
        let isDemoPassword = AppConstants.isDemoPassword(password)

        let generation = presentationGeneration
        Task {
            guard generation == presentationGeneration, !isAuthenticated else { return }
            do {
                let dataPassword = try keychainService.savePassword(password)
                GuestWorkspace.close()
                GuestModeManager.shared.startOwnerSession(key: dataPassword)
                sessionPasswordData = SecureBytes(dataPassword)
                sessionLoginPassword = password
                isPasswordSet = true
                isAuthenticated = true

                // 🎭 如果是演示密码，启用演示模式并解锁所有功能
                if isDemoPassword {
                    AppConstants.enableDemoMode()
                    AppSettings.shared.hasUnlockedUnlimited = true
                    print("🎭 检测到演示密码 - 已自动启用演示模式并解锁所有功能")
                }

                clearFields()

                print("✅ 密码设置成功，已自动登录")
            } catch {
                errorMessage = String(
                    format: String(localized: "auth.error.savePasswordFailed"),
                    error.localizedDescription)
                print("❌ 密码设置失败: \(error)")
            }

            isProcessing = false
        }
    }

    func login() {
        guard !isProcessing, !isAuthenticated else { return }
        guard !password.isEmpty else {
            errorMessage = AppConstants.ErrorMessages.passwordEmpty
            return
        }
        let input = password
        let generation = presentationGeneration
        isProcessing = true
        Task {
            guard generation == presentationGeneration, !isAuthenticated else { return }
            defer { isProcessing = false }
            _ = unlock(input)
        }
    }

    /// Calculator and normal login use the same resolver. A mode supplied by a
    /// notification is never sufficient to authorize a vault.
    func unlockFromCalculator(_ input: String) -> Bool {
        guard !isProcessing, !isAuthenticated else { return false }
        return unlock(input)
    }

    private func unlock(_ input: String) -> Bool {
        errorMessage = nil
        let guest = GuestModeManager.shared
        do {
            let login = try GuestCredentials.shared.authenticate(input)
            switch login {
            case .owner(let key):
                GuestWorkspace.close()
                guest.startOwnerSession(key: key)
                GuestWorkspace.cleanRetiredSpaces()
                sessionLoginPassword = input
                sessionPasswordData = SecureBytes(key)
                if AppConstants.isDemoPassword(input) {
                    AppConstants.enableDemoMode()
                    AppSettings.shared.hasUnlockedUnlimited = true
                }
            case .guest(let profile, let key):
                try GuestWorkspace.open(profile)
                guest.startGuestSession(profile)
                sessionPasswordData = SecureBytes(key)
            case .legacyGuest:
                GuestWorkspace.close()
                guest.setAuthenticationMode(.guest)
            }
            sessionProfileID = guest.profile?.id
            failedAttempts = 0
            lockoutUntil = nil
            clearFields()
            isAuthenticated = true
            return true
        } catch {
            GuestWorkspace.close()
            guest.reset()
            password = ""
            reportFailure(error)
            return false
        }
    }

    private func reportFailure(_ error: Error) {
        if let failure = error as? GuestCredentials.LoginFailure {
            failedAttempts = failure.count
            lockoutUntil = failure.until
            errorMessage = failure.errorDescription
        } else {
            errorMessage = String(localized: "auth.error.loadKeyFailed")
        }
    }

    /// 登出
    func logout() {
        cancelBiometricRequest()
        presentationGeneration = UUID()
        isProcessing = false
        ExportService.shared.cancelCurrentExport()
        NotificationCenter.default.post(name: .vaultWillLock, object: self)
        isAuthenticated = false

        // 🔒 安全清理密码内存（willSet 中就地清零）
        sessionPasswordData = nil
        sessionLoginPassword = nil

        // 清空解密图片缓存，确保明文像素不跨会话残留
        MediaLoaderService.shared.clearCache()
        ThumbnailImageLoader.shared.clearAll()

        sessionProfileID = nil
        GuestModeManager.shared.reset()
        GuestWorkspace.close()

        clearFields()
        print("👋 用户已登出，密码内存已安全清理")
    }

    /// 切换密码可见性
    func togglePasswordVisibility() {
        showPassword.toggle()
    }

    /// 清除输入字段
    func clearFields() {
        password = ""
        confirmPassword = ""
        errorMessage = nil
    }

    /// 验证密码是否正确
    func verifyPassword(_ password: String) -> Bool {
        guard isAuthenticated, GuestModeManager.shared.isOwnerMode else { return false }
        do {
            guard case let .owner(key) = try GuestCredentials.shared.authenticate(password, ownerOnly: true),
                  GuestModeManager.shared.authenticatesOwnerKey(key) else { return false }
            sessionLoginPassword = password
            errorMessage = nil
            failedAttempts = 0
            lockoutUntil = nil
            return true
        } catch {
            reportFailure(error)
            return false
        }
    }

    /// 更新密码（重新加密后调用）
    func updatePassword(oldPassword: String, newPassword: String) throws {
        guard isAuthenticated, GuestModeManager.shared.isOwnerMode else {
            throw GuestCredentialError.unavailable
        }
        let dataPassword = try keychainService.changePassword(
            oldPassword: oldPassword,
            newPassword: newPassword
        )
        sessionPasswordData = SecureBytes(dataPassword)
        sessionLoginPassword = newPassword

        // 密码变更同样清空明文图片缓存，只保留新会话下的解密结果
        MediaLoaderService.shared.clearCache()
        ThumbnailImageLoader.shared.clearAll()
    }

    // MARK: - Computed Properties

    /// 设置密码按钮是否可用
    var isSetupButtonEnabled: Bool {
        !password.isEmpty && !confirmPassword.isEmpty && !isProcessing
    }

    /// 登录按钮是否可用
    var isLoginButtonEnabled: Bool {
        !password.isEmpty && !isProcessing
    }
}

// MARK: - Password Strength Indicator

extension AuthenticationViewModel {

    /// 密码强度等级
    enum PasswordStrength {
        case weak  // 弱
        case medium  // 中等
        case strong  // 强

        var color: Color {
            switch self {
            case .weak: return .red
            case .medium: return .orange
            case .strong: return .green
            }
        }

        var text: String {
            switch self {
            case .weak: return String(localized: "passwordStrength.weak")
            case .medium: return String(localized: "passwordStrength.medium")
            case .strong: return String(localized: "passwordStrength.strong")
            }
        }
    }

    /// 计算密码强度
    var passwordStrength: PasswordStrength {
        let length = password.count
        let hasNumbers = password.rangeOfCharacter(from: .decimalDigits) != nil
        let hasLetters = password.rangeOfCharacter(from: .letters) != nil
        let hasSpecialChars =
            password.rangeOfCharacter(
                from: CharacterSet(charactersIn: "!@#$%^&*()_+-=[]{}|;:',.<>?/")) != nil

        if length < 6 {
            return .weak
        } else if length >= 8 && ((hasNumbers && hasLetters) || hasSpecialChars) {
            return .strong
        } else {
            return .medium
        }
    }
}
