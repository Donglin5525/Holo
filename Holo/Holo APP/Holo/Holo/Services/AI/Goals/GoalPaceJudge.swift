//
//  GoalPaceJudge.swift
//  Holo
//
//  目标节奏统一推算（2026-11-26 目标「用起来」首批 S1）
//  纯函数、零 I/O：输入一段历史观测，输出「能按时 / 不够 / 已达成 / 拿不准」四种结论之一。
//  Today 目标卡、目标详情、每周回顾、风险通知、小组件、AI 上下文都从这里取结论，保证全 App 同一个说法。
//
//  按类型取不同观察窗口（拿不准就不说）：
//  - 测量值（体重等）：最近 28 天线性回归斜率；至少 5 条、跨度 ≥21 天且朝目标走
//  - 储蓄：最近完整月份（最多 3 个）的月均变化；至少 2 个完整月
//  - 期内累计（阅读分钟、步数）：本期至今日均；本期已过 ≥3 天
//  - 两点估算（苹果健康体重等无历史序列的来源）：起点到当前；跨度 ≥21 天
//  方案：docs/_common/plans/2026-11-26-目标回声与节奏线/首批实施方案.md 第 4 节
//

import Foundation

/// 推算方式
enum GoalPaceMethod: Equatable, Sendable {
    /// 测量值：points 为逐条观测（日期, 值）
    case measure
    /// 储蓄：monthlyChanges 为起算后每个完整自然月的变化量（旧→新）
    case saving
    /// 期内累计：current 为自 start 起的累计值
    case periodSum
    /// 两点估算：baseline@start 与 current@now
    case twoPoint
    /// 维持型 / 无法推算（睡眠平均、不超过上限等）
    case unsupported
}

/// 速率单位：决定文案说「每天 / 每周 / 每月」
enum GoalPaceRateUnit: Equatable, Sendable {
    case perDay, perWeek, perMonth
}

struct GoalPacePoint: Equatable, Sendable {
    let date: Date
    let value: Double
}

struct GoalPaceInput: Equatable, Sendable {
    var method: GoalPaceMethod
    /// 起算日（基线日 / 目标创建日 / 累计期起点）
    var start: Date
    var baseline: Double?
    var current: Double
    var target: Double
    /// 值越小越好（减重、降体脂）
    var isDecreasing: Bool
    var deadline: Date?
    var now: Date
    var points: [GoalPacePoint] = []
    var monthlyChanges: [Double] = []
    /// 储蓄专用：本月 1 号的数值。推算从这里起算，避免月中发薪 / 大额支出让结论来回翻；
    /// 是否已达成仍看实时 current。
    var savingMonthAnchor: GoalPacePoint? = nil
}

/// 落后时给「调整一下」的两个现成选项
struct GoalPaceAdjustment: Equatable, Sendable {
    /// 目标值不变时，按最近速度推算能达成的日期（速度不朝目标时为 nil）
    let reachableDate: Date?
    /// 截止日不变时，按最近速度推算截止日能到的值
    let valueAtDeadline: Double
}

enum GoalPaceVerdict: Equatable, Sendable {
    /// 能按时（或没有截止日）：eta = 按最近速度推算的达成日
    case onTrack(eta: Date)
    /// 按最近速度截止前完不成：给出需要的速度与最近速度（同一单位、取绝对值）
    case short(needRate: Double, recentRate: Double, unit: GoalPaceRateUnit, adjustment: GoalPaceAdjustment)
    case achieved
    /// 拿不准：不说话（reason 仅供调试与测试）
    case quiet(reason: String)
}

enum GoalPaceJudge {

    static let measureWindowDays = 28
    static let measureMinPoints = 5
    static let minSpanDays = 21
    static let savingMinMonths = 2
    static let savingMaxMonths = 3
    static let periodMinElapsedDays = 3
    static let daysPerMonth = 30.44
    private static let day: TimeInterval = 86_400

    static func judge(_ input: GoalPaceInput) -> GoalPaceVerdict {
        if isAchieved(input) { return .achieved }
        if let deadline = input.deadline, deadline <= input.now { return .quiet(reason: "已过截止日") }
        switch input.method {
        case .measure: return judgeMeasure(input)
        case .saving: return judgeSaving(input)
        case .periodSum: return judgePeriodSum(input)
        case .twoPoint: return judgeTwoPoint(input)
        case .unsupported: return .quiet(reason: "维持型或不可推算")
        }
    }

    /// 兼容既有 GoalMetricForecast 的下游（风险通知 / 小组件 / AI 上下文 / Agent 工具）
    static func forecast(from verdict: GoalPaceVerdict, deadline: Date?) -> GoalMetricForecast? {
        switch verdict {
        case .onTrack(let eta):
            return GoalMetricForecast(predictedDate: eta, meetsDeadline: deadline.map { _ in true })
        case .short(_, _, _, let adjustment):
            guard let date = adjustment.reachableDate else { return nil }
            return GoalMetricForecast(predictedDate: date, meetsDeadline: false)
        case .achieved, .quiet:
            return nil
        }
    }

    // MARK: - 各类型

    private static func judgeMeasure(_ input: GoalPaceInput) -> GoalPaceVerdict {
        let windowStart = input.now.addingTimeInterval(-Double(measureWindowDays) * day)
        let recent = input.points.filter { $0.date >= windowStart && $0.date <= input.now }.sorted { $0.date < $1.date }
        guard recent.count >= measureMinPoints,
              let first = recent.first, let last = recent.last,
              last.date.timeIntervalSince(first.date) >= Double(minSpanDays) * day else {
            return .quiet(reason: "记录不足：\(recent.count) 条")
        }
        guard let slopePerDay = regressionSlopePerDay(recent) else { return .quiet(reason: "无法拟合") }
        return conclude(input, ratePerDay: slopePerDay, unit: .perWeek)
    }

    private static func judgeSaving(_ input: GoalPaceInput) -> GoalPaceVerdict {
        guard input.monthlyChanges.count >= savingMinMonths else {
            return .quiet(reason: "完整月不足：\(input.monthlyChanges.count)")
        }
        let used = input.monthlyChanges.suffix(savingMaxMonths)
        let monthly = used.reduce(0, +) / Double(used.count)
        var projected = input
        if let anchor = input.savingMonthAnchor {
            projected.current = anchor.value
            projected.now = anchor.date
        }
        return conclude(projected, ratePerDay: monthly / daysPerMonth, unit: .perMonth)
    }

    private static func judgePeriodSum(_ input: GoalPaceInput) -> GoalPaceVerdict {
        let elapsed = input.now.timeIntervalSince(input.start) / day
        guard elapsed >= Double(periodMinElapsedDays) else { return .quiet(reason: "本期刚开始") }
        let accumulated = input.current - (input.baseline ?? 0)
        return conclude(input, ratePerDay: accumulated / elapsed, unit: .perDay)
    }

    private static func judgeTwoPoint(_ input: GoalPaceInput) -> GoalPaceVerdict {
        guard let baseline = input.baseline else { return .quiet(reason: "没有起点") }
        let elapsed = input.now.timeIntervalSince(input.start) / day
        guard elapsed >= Double(minSpanDays) else { return .quiet(reason: "跨度不足") }
        let unit: GoalPaceRateUnit = input.isDecreasing || input.target < baseline ? .perWeek : .perDay
        return conclude(input, ratePerDay: (input.current - baseline) / elapsed, unit: unit)
    }

    // MARK: - 共同结论

    /// ratePerDay：带符号的每日变化
    private static func conclude(_ input: GoalPaceInput, ratePerDay: Double, unit: GoalPaceRateUnit) -> GoalPaceVerdict {
        let remain = input.target - input.current
        guard ratePerDay.isFinite, abs(ratePerDay) > 1e-9, (ratePerDay > 0) == (remain > 0) else {
            return .quiet(reason: "最近没有朝目标走")
        }
        let eta = input.now.addingTimeInterval(remain / ratePerDay * day)
        guard let deadline = input.deadline else { return .onTrack(eta: eta) }
        if eta <= deadline { return .onTrack(eta: eta) }
        let daysLeft = deadline.timeIntervalSince(input.now) / day
        let factor = unitDays(unit)
        return .short(
            needRate: abs(remain) / daysLeft * factor,
            recentRate: abs(ratePerDay) * factor,
            unit: unit,
            adjustment: GoalPaceAdjustment(reachableDate: eta, valueAtDeadline: input.current + ratePerDay * daysLeft)
        )
    }

    private static func isAchieved(_ input: GoalPaceInput) -> Bool {
        let decreasing = input.isDecreasing || (input.baseline.map { input.target < $0 } ?? false)
        return decreasing ? input.current <= input.target : input.current >= input.target
    }

    private static func unitDays(_ unit: GoalPaceRateUnit) -> Double {
        switch unit {
        case .perDay: return 1
        case .perWeek: return 7
        case .perMonth: return daysPerMonth
        }
    }

    /// 最小二乘斜率（每天）；所有点同一时刻时返回 nil
    static func regressionSlopePerDay(_ points: [GoalPacePoint]) -> Double? {
        guard let origin = points.first?.date, points.count >= 2 else { return nil }
        let xs = points.map { $0.date.timeIntervalSince(origin) / day }
        let ys = points.map(\.value)
        let meanX = xs.reduce(0, +) / Double(xs.count)
        let meanY = ys.reduce(0, +) / Double(ys.count)
        var numerator = 0.0, denominator = 0.0
        for (x, y) in zip(xs, ys) {
            numerator += (x - meanX) * (y - meanY)
            denominator += (x - meanX) * (x - meanX)
        }
        return denominator > 0 ? numerator / denominator : nil
    }
}
