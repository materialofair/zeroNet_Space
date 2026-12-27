//
//  AuthenticationMode.swift
//  ZeroNet_Space
//
//  Created by Claude on 2025-01-17.
//

import Foundation

/// 用户认证模式
enum AuthenticationMode {
    /// 主人模式 - 完整访问权限
    case owner

    /// 访客模式 - 独立空间，旧访客密码保持空白
    case guest

    /// 未认证状态 - 默认状态，需要登录
    case unauthenticated
}
