//
//  PurchaseManager.swift
//  ZeroNet-Space
//
//  内购管理器
//  使用StoreKit 2处理应用内购买
//

import Foundation
import StoreKit

/// 内购产品ID
enum PurchaseProduct: String, CaseIterable {
    // ⚠️ 必须与 App Store Connect 中的产品 ID 完全一致（下划线，不是连字符），
    // 并与 Products.storekit 保持同步。注意区分：Bundle ID / Keychain service
    // 用的是连字符版 com.zeronetspace.unlimited-imports，二者不同属正常
    case unlimitedImport = "com.zeronetspace.unlimited_imports"

    var displayName: String {
        switch self {
        case .unlimitedImport:
            return String(localized: "iap.unlimitedImport.name")
        }
    }

    var description: String {
        switch self {
        case .unlimitedImport:
            return String(localized: "iap.unlimitedImport.description")
        }
    }
}

/// 内购管理器
@MainActor
class PurchaseManager: ObservableObject {

    // MARK: - Singleton

    static let shared = PurchaseManager()

    // MARK: - Published Properties

    /// 是否正在加载
    @Published var isLoading = false

    /// 购买错误信息
    @Published var purchaseError: String?

    /// A pending request is not an entitlement. Suppress another tap in this presentation.
    @Published private(set) var awaitingApproval = false

    /// 可用的产品
    @Published private(set) var products: [Product] = []

    /// 是否已解锁无限导入
    @Published private(set) var hasUnlockedUnlimited = false

    /// 购买状态监听任务
    private var updateListenerTask: Task<Void, Error>?

    /// 是否已初始化 StoreKit（用于延迟加载，避免触发网络权限）
    private var isStoreKitInitialized = false

    // MARK: - Initialization

    private init() {
        // 🔴 重要：不在 init 中初始化 StoreKit，避免触发网络权限请求
        // StoreKit 会在首次调用 loadProducts() 或 purchase() 时才初始化

        hasUnlockedUnlimited = AppSettings.shared.isVIP
        // 🎭 检查演示模式
        if AppConstants.isDemoModeEnabled {
            hasUnlockedUnlimited = true
        }
    }

    deinit {
        updateListenerTask?.cancel()
    }

    // MARK: - Lazy Initialization

    /// 延迟初始化 StoreKit（仅在首次需要时调用）
    private func initializeStoreKitIfNeeded() {
        guard !isStoreKitInitialized else { return }

        isStoreKitInitialized = true

        // 启动购买状态监听
        updateListenerTask = listenForTransactions()

    }

    // MARK: - Public Methods

    /// 加载产品信息
    func loadProducts() async {
        guard !isLoading else { return }
        initializeStoreKitIfNeeded()
        isLoading = true
        awaitingApproval = false
        purchaseError = nil
        defer { isLoading = false }

        products = []
        do {
            products = try await Product.products(for: PurchaseProduct.allCases.map(\.rawValue))
            if products.isEmpty { purchaseError = String(localized: "iap.error.loadFailed") }
        } catch {
            purchaseError = String(localized: "iap.error.loadFailed")
        }
        guard !Task.isCancelled else { products = []; return }
        await refreshEntitlements(afterSync: false)
    }

    /// 购买产品
    func purchase() async -> Bool {
        guard !isLoading, !awaitingApproval else { return false }
        // 🔴 延迟初始化：仅在用户主动购买时才初始化 StoreKit
        initializeStoreKitIfNeeded()

        // 如果产品尚未加载（例如从未打开过设置页），先加载再购买，
        // 否则 purchase() 会因找不到产品而直接失败
        if products.isEmpty {
            await loadProducts()
        }

        guard
            let product = products.first(where: {
                $0.id == PurchaseProduct.unlimitedImport.rawValue
            })
        else {
            purchaseError = String(localized: "iap.error.productNotFound")
            return false
        }

        isLoading = true
        purchaseError = nil

        do {
            let result = try await product.purchase()

            switch result {
            case .success(let verification):
                // 验证交易
                let transaction = try checkVerified(verification)

                guard transaction.productID == PurchaseProduct.unlimitedImport.rawValue else {
                    throw PurchaseError.productNotFound
                }
                apply(transaction.revocationDate == nil)

                // 完成交易
                await transaction.finish()

                isLoading = false
                return hasUnlockedUnlimited

            case .userCancelled:
                purchaseError = String(localized: "iap.error.cancelled")
                isLoading = false
                return false

            case .pending:
                awaitingApproval = true
                purchaseError = String(localized: "iap.error.pending")
                isLoading = false
                return false

            @unknown default:
                purchaseError = String(localized: "iap.error.unknown")
                isLoading = false
                return false
            }

        } catch {
            // Check if it's a network-related error
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain {
                // Network error from StoreKit
                purchaseError = String(localized: "network.iap.alert.message")
            } else {
                // Other purchase errors
                purchaseError = String(localized: "iap.error.purchaseFailed")
            }

            isLoading = false
            return false
        }
    }

    /// 恢复购买
    func restorePurchases() async {
        guard !isLoading else { return }
        // 🔴 延迟初始化：仅在用户主动恢复购买时才初始化 StoreKit
        initializeStoreKitIfNeeded()

        isLoading = true
        purchaseError = nil

        do {
            try await AppStore.sync()
            await refreshEntitlements(afterSync: true)
            guard purchaseError == nil, !Task.isCancelled else { isLoading = false; return }

            if !hasUnlockedUnlimited {
                purchaseError = String(localized: "iap.error.noPurchaseToRestore")
            }
        } catch {
            purchaseError = String(localized: "iap.error.restoreFailed")
        }

        isLoading = false
    }

    var localizedPrice: String? {
        products.first { $0.id == PurchaseProduct.unlimitedImport.rawValue }?.displayPrice
    }

    // MARK: - Private Methods

    /// 监听交易更新
    private func listenForTransactions() -> Task<Void, Error> {
        return Task.detached {
            // 监听交易更新
            for await result in Transaction.updates {
                do {
                    let transaction = try self.checkVerified(result)

                    guard transaction.productID == PurchaseProduct.unlimitedImport.rawValue else { continue }
                    await self.apply(transaction.revocationDate == nil)

                    // 完成交易
                    await transaction.finish()
                } catch {
                    NSLog("Unable to verify transaction (%d)", (error as NSError).code)
                }
            }
        }
    }

    // Ignore an older enumeration when a verified transaction has since arrived.
    private var entitlementRevision = 0

    private func apply(_ unlocked: Bool) {
        guard !AppConstants.isDemoModeEnabled else { return }
        if unlocked { awaitingApproval = false }
        entitlementRevision += 1
        hasUnlockedUnlimited = unlocked
        AppSettings.shared.isVIP = unlocked
    }

    private func refreshEntitlements(afterSync: Bool) async {
        guard !AppConstants.isDemoModeEnabled else { return }
        let revision = entitlementRevision
        var verified: Bool?
        var uncertain = false
        for await result in Transaction.currentEntitlements {
            switch result {
            case .verified(let transaction):
                if transaction.productID == PurchaseProduct.unlimitedImport.rawValue {
                    verified = transaction.revocationDate == nil
                }
            case .unverified:
                uncertain = true
            }
        }
        guard !Task.isCancelled, revision == entitlementRevision else { return }
        if let decision = Self.entitlementChange(verified: verified, uncertain: uncertain, afterSync: afterSync) {
            apply(decision)
        } else if uncertain {
            purchaseError = String(localized: "iap.error.verification")
        }
    }

    /// An empty passive lookup is not proof of a refund. Only a successful user sync
    /// or an explicit verified revocation may remove an existing lifetime entitlement.
    static func entitlementChange(verified: Bool?, uncertain: Bool, afterSync: Bool) -> Bool? {
        if let verified { return verified }
        return afterSync && !uncertain ? false : nil
    }

    /// 验证交易
    private nonisolated func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            // 未通过StoreKit验证
            throw PurchaseError.failedVerification
        case .verified(let safe):
            // 通过验证,返回安全的数据
            return safe
        }
    }
}

// MARK: - Purchase Error

enum PurchaseError: LocalizedError {
    case failedVerification
    case productNotFound

    var errorDescription: String? {
        switch self {
        case .failedVerification:
            return String(localized: "iap.error.verification")
        case .productNotFound:
            return String(localized: "iap.error.productNotFound")
        }
    }
}
