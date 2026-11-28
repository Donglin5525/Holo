//
//  ThoughtGoalDetector.swift
//  Holo
//
//  从想法里接住目标（第三批 ⑤）：
//  - 纯本地规则识别（不占 AI 额度、0 延迟、免费/Plus 全开）：明确意图词 + 时间或数字，宁可漏判不误判
//  - 克制：只看近 7 天内的新想法；点 × 这条不再提示；连续 3 次点 × 自动关闭（设置里可重开）
//  - 关联读写：把 sourceThoughtID / sourceThoughtExcerpt 存进 GoalPlanIntentV2（JSON 扩展，零 Schema 改动）
//

import CoreData
import Foundation

@MainActor
enum ThoughtGoalDetector {

    static let recentWindowDays = 7
    static let autoDisableAfterConsecutiveDismissals = 3
    private static let dismissedIDsKey = "holo.thought.goalSuggestion.dismissedIDs"
    private static let consecutiveDismissKey = "holo.thought.goalSuggestion.consecutiveDismiss"
    private static let enabledKey = "holo.thought.goalSuggestion.enabled"
    private static let day: TimeInterval = 86_400

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            if newValue {
                UserDefaults.standard.set(0, forKey: consecutiveDismissKey)
            }
        }
    }

    // MARK: - 纯规则判定（可单测）

    /// 识别带有「明确意图 + 时间或量化数字」的想法文本；宁可漏判不误判
    static func looksLikeGoalIntent(_ rawText: String) -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 8, text.count <= 600 else { return false }

        // 排除纯疑问句或明显过去完成叙述
        let pastMarkers = ["已经考过了", "已经完成了", "昨天刚", "上周已经", "早就做完了"]
        if pastMarkers.contains(where: { text.contains($0) }) { return false }

        let intentKeywords = [
            "一定要", "想要", "打算", "准备", "计划", "目标", "希望今年", "希望明年",
            "想考", "想瘦", "想减", "想存", "想攒", "想读", "想跑", "想学", "要考", "要减", "要攒", "要存"
        ]
        let hasIntent = intentKeywords.contains { text.contains($0) }
        guard hasIntent else { return false }

        let timeKeywords = [
            "明年", "今年", "年底", "半年", "这个月", "下个月", "这学期", "下学期",
            "每天", "每周", "每月", "周末", "天内", "个月内", "月底", "2026", "2027", "2028"
        ]
        let hasTime = timeKeywords.contains { text.contains($0) }
        let hasNumber = text.range(of: #"[0-9]+|一[万千百十]|两[万千百十]|三[万千百十]|五[万千百十]|十[斤本个天次]|N[1-5]"#,
                                   options: .regularExpression) != nil
        return hasTime || hasNumber
    }

    /// 完整准入：功能开启 + 未点 × + 近 7 天内 + 未关联目标 + 命中意图规则
    static func shouldOffer(
        thoughtID: UUID,
        text: String,
        createdAt: Date,
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) -> Bool {
        if let stored = defaults.object(forKey: enabledKey) as? Bool, !stored { return false }
        let dismissed = defaults.stringArray(forKey: dismissedIDsKey) ?? []
        guard !dismissed.contains(thoughtID.uuidString) else { return false }
        guard now.timeIntervalSince(createdAt) <= Double(recentWindowDays) * day else { return false }
        guard linkedGoal(forThoughtID: thoughtID) == nil else { return false }
        return looksLikeGoalIntent(text)
    }

    /// 点 ×：单条永不再问；连续 3 次点 × 自动关掉该功能
    static func dismiss(thoughtID: UUID, defaults: UserDefaults = .standard) {
        var ids = Set(defaults.stringArray(forKey: dismissedIDsKey) ?? [])
        ids.insert(thoughtID.uuidString)
        defaults.set(Array(ids), forKey: dismissedIDsKey)

        let nextCount = defaults.integer(forKey: consecutiveDismissKey) + 1
        defaults.set(nextCount, forKey: consecutiveDismissKey)
        if nextCount >= autoDisableAfterConsecutiveDismissals {
            defaults.set(false, forKey: enabledKey)
        }
    }

    /// 用户接受并创建目标时，清零连续拒绝计数
    static func recordAccepted(defaults: UserDefaults = .standard) {
        defaults.set(0, forKey: consecutiveDismissKey)
    }

    // MARK: - 想法 ↔ 目标互相关联（零 Schema 改动）

    static func linkedGoal(forThoughtID thoughtID: UUID) -> (id: UUID, title: String)? {
        GoalRepository.shared.loadIfNeeded()
        let context = CoreDataStack.shared.viewContext
        for goal in GoalRepository.shared.goals where goal.deletedAt == nil && !goal.isDeleted {
            guard let revision = GoalPlanRevisionStore.latestRevisionRow(goalID: goal.id, in: context),
                  case .current(let payload) = revision.planPayloadDecodeResult,
                  payload.intent.sourceThoughtID == thoughtID else { continue }
            return (goal.id, goal.title)
        }
        return nil
    }

    static func sourceThought(for goal: Goal) -> (id: UUID, excerpt: String)? {
        let context = goal.managedObjectContext ?? CoreDataStack.shared.viewContext
        guard let revision = GoalPlanRevisionStore.latestRevisionRow(goalID: goal.id, in: context),
              case .current(let payload) = revision.planPayloadDecodeResult,
              let thoughtID = payload.intent.sourceThoughtID else { return nil }
        return (thoughtID, payload.intent.sourceThoughtExcerpt ?? "")
    }

    static func linkThought(thoughtID: UUID, excerpt: String, to goal: Goal, now: Date = Date()) throws {
        let context = goal.managedObjectContext ?? CoreDataStack.shared.viewContext
        let plan = try GoalPlanResolver.resolveCurrentPlan(goal: goal, now: now, in: context, persist: true)
        var payload = plan.payload
        payload.intent.sourceThoughtID = thoughtID
        payload.intent.sourceThoughtExcerpt = String(excerpt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        try GoalPlanRevisionStore.makeRevisionRow(
            in: context,
            goalID: goal.id,
            sourceSessionID: nil,
            revisionNumber: plan.revisionNumber + 1,
            baseRevisionID: plan.revisionID,
            operationID: UUID(),
            effectiveFrom: now,
            payload: payload,
            legacySummary: nil
        )
        try context.save()
        recordAccepted()
        GoalNotificationService.broadcastGoalDataChange()
    }

    /// 从想法文本提炼默认目标标题（取第一句或前 24 字）
    static func suggestedTitle(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = CharacterSet(charactersIn: "。！？\n")
        let firstSentence = trimmed.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { $0.count >= 4 } ?? trimmed
        if firstSentence.count <= 26 { return firstSentence }
        return String(firstSentence.prefix(26))
    }
}
