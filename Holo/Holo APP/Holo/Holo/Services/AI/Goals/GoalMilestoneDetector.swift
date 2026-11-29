//
//  GoalMilestoneDetector.swift
//  Holo
//
//  目标关键时刻判定（首批 S4，纯函数）：只报好消息。
//  - 达成：越过目标值
//  - 过半：进度越过 50%
//  - 第一次突破整数关口：测量值（范围 < 50）刷新历史最好且越过一个整数，如「第一次低于 72 kg」
//  - 储蓄过整万：目标 ≥ ¥20,000 时，刷新最高且越过 1 万的整数倍
//  - 连续记录 7 / 30 / 100 天（习惯来源）
//  反弹、花钱、补录（最新观测时间没变或倒退）、首次见到该目标（只建状态）一律不说。
//  记录时的进展提示强度：GoalProgressHintLevel（安静 / 关键时刻（默认）/ 每次）
//  与 docs/_common/plans/2026-11-26-目标回声与节奏线/首批实施方案.md S4 对应 —— 注意：现有 MilestoneDetector 是记忆长廊用的，与此无关。
//

import Foundation

enum GoalProgressHintLevel: String, CaseIterable, Identifiable, Sendable {
    case quiet
    case keyMoments
    case every

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quiet: return String(localized: "安静")
        case .keyMoments: return String(localized: "关键时刻")
        case .every: return String(localized: "每次")
        }
    }

    var detail: String {
        switch self {
        case .quiet: return String(localized: "只更新数字，不提示")
        case .keyMoments: return String(localized: "第一次突破、过半、达成时提一句")
        case .every: return String(localized: "每次记录都告诉你离目标还差多少")
        }
    }

    private static let keyPrefix = "holo.goal.progressHint."

    static func level(for goalID: UUID, defaults: UserDefaults = .standard) -> GoalProgressHintLevel {
        defaults.string(forKey: keyPrefix + goalID.uuidString).flatMap(GoalProgressHintLevel.init(rawValue:)) ?? .keyMoments
    }

    static func set(_ level: GoalProgressHintLevel, for goalID: UUID, defaults: UserDefaults = .standard) {
        defaults.set(level.rawValue, forKey: keyPrefix + goalID.uuidString)
    }
}

enum GoalMilestoneKind: Equatable, Sendable {
    case achieved
    case halfway
    case firstBeyond(Double)
    case savingCrossed(Double)
    case streak(Int)
}

/// 每个目标在本机记住的上次状态（只在本机，用于判断「第一次」）
struct GoalMilestoneState: Codable, Equatable, Sendable {
    var lastValue: Double
    var bestValue: Double
    var lastObservedAt: Date
    var lastStreak: Int
    var lastAnnouncedDay: Date?
}

enum GoalMilestoneSourceKind: Equatable, Sendable {
    case measure
    case sum
    case saving
}

struct GoalMilestoneObservation: Equatable, Sendable {
    let value: Double
    let observedAt: Date
    let baseline: Double
    let target: Double
    let isDecreasing: Bool
    let kind: GoalMilestoneSourceKind
    let streak: Int
}

enum GoalMilestoneDetector {

    static let streakMarks = [7, 30, 100]
    static let recentWindow: TimeInterval = 36 * 3600

    /// 返回本次要说的关键时刻（至多一个）与更新后的状态
    static func detect(previous: GoalMilestoneState?, now observation: GoalMilestoneObservation,
                       today: Date, calendar: Calendar = .current) -> (milestone: GoalMilestoneKind?, state: GoalMilestoneState) {
        let better: (Double, Double) -> Bool = { observation.isDecreasing ? $0 < $1 : $0 > $1 }
        guard let previous else {
            return (nil, GoalMilestoneState(lastValue: observation.value, bestValue: observation.value,
                                            lastObservedAt: observation.observedAt, lastStreak: observation.streak,
                                            lastAnnouncedDay: nil))
        }
        var state = previous
        state.lastValue = observation.value
        state.lastStreak = observation.streak
        let isNewRecord = observation.observedAt > previous.lastObservedAt
            && today.timeIntervalSince(observation.observedAt) <= recentWindow
        state.lastObservedAt = max(previous.lastObservedAt, observation.observedAt)
        let newBest = better(observation.value, previous.bestValue)
        if newBest { state.bestValue = observation.value }

        let announcedToday = previous.lastAnnouncedDay.map { calendar.isDate($0, inSameDayAs: today) } ?? false
        guard isNewRecord, !announcedToday else { return (nil, state) }

        let milestone = pick(previous: previous, observation: observation, newBest: newBest)
        if milestone != nil { state.lastAnnouncedDay = today }
        return (milestone, state)
    }

    private static func pick(previous: GoalMilestoneState, observation: GoalMilestoneObservation, newBest: Bool) -> GoalMilestoneKind? {
        let o = observation
        let reached: (Double) -> Bool = { o.isDecreasing ? $0 <= o.target : $0 >= o.target }
        if reached(o.value) && !reached(previous.bestValue) { return .achieved }
        let range = o.target - o.baseline
        if range != 0 {
            let fraction: (Double) -> Double = { ($0 - o.baseline) / range }
            if fraction(o.value) >= 0.5 && fraction(previous.bestValue) < 0.5 { return .halfway }
        }
        if newBest, let crossed = crossedThreshold(previousBest: previous.bestValue, value: o.value, observation: o) {
            return crossed
        }
        if let mark = streakMarks.last(where: { previous.lastStreak < $0 && o.streak >= $0 }) {
            return .streak(mark)
        }
        return nil
    }

    private static func crossedThreshold(previousBest: Double, value: Double, observation o: GoalMilestoneObservation) -> GoalMilestoneKind? {
        switch o.kind {
        case .measure:
            guard abs(o.target - o.baseline) < 50 else { return nil }
            if o.isDecreasing {
                let boundary = value.rounded(.up)
                return previousBest >= boundary && value < boundary ? .firstBeyond(boundary) : nil
            }
            let boundary = value.rounded(.down)
            return previousBest <= boundary && value > boundary ? .firstBeyond(boundary) : nil
        case .saving:
            guard o.target >= 20_000 else { return nil }
            let step = 10_000.0
            let boundary = (value / step).rounded(.down) * step
            return boundary > 0 && previousBest < boundary && value >= boundary ? .savingCrossed(boundary) : nil
        case .sum:
            return nil
        }
    }

    // MARK: - 文案

    static func text(for milestone: GoalMilestoneKind, unit: String?, isMoney: Bool, isDecreasing: Bool) -> String {
        let unitText = unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
        switch milestone {
        case .achieved:
            return String(localized: "已记录 · 达成了")
        case .halfway:
            return String(localized: "已记录 · 过半了")
        case .firstBeyond(let boundary):
            let value = GoalMetricEvaluator.formatValue(boundary) + unitText
            return isDecreasing ? String(localized: "已记录 · 第一次低于 \(value)") : String(localized: "已记录 · 第一次超过 \(value)")
        case .savingCrossed(let boundary):
            let amount = GoalPaceCopy.money(boundary, roundUp: false)
            return String(localized: "已攒到 \(amount) 了")
        case .streak(let days):
            return String(localized: "已记录 · 连续 \(days) 天")
        }
    }

    /// 「每次」档的普通记录文案
    static func everyText(value: Double, target: Double, unit: String?, isDecreasing: Bool, isSum: Bool) -> String {
        let reached = isDecreasing ? value <= target : value >= target
        if reached { return String(localized: "已记录 · 达成了") }
        let unitText = unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
        let remaining = GoalMetricEvaluator.formatValue((abs(target - value) * 10).rounded() / 10) + unitText
        if isSum { return String(localized: "已记录 · 还差 \(remaining)") }
        return String(localized: "已记录 · 离 \(GoalMetricEvaluator.formatValue(target))\(unitText) 还差 \(remaining)")
    }
}
