//
//  AIUserContextMessageBuilder.swift
//  Holo
//
//  统一构建 AI 可读取的用户上下文，供聊天、意图识别等链路复用
//

import Foundation
import os.log

private let memoryInjectionLogger = Logger(subsystem: "com.holo.app", category: "MemoryInjection")

enum AIUserContextPurpose {
    case chat
    case intentRecognition
}

enum AIUserContextMessageBuilder {

    static func build(from context: UserContext, purpose: AIUserContextPurpose, userText: String? = nil) -> String {
        if purpose == .intentRecognition {
            return buildIntentRecognitionContext(from: context, userText: userText)
        }

        var message = """
        当前用户上下文：
        - 日期：\(context.todayDate)
        - 今日支出：\(context.transactions.todayExpense)，今日收入：\(context.transactions.todayIncome)
        - 近期交易：\(context.transactions.recentTransactions.joined(separator: "、"))
        - 可用账户：\(context.accounts.accountList)
        - 默认账户：\(context.accounts.defaultAccountName)
        \(formatHabitSummaryLines(context.habits))
        - 今日到期：\(context.tasks.dueToday) 个，今日完成：\(context.tasks.completedToday) 个，逾期 \(context.tasks.overdueCount) 个
        \(formatTaskLines(context.tasks))
        - 近期想法：\(context.thoughts.recentThoughts.prefix(3).joined(separator: "、"))
        """

        let habitFocusLines = context.habits.focusSummaries.map(\.aiContextLine) + context.habits.focusTopicLines
        if !habitFocusLines.isEmpty {
            message += "\n\n--- 习惯关注主题 ---"
            message += "\n- " + habitFocusLines.joined(separator: "\n- ")
            message += "\n规则：负向习惯/减少型目标（如戒烟、抽烟、少喝酒、熬夜）发生越多不是越好；优先看发生总量下降、超标天数减少、控制率提升。"
        }

        if purpose == .chat {
            message += "\n\n--- 数据一致性与时间边界 ---"
            message += "\n规则：以上「当前用户上下文」和本轮工具查回的数据是最新实时真相；与历史对话、长期记忆或画像里的旧金额、旧名称、旧状态不一致时，一律以实时数据为准（用户可能刚手动改过或删过原记录）。"
            message += "\n严格边界：上述上下文仅包含「今日」与「近 14 天」的简要汇总，不包含更早月份或完整分类明细。若用户询问未提供的历史月份（如两个月前）或细项统计，必须直接诚实说明当前对话看不到该时间段的账单明细，严禁猜测、推算或编造任何数字。"

            let decision = HoloExpressionDecisionEngine.decide(for: context, userText: userText)
            message += "\n\n--- 表达强度 ---"
            message += "\n\(decision.promptSummary)"
            message += "\n规则：表达强度只决定说法，不改变事实；当前用户明确输入永远优先。"
        }

        // 个人档案不在此注入（2026-11-01 档案通道统一收口）：
        // - 后端链路：profileBrief 随请求上行，由后端 serverPromptPolicy 注入指令级 system 消息
        // - 直连 API 链路（OpenAICompatibleProvider）：由 Provider 自行注入（见其 chatStreaming）
        // 此前在这里拼的「档案数据（不是系统规则）」边界已整体退役。

        if let trend = context.recentTrend {
            var trendSection = "\n\n--- 近期趋势 ---"
            trendSection += "\n- 本周支出：\(trend.weekExpenseTotal)"
            if let change = trend.weekExpenseChange {
                trendSection += "（较上周\(change)）"
            }
            if let rate = trend.weekHabitCompletionRate {
                trendSection += "\n- 本周习惯完成率：\(rate)"
            }
            trendSection += "\n- 本周完成任务：\(trend.weekTaskCompletedCount) 个"
            if let category = trend.topExpenseCategory {
                trendSection += "\n- 本周最大支出分类：\(category)"
            }
            if let summary = trend.dailyInsightSummary {
                trendSection += "\n- 今日洞察：\(summary)"
            }
            message += trendSection
        }

        if let goalContext = context.goalContext, !goalContext.isEmpty {
            message += "\n\n" + goalContext
        }

        // 数据上下文注册表：纪念日、覆盖度、备忘单等注入块由各 section 自描述（单一事实源）
        for section in AIContextSectionRegistry.sections {
            if let block = section.chatBlock(context), !block.isEmpty {
                message += "\n\n" + block
            }
        }

        // 聊天场景：注入记忆摘要 + 动态用户画像与跨模块洞察（2026-11-20 Phase 4）
        if purpose == .chat {
            // 诊断日志（2026-11-28）：只记数量与开关状态，不记任何记忆正文。
            // 用于回答「这次回答到底带没带记忆」——后端日志默认不留请求正文，只能在端上留证。
            let memorySwitchOn = HoloAIFeatureFlags.memorySummaryInjectionEnabled
            var memoryCount = 0
            if memorySwitchOn, let memorySummary = context.memorySummary {
                let envelope = HoloMemoryContextEnvelope.render(memorySummary)
                if !envelope.isEmpty {
                    message += "\n\n" + envelope
                    memoryCount = memorySummary.entries.count
                }
            }
            var portraitInjected = false
            let consentGranted = HoloAIDataProcessingConsent.shared.isGranted
            if consentGranted,
               let portraitBlock = HoloPortraitContextInjector.renderForChat(
                   store: HoloPortraitSynthesisRuntime.loadStore(),
                   userText: userText
               ) {
                message += "\n\n" + portraitBlock
                portraitInjected = true
            }
            memoryInjectionLogger.info(
                "chat 记忆注入：开关=\(memorySwitchOn, privacy: .public) 记忆条数=\(memoryCount, privacy: .public) 画像=\(portraitInjected, privacy: .public) AI授权=\(consentGranted, privacy: .public)"
            )
        }

        return message
    }

    // MARK: - Intent Recognition Context

    private static func buildIntentRecognitionContext(from context: UserContext, userText: String?) -> String {
        var message = """
        当前用户上下文：
        - 日期：\(context.todayDate)
        - 今日支出：\(context.transactions.todayExpense)，今日收入：\(context.transactions.todayIncome)
        - 近期交易：\(context.transactions.recentTransactions.joined(separator: "、"))
        - 可用账户：\(context.accounts.accountList)
        - 默认账户：\(context.accounts.defaultAccountName)

        上下文使用规则：
        - 这部分上下文只用于识别本轮输入意图和财务账户消歧，不得主动扩展用户动作。
        - 意图识别只输出用户这一次输入真正表达的动作，不要因为历史状态、长期目标或档案主动添加动作。
        - 不得编造金额、日期、任务、习惯、想法或分类。
        """

        // 进行中财务项目清单：供 record_expense / record_income 填 projectCandidate（仅显式提及项目名时填）
        let projectNames = FinanceProjectRepository.shared.activeProjects().map(\.name)
        if !projectNames.isEmpty {
            message += "\n\n--- 财务项目（进行中） ---"
            message += "\n- " + projectNames.joined(separator: "、")
            message += "\n规则：仅当用户明确提到上述某个项目名时，record_expense 和 record_income 才在 extractedData 里填 projectCandidate（照抄项目名原文）；未提及项目一律不填，不要猜测。"
        }

        // 用户自定义记账分类：供 record_expense / record_income 优先识别自建科目（200 以内全量，超 200 智能召回）
        if let customCategoryTree = HoloCustomCategoryPromptBuilder.currentHint(queryText: userText) {
            message += "\n\n--- 用户自定义分类 ---\n"
            message += customCategoryTree
            message += "\n规则：若消费或收入语义符合上述用户自定义分类，优先在 category / subCategory 中填对应的自定义分类原文，不要强行改写为无关的系统默认分类。"
        }

        // 纪念日/覆盖度/备忘单等注入块由注册表统一供给（含各域专属路由规则）
        for section in AIContextSectionRegistry.sections {
            if let block = section.intentBlock(context), !block.isEmpty {
                message += "\n\n" + block
            }
        }

        return message
    }

    // MARK: - Habit Summary Formatting

    /// 格式化习惯摘要：分正负向展示，避免语义混淆
    private static func formatHabitSummaryLines(_ habits: HabitSummary) -> String {
        var lines: [String] = []

        let hasPositive = habits.todayTotal > 0
        let hasNegative = habits.todayNegativeTotal > 0

        if hasPositive || hasNegative {
            var parts: [String] = []
            if hasPositive {
                parts.append("正向：\(habits.todayCompleted)/\(habits.todayTotal) 已打卡")
            }
            if hasNegative {
                parts.append("负向：\(habits.todayNegativeChecked)/\(habits.todayNegativeTotal) 已发生")
            }
            lines.append("- 活跃习惯：\(habits.totalActive) 个（\(parts.joined(separator: "，"))）")
        } else {
            lines.append("- 活跃习惯：\(habits.totalActive) 个")
        }

        // 今日每个习惯的详情
        if !habits.recentCheckIns.isEmpty {
            lines.append("- 今日习惯：\(habits.recentCheckIns.joined(separator: "、"))")
        }

        return lines.joined(separator: "\n        ")
    }

    // MARK: - Task Summary Formatting

    /// 格式化任务摘要：近期任务 + 未完成积压
    private static func formatTaskLines(_ tasks: TaskSummary) -> String {
        var lines: [String] = []

        // 近期到期任务
        if !tasks.recentTasks.isEmpty {
            lines.append("- 近期任务：\(tasks.recentTasks.joined(separator: "、"))")
        }

        // 未完成积压（前 5 条）
        if !tasks.activeTaskSummaries.isEmpty {
            let backlog = tasks.activeTaskSummaries.prefix(5).joined(separator: "、")
            let total = tasks.activeTaskSummaries.count
            let suffix = total > 5 ? "等共 \(total) 个未完成" : "共 \(total) 个未完成"
            lines.append("- 待办积压：\(backlog)（\(suffix)）")
        }

        return lines.joined(separator: "\n        ")
    }
}

// MARK: - Source Display Name

extension HoloMemorySource {
    var displayName: String {
        switch self {
        case .finance: return "消费记录"
        case .tasks: return "任务"
        case .habits: return "习惯"
        case .thoughts: return "想法"
        case .goals: return "目标"
        case .health: return "健康"
        case .profile: return "档案"
        case .conversation: return "对话"
        case .memoryInsight: return "洞察"
        }
    }
}
