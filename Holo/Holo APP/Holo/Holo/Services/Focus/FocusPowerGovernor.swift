//
//  FocusPowerGovernor.swift
//  Holo
//
//  专注画面的电量调度（纯逻辑，可测）：按电量、温度、低电量模式、减少动态效果与「用户是否还在关注」
//  决定动画帧率。原则：用户在关注时给最好的效果，一旦不关注就开始节省功耗。
//  规格见 docs/design/2026-12-06-专注意向动效-原型.html 电量管理表。
//

import Foundation

/// 设备热状态（与 ProcessInfo.ThermalState 对应，独立出来以便测试）
nonisolated enum FocusThermalLevel: Int, Comparable, Sendable {
    case nominal, fair, serious, critical
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// 一次决策需要的全部外部条件
nonisolated struct FocusPowerContext: Equatable, Sendable {
    var lowPowerMode = false
    var thermal: FocusThermalLevel = .nominal
    /// 0...1；nil = 未知（Mac、模拟器），按电量充足处理
    var batteryLevel: Double?
    var isCharging = false
    var reduceMotion = false
    /// 距离用户上次触碰屏幕的秒数
    var secondsSinceInteraction: TimeInterval = 0
}

nonisolated enum FocusPowerGovernor {
    /// 超过这个时长没碰屏幕即视为「不再关注」，进入闲置档
    static let sessionIdleAfter: TimeInterval = 30
    static let previewIdleAfter: TimeInterval = 20

    /// 专注中大画面的目标帧率；0 = 静态（只随进度每秒更新一次）
    static func sessionFPS(_ c: FocusPowerContext) -> Int {
        if c.reduceMotion || c.thermal == .critical { return 0 }
        let idle = c.secondsSinceInteraction > sessionIdleAfter
        var fps: Int
        if c.lowPowerMode {
            fps = idle ? 12 : 15
        } else {
            switch tier(c) {
            case .high: fps = idle ? 30 : 60
            case .mid: fps = idle ? 20 : 30
            case .low: fps = idle ? 15 : 20
            }
        }
        if c.thermal == .fair { fps = max(12, fps / 2) }
        if c.thermal == .serious { fps = min(fps, 15) }
        return fps
    }

    /// 开始页、弹层里小预览的目标帧率；0 = 静态
    static func previewFPS(_ c: FocusPowerContext) -> Int {
        if c.reduceMotion || c.lowPowerMode || c.thermal == .critical { return 0 }
        if c.secondsSinceInteraction > previewIdleAfter { return 8 }
        var active = c
        active.secondsSinceInteraction = 0
        return min(24, sessionFPS(active))
    }

    /// 帧率越低，画面里的粒子、层数越少（省 CPU）：1 = 完整，0.5 = 减半
    static func detail(forFPS fps: Int) -> Double {
        switch fps {
        case 40...: return 1
        case 24...: return 0.85
        case 16...: return 0.7
        default: return 0.5
        }
    }

    private enum BatteryTier { case high, mid, low }

    private static func tier(_ c: FocusPowerContext) -> BatteryTier {
        if c.isCharging { return .high }
        guard let level = c.batteryLevel else { return .high }
        if level > 0.5 { return .high }
        if level >= 0.2 { return .mid }
        return .low
    }
}
