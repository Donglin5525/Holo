//
//  ChatAgentInteractiveCardModels.swift
//  Holo
//
//  HoloAI 全模块交互卡片载荷模型（1:1 对齐 2026-12-17 交互原型）：
//  1. ChatAgentFocusCardPayload：方向 A 纸面内嵌专注控制卡
//  2. ChatAgentActionReceiptPayload：统一极简纸面回执条（转账/退款/对账/订阅/习惯/目标/记忆/事情）
//  3. ChatAgentDangerConfirmPayload：红灯高危删除 / 彻底遗忘确认卡（含终态持久化）
//

import Foundation

nonisolated enum ChatAgentInteractiveCardKeys {
    static let focusCard = "chatFocusCardPayload"
    static let actionReceipts = "chatActionReceiptsPayload"
    static let dangerConfirm = "chatDangerConfirmPayload"
}

// MARK: - 1. 专注控制卡载荷（方向 A）

nonisolated struct ChatAgentFocusCardPayload: Codable, Equatable, Sendable {
    let sessionToken: String
    let bindingKind: String        // "none" | "task" | "habit"
    let bindingId: String?
    let bindingTitle: String?
    let plannedMinutes: Int
    let restMinutes: Int
    let themeRaw: String
    let startedAt: Date

    var displayBindingTitle: String {
        if let bindingTitle, !bindingTitle.isEmpty { return bindingTitle }
        return "自由专注"
    }

    var themeDisplayName: String {
        switch FocusTheme.resolve(themeRaw) {
        case .incense: return "线香"
        case .moon: return "月相"
        case .ink: return "墨晕"
        case .tide: return "潮汐"
        case .ring: return "年轮"
        }
    }

    func toJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from json: String?) -> ChatAgentFocusCardPayload? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ChatAgentFocusCardPayload.self, from: data)
    }
}

// MARK: - 2. 统一极简纸面回执条载荷

nonisolated struct ChatAgentActionReceiptPayload: Codable, Equatable, Identifiable, Sendable {
    enum ValueStyle: String, Codable, Equatable, Sendable {
        case normal
        case muted
        case accent
        case success
    }

    enum TargetDomain: String, Codable, Equatable, Sendable {
        case finance
        case task
        case habit
        case goal
        case thought
        case anniversary
        case memory
        case matter
        case focus
    }

    let id: String
    let kicker: String
    let title: String
    let valueText: String
    let valueStyle: ValueStyle
    let targetDomain: TargetDomain
    let entityId: String?

    init(
        id: String = UUID().uuidString,
        kicker: String,
        title: String,
        valueText: String,
        valueStyle: ValueStyle = .normal,
        targetDomain: TargetDomain,
        entityId: String? = nil
    ) {
        self.id = id
        self.kicker = kicker
        self.title = title
        self.valueText = valueText
        self.valueStyle = valueStyle
        self.targetDomain = targetDomain
        self.entityId = entityId
    }

    static func encodeList(_ items: [ChatAgentActionReceiptPayload]) -> String? {
        guard !items.isEmpty, let data = try? JSONEncoder().encode(items) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeList(from json: String?) -> [ChatAgentActionReceiptPayload] {
        guard let json, let data = json.data(using: .utf8),
              let items = try? JSONDecoder().decode([ChatAgentActionReceiptPayload].self, from: data) else {
            return []
        }
        return items
    }
}

// MARK: - 3. 红灯高危删除 / 彻底遗忘确认卡载荷

nonisolated struct ChatAgentDangerConfirmPayload: Codable, Equatable, Sendable {
    enum ActionKind: String, Codable, Equatable, Sendable {
        case deleteTransaction = "delete_transaction"
        case deleteSpendingProject = "delete_spending_project"
        case deleteFinanceProject = "delete_finance_project"
        case deleteTask = "delete_task"
        case deleteHabit = "delete_habit"
        case deleteGoal = "delete_goal"
        case deleteNote = "delete_note"
        case deleteAnniversary = "delete_anniversary"
        case deleteFocusSession = "delete_focus_session"
        case forgetMemory = "forget_memory"
    }

    enum ResolvedState: String, Codable, Equatable, Sendable {
        case pending
        case confirmed
        case cancelled
        case disabled
    }

    let id: String
    let actionKind: ActionKind
    let kicker: String
    let itemTitle: String
    let itemValue: String?
    let consequenceNote: String
    let entityId: String
    let allowDisableInstead: Bool
    var resolvedState: ResolvedState

    init(
        id: String = UUID().uuidString,
        actionKind: ActionKind,
        kicker: String,
        itemTitle: String,
        itemValue: String? = nil,
        consequenceNote: String,
        entityId: String,
        allowDisableInstead: Bool = false,
        resolvedState: ResolvedState = .pending
    ) {
        self.id = id
        self.actionKind = actionKind
        self.kicker = kicker
        self.itemTitle = itemTitle
        self.itemValue = itemValue
        self.consequenceNote = consequenceNote
        self.entityId = entityId
        self.allowDisableInstead = allowDisableInstead
        self.resolvedState = resolvedState
    }

    func toJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from json: String?) -> ChatAgentDangerConfirmPayload? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ChatAgentDangerConfirmPayload.self, from: data)
    }
}
