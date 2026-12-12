//
//  AppLockSettings+Paper.swift
//  Holo
//
//  应用锁页下划线分段用的紧凑档位短名（立即 / 1 分钟 / 5 分钟）。
//

import Foundation

extension AppLockSettings.GraceStyle {
    var shortName: String {
        switch self {
        case .immediate: return String(localized: "立即")
        case .oneMinute: return String(localized: "1 分钟")
        case .fiveMinutes: return String(localized: "5 分钟")
        }
    }
}
