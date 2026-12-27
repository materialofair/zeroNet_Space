//
//  GuestModeManager.swift
//  ZeroNet_Space
//
//  Created by Claude on 2025-01-17.
//  访客模式管理器 - 管理认证模式和内容可见性
//

internal import Combine
import CryptoKit
import Foundation

@MainActor
final class GuestModeManager: ObservableObject {
    static let shared = GuestModeManager()
    private init() {}

    @Published private(set) var currentMode: AuthenticationMode = .unauthenticated
    private(set) var profile: GuestProfile?
    private var ownerProof: SHA256.Digest?

    func setAuthenticationMode(_ mode: AuthenticationMode) {
        profile = nil
        ownerProof = nil
        currentMode = mode
    }

    func startOwnerSession(key: String) {
        profile = nil
        ownerProof = SHA256.hash(data: Data(key.utf8))
        currentMode = .owner
    }

    func authenticatesOwnerKey(_ key: String) -> Bool {
        isOwnerMode && ownerProof == SHA256.hash(data: Data(key.utf8))
    }

    func startGuestSession(_ profile: GuestProfile) {
        ownerProof = nil
        self.profile = profile
        currentMode = .guest
    }

    var isGuestMode: Bool { currentMode == .guest }
    var isOwnerMode: Bool { currentMode == .owner }
    var hasLibraryAccess: Bool { isOwnerMode || (isGuestMode && profile?.enabled == true) }
    var shouldShowContent: Bool { hasLibraryAccess }
    var canImport: Bool { isOwnerMode || (hasLibraryAccess && profile?.allowImport == true) }
    var canShare: Bool { isOwnerMode || (hasLibraryAccess && profile?.allowShare == true) }

    func reset() {
        setAuthenticationMode(.unauthenticated)
    }
}
