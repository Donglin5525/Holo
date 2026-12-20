//
//  ReceiptBookingFeaturePolicy.swift
//  Holo
//
//  图片快捷指令自动记账 · 运行资格前置（2026-09-14 完整方案 §23.1/§30.2）
//  M1 版本：AI 数据处理授权 + 基础账本就绪检查。
//  M2 起补充 receiptShortcutEnabled / receiptShortcutAutoCommitEnabled 本地开关，
//  自动写还必须同时满足后端 automationPolicy.autoCommitAllowed（缺失一律 false）。
//

import Foundation

@MainActor
enum ReceiptBookingFeaturePolicy {

    /// 快捷指令 / 后台唤醒入口的异步就绪检查：
    /// 1. 未授权 AI 数据处理时直接返回，不白等数据库加载；
    /// 2. 其余情况先等 Core Data 存储加载完成并执行幂等 setup()（冷启动后台唤醒时 HoloApp.body.task 不会运行）；
    /// 3. 返回 nil 表示可以运行，否则返回区分原因的失败信息。
    static func ensureReady() async -> ReceiptBookingFailure? {
        guard HoloAIFeatureFlags.aiDataProcessingConsentGranted else {
            return evaluateReadiness(consentGranted: false, storeReady: false, hasActiveAccount: false)
        }
        guard HoloAIModuleSettings.isFinanceAIEnabled else {
            return evaluateReadiness(
                consentGranted: true,
                storeReady: false,
                hasActiveAccount: false,
                financeAIEnabled: false
            )
        }
        await CoreDataStack.shared.waitUntilReady()
        let storeReady = CoreDataStack.shared.isReady
        if storeReady {
            FinanceRepository.shared.setup()
        }
        let hasActiveAccount = storeReady && !FinanceRepository.shared.getAccounts(includeArchived: false).isEmpty
        return evaluateReadiness(
            consentGranted: true,
            storeReady: storeReady,
            hasActiveAccount: hasActiveAccount
        )
    }

    /// 同步兼容性检查（不等待异步加载）。
    static func readinessReason() -> ReceiptBookingReason? {
        let storeReady = CoreDataStack.shared.isReady
        let hasActiveAccount = storeReady && !FinanceRepository.shared.getAccounts(includeArchived: false).isEmpty
        return evaluateReadiness(
            consentGranted: HoloAIFeatureFlags.aiDataProcessingConsentGranted,
            storeReady: storeReady,
            hasActiveAccount: hasActiveAccount,
            financeAIEnabled: HoloAIModuleSettings.isFinanceAIEnabled
        )?.reason
    }

    /// 纯判定函数（供单测锁定三类 failureNotConfigured 原因与文案）。
    nonisolated static func evaluateReadiness(
        consentGranted: Bool,
        storeReady: Bool,
        hasActiveAccount: Bool,
        financeAIEnabled: Bool = true
    ) -> ReceiptBookingFailure? {
        guard consentGranted else {
            return ReceiptBookingFailure(
                reason: .failureNotConfigured,
                retryable: false,
                userMessage: String(localized: "请先打开 Holo 开启 AI 图片识别。")
            )
        }
        guard financeAIEnabled else {
            return ReceiptBookingFailure(
                reason: .failureNotConfigured,
                retryable: false,
                userMessage: String(localized: "已在 HoloAI 设置中关闭财务 AI，前往开启后即可使用。")
            )
        }
        guard storeReady else {
            return ReceiptBookingFailure(
                reason: .failureNotConfigured,
                retryable: true,
                userMessage: String(localized: "请先打开 Holo 完成数据加载后再试。")
            )
        }
        guard hasActiveAccount else {
            return ReceiptBookingFailure(
                reason: .failureNotConfigured,
                retryable: false,
                userMessage: String(localized: "请先打开 Holo 完成设置。")
            )
        }
        return nil
    }
}
