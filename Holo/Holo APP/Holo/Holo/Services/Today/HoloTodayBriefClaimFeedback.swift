//
//  HoloTodayBriefClaimFeedback.swift
//  Holo
//
//  今日判断短句的纠错（2026-12-06 今天页重做 · 对抗评审 #3）。
//
//  三种原因，各自只作用于「这一个实体」，且回执只说真正做了的事：
//  - 事实不对：多半是记录有缺漏，今天先不提 + 带你去核对；不当作偏好学习（学了也修不了数据）
//  - 今天不合适：只今天略过，明天照常
//  - 别再提这类：长期规则，沿用既有「不适用我」黑名单，作用域锁定到该实体
//

import Foundation

nonisolated enum HoloTodayClaimFeedbackReason: Sendable, Equatable {
    case notAccurate
    case notToday
    case neverAgain
}

nonisolated struct HoloTodayClaimFeedbackOutcome: Sendable, Equatable {
    /// 给用户的回执，只陈述实际发生的事。
    let message: String
    /// 「事实不对」时需要带用户去核对的来源实体。
    let reviewTarget: HoloTodayBriefFactRef?
}

@MainActor
enum HoloTodayBriefClaimFeedback {

    static func apply(
        _ reason: HoloTodayClaimFeedbackReason,
        claim: HoloTodayBriefClaim,
        entityName: String,
        now: Date = Date(),
        calendar: Calendar = .current,
        storageDirectory: URL? = nil,
        service: HoloTodayBriefService? = nil
    ) -> HoloTodayClaimFeedbackOutcome {
        let service = service ?? .shared
        let name = entityName.trimmingCharacters(in: .whitespacesAndNewlines)
        switch reason {
        case .notToday:
            service.skipItemToday(itemKey: claim.fact, now: now, calendar: calendar, storageDirectory: storageDirectory)
            return .init(message: "好，今天不再提「\(name)」，明天照常。", reviewTarget: nil)

        case .notAccurate:
            service.skipItemToday(itemKey: claim.fact, now: now, calendar: calendar, storageDirectory: storageDirectory)
            return .init(
                message: "好，今天先不提「\(name)」。可以去核对一下记录有没有遗漏。",
                reviewTarget: HoloTodayBriefFactRef(raw: claim.fact)
            )

        case .neverAgain:
            service.markItemNotApplicable(
                key: "today_rule_\(claim.fact)",
                statement: "不再就「\(name)」提醒我",
                reason: "在「今天」页点了「别再提这类」",
                itemKeyToRemove: claim.fact,
                now: now,
                calendar: calendar,
                storageDirectory: storageDirectory
            )
            return .init(message: "好，之后不再就「\(name)」提醒你，随时可在记忆中心恢复。", reviewTarget: nil)
        }
    }
}
