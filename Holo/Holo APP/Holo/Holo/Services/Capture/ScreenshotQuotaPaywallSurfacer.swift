//
//  ScreenshotQuotaPaywallSurfacer.swift
//  Holo
//
//  快捷指令识图记账 / 全能截图捕捉被月度积分拒绝后的升级入口兜底：
//  - 后台运行无法弹窗，记录一次「待补弹」标记；
//  - 用户 24 小时内回到 App 且仍为免费用户时，自动补弹一次 screenshotCapture 付费墙；
//  - 每个自然月（同一积分周期）最多自动补弹 1 次，避免反复打扰；
//  - 用户主动点击「本月 AI 积分已用完」系统通知时直达付费墙（不计入/不受自动补弹次数限制）。
//

import Foundation
import os.log

@MainActor
enum ScreenshotQuotaPaywallSurfacer {

    private static let logger = Logger(subsystem: "com.holo.app", category: "ScreenshotQuotaPaywall")

    static let pendingTimestampKey = "screenshotQuotaPaywallPendingAt"
    static let lastAutoPresentedMonthKey = "screenshotQuotaPaywallLastAutoPresentedMonth"

    /// 后台被拒后回 App 自动补弹的有效窗口（24 小时）
    nonisolated static let pendingWindow: TimeInterval = 24 * 60 * 60

    /// 快捷指令识图 / 全能截图捕捉被后端积分拒绝且可升级时调用
    static func recordQuotaExhausted(
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) {
        defaults.set(now.timeIntervalSince1970, forKey: pendingTimestampKey)
        logger.info("Recorded pending screenshot quota paywall at \(Int(now.timeIntervalSince1970), privacy: .public)")
    }

    /// 清除待补弹标记（用户点通知直达付费墙或已消费时调用）
    static func clearPending(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: pendingTimestampKey)
    }

    /// 回前台或前台快捷指令结束时检查：满足 24h 窗口 + 免费用户 + 本月未自动弹过，则拉起付费墙。
    /// 返回 true 表示本次已拉起付费墙，调用方可跳过同次失败 toast，避免界面叠加打架。
    @discardableResult
    static func presentPaywallIfNeeded(
        now: Date = Date(),
        defaults: UserDefaults = .standard,
        calendar: Calendar = .current
    ) -> Bool {
        let pendingRaw = defaults.object(forKey: pendingTimestampKey) as? Double
        let pendingAt = pendingRaw.map(Date.init(timeIntervalSince1970:))
        guard let pendingAt else { return false }

        // 无论是否弹墙，本次回前台都消费掉这次待补弹标记，避免历史遗留反复触发
        clearPending(defaults: defaults)

        let lastMonth = defaults.string(forKey: lastAutoPresentedMonthKey)
        let isPlus = HoloEntitlementState.shared.isPlusActive
        guard shouldAutoPresent(
            pendingAt: pendingAt,
            lastAutoPresentedMonth: lastMonth,
            isPlusActive: isPlus,
            now: now,
            calendar: calendar
        ) else {
            logger.info("Skip auto paywall: isPlus=\(isPlus, privacy: .public) lastMonth=\(lastMonth ?? "nil", privacy: .public)")
            return false
        }

        let currentMonth = monthKey(for: now, calendar: calendar)
        defaults.set(currentMonth, forKey: lastAutoPresentedMonthKey)
        logger.info("Auto-presenting screenshotCapture paywall for month \(currentMonth, privacy: .public)")
        HoloPlusActionCoordinator.shared.requirePlus(context: .screenshotCapture)
        return true
    }

    /// 用户主动点击「本月 AI 积分已用完」推送通知进入 App 时直达付费墙
    @discardableResult
    static func openFromNotification(defaults: UserDefaults = .standard) -> Bool {
        clearPending(defaults: defaults)
        guard !HoloEntitlementState.shared.isPlusActive else { return false }
        HoloPlusActionCoordinator.shared.requirePlus(context: .screenshotCapture)
        return true
    }

    /// 纯判定逻辑（供单元测试锁定）
    nonisolated static func shouldAutoPresent(
        pendingAt: Date?,
        lastAutoPresentedMonth: String?,
        isPlusActive: Bool,
        now: Date,
        calendar: Calendar = .current
    ) -> Bool {
        guard !isPlusActive, let pendingAt else { return false }
        let age = now.timeIntervalSince(pendingAt)
        guard age >= 0 && age <= pendingWindow else { return false }
        let currentMonth = monthKey(for: now, calendar: calendar)
        return lastAutoPresentedMonth != currentMonth
    }

    /// 当前自然月键（如 "2026-12"），对应月度积分重置周期
    nonisolated static func monthKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month], from: date)
        let year = comps.year ?? 0
        let month = comps.month ?? 0
        return String(format: "%04d-%02d", year, month)
    }
}
