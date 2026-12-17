//
//  ChatFollowUpSuggester.swift
//  Holo
//
//  P1-6 动态上下文轻追问条（Follow-up Chips）：
//  根据 AI 最新一条已完成的回复，生成最多 3 个 ≤10 字的克制短追问，
//  单手点一下直接发出；用户开始打字即自动收起。
//

import Foundation

nonisolated enum ChatFollowUpSuggester {

    /// 为最新一条 AI 回复生成最多 3 个 ≤10 字的上下文追问建议
    static func suggestions(for message: ChatMessageViewData?) -> [String] {
        guard let message,
              message.role != "user",
              !message.isStreaming,
              !message.isError,
              message.messageType != .userCancelled,
              message.messageType != .quotaExhausted else {
            return []
        }

        let content = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard content.count >= 6 else { return [] }

        // 0. 防误出闸门：AI 表示未接入 / 查无数据 / 无法获取，或正在反问用户补信息时，绝不硬弹追问
        if isUnavailableOrEmptyReply(content) || isClarificationQuestion(content) {
            return []
        }

        let intent = (message.intent ?? "").lowercased()

        // 0.5 纯写操作落库后（记账/建任务/改任务/打卡/复合写操作）：任务已办完，不硬推不搭界的追问胶囊
        let writeIntents: Set<String> = [
            "record_expense", "record_income", "set_budget",
            "create_task", "update_task", "complete_task", "delete_task", "modify_task_items",
            "check_in", "record_mood", "record_weight", "create_note",
            "create_anniversary", "update_anniversary",
            "update_goal_field", "link_task_to_goal", "link_habit_to_goal", "log_metric_value"
        ]
        if message.executionBatch != nil || writeIntents.contains(intent) {
            return []
        }

        // 1. 财务 / 支出 / 预算（仅查询/分析类回复才推荐）
        if intent.contains("expense") || intent.contains("income") || intent.contains("budget")
            || containsAny(content, keywords: ["支出", "花费", "消费", "预算", "餐饮", "¥", "元"]) {
            if content.contains("预算") {
                return [
                    String(localized: "调整这项预算"),
                    String(localized: "看看本月明细"),
                    String(localized: "对比上月同期")
                ]
            }
            if containsAny(content, keywords: ["餐饮", "外卖", "午饭", "晚饭", "咖啡", "吃饭"]) {
                return [
                    String(localized: "设个餐饮周预算"),
                    String(localized: "扩大到本月再查"),
                    String(localized: "对比上月同期")
                ]
            }
            return [
                String(localized: "看看本月明细"),
                String(localized: "对比上月同期")
            ]
        }

        // 2. 任务 / 待办
        if intent.contains("task")
            || containsAny(content, keywords: ["任务", "待办", "截止", "安排", "提醒"]) {
            return [
                String(localized: "排个今日优先序"),
                String(localized: "未完成移到明天"),
                String(localized: "拆成小步骤")
            ]
        }

        // 3. 习惯 / 打卡（与健康睡眠解耦，避免聊睡眠误推打卡）
        if intent.contains("habit") || intent.contains("check_in")
            || containsAny(content, keywords: ["习惯", "打卡", "连续"]) {
            return [
                String(localized: "看本周打卡率"),
                String(localized: "调整提醒时间"),
                String(localized: "对比上周表现")
            ]
        }

        // 4. 健康 / 睡眠 / 运动 / 体重（仅在确实有数据结论时露出）
        if intent.contains("health") || intent.contains("sleep") || intent.contains("weight")
            || containsAny(content, keywords: ["睡眠", "运动", "体重", "步数", "心率"]) {
            return [
                String(localized: "看近7天趋势"),
                String(localized: "对比上周变化")
            ]
        }

        // 5. 目标 / 规划
        if message.messageType == .goalPlanning || containsAny(content, keywords: ["目标", "计划", "进度", "里程碑"]) {
            return [
                String(localized: "拆成这周行动"),
                String(localized: "看看当前进度")
            ]
        }

        // 6. 通用分析 / 想法 / 自由问答
        return [
            String(localized: "再细拆一下"),
            String(localized: "给3条行动建议")
        ]
    }

    private static func isUnavailableOrEmptyReply(_ content: String) -> Bool {
        containsAny(content, keywords: [
            "没有接入", "暂未接入", "尚未接入", "还没接入", "未接入",
            "没法直接", "无法直接", "无法查看", "无法获取", "查不到",
            "没有找到", "未找到", "暂无", "还没有记录", "没有记录到",
            "暂时不支持", "暂不支持"
        ])
    }

    private static func isClarificationQuestion(_ content: String) -> Bool {
        let asksForDetail = containsAny(content, keywords: [
            "还没告诉我", "请告诉我", "具体是多少", "定在多少", "哪一项", "哪一条"
        ])
        if asksForDetail { return true }
        return content.count <= 60 && (content.hasSuffix("？") || content.hasSuffix("?"))
    }

    private static func containsAny(_ text: String, keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }
}
