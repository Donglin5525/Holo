//
//  AccountType.swift
//  Holo
//
//  账户类型枚举定义
//

import Foundation

/// 账户类型枚举
enum AccountType: String, CaseIterable {
    case cash = "cash"              // 现金
    case digital = "digital"        // 数字支付（微信/支付宝）
    case bank = "bank"              // 储蓄卡
    case card = "card"              // 储蓄卡/借记卡
    case creditCard = "creditCard"  // 信用卡
    case other = "other"            // 其他

    /// 显示名称
    var displayName: String {
        switch self {
        case .cash: return String(localized: "现金")
        case .digital: return String(localized: "数字钱包")
        case .bank: return String(localized: "储蓄卡")
        case .card: return String(localized: "借记卡")
        case .creditCard: return String(localized: "信用卡")
        case .other: return String(localized: "其他")
        }
    }

    /// SF Symbol 图标
    var icon: String {
        switch self {
        case .cash: return "dollarsign"
        case .digital: return "wallet.pass"
        case .bank: return "building.columns"
        case .card: return "creditcard"
        case .creditCard: return "creditcard.and.123"
        case .other: return "ellipsis.circle"
        }
    }

    /// 默认颜色 hex（纸本双模色）
    var defaultColor: String {
        switch self {
        case .cash: return HoloEntityPalette.moss.lightHex
        case .digital: return HoloEntityPalette.lake.lightHex
        case .bank: return HoloEntityPalette.inkBlue.lightHex
        case .card: return HoloEntityPalette.inkBlue.lightHex
        case .creditCard: return HoloEntityPalette.wheat.lightHex
        case .other: return HoloEntityPalette.warmStone.lightHex
        }
    }

    /// 历史默认颜色 hex（用于识别老用户未改过色的默认账户，平滑升级到新双模色，不碰用户手选色）
    var legacyDefaultColor: String {
        switch self {
        case .cash: return "#22C55E"
        case .digital: return "#1677FF"
        case .bank: return "#6366F1"
        case .card: return "#6366F1"
        case .creditCard: return "#F59E0B"
        case .other: return "#64748B"
        }
    }

    /// 判断给定 hex 是否仍为该账户类型的系统默认色（兼容新旧两代默认色）
    func isDefaultColor(_ hex: String) -> Bool {
        HoloEntityPalette.isDefaultColor(hex, defaultHex: defaultColor, legacyDefaultHex: legacyDefaultColor)
    }

    /// 在账户列表里的排序权重（数字越小越靠前）
    /// AccountListView 用这个排序，避免按 rawValue 字母序导致 creditCard 位置错乱
    var sortOrder: Int {
        switch self {
        case .cash: return 0
        case .digital: return 1
        case .bank: return 2
        case .card: return 3
        case .creditCard: return 4
        case .other: return 5
        }
    }

    /// 是否为信用卡类型（有账单周期、额度等专属属性）
    var isCreditCard: Bool {
        self == .creditCard
    }
}
