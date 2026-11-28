//
//  GoalPaceCopy.swift
//  Holo
//
//  节奏结论 → 一句人话（首批 S2）。Today 目标卡、目标详情、每周回顾共用同一套句式：
//  - 能按时：「照最近 4 周的趋势，能在 3月1日前完成」
//  - 不够：「按时完成需每周减 0.6 kg，近 4 周平均 0.4 kg」（每周回顾用同一句，后接「调整一下」）
//  - 已达成 / 拿不准：不出句子（交给各页面自身的状态显示）
//  不出现「落后 / 领先」等标签；句子都写明「照最近 X」，让用户知道这是推算不是判决。
//

import Foundation

struct GoalPaceSentence: Equatable {
    let text: String
    /// 只有「不够」时提供「调整一下」
    let offersAdjustment: Bool
}

enum GoalPaceCopy {

    static func sentence(verdict: GoalPaceVerdict, input: GoalPaceInput, unit: String?, isMoney: Bool) -> GoalPaceSentence? {
        switch verdict {
        case .onTrack(let eta):
            let label = windowLabel(input)
            if let deadline = input.deadline {
                return GoalPaceSentence(text: String(localized: "\(label)，能在 \(dayText(deadline))前完成"), offersAdjustment: false)
            }
            return GoalPaceSentence(text: String(localized: "\(label)，预计 \(dayText(eta))完成"), offersAdjustment: false)
        case .short(let need, let recent, let rateUnit, _):
            let per = perText(rateUnit)
            if isMoney {
                return GoalPaceSentence(
                    text: String(localized: "按时攒够需\(per) \(money(need, roundUp: true))，\(recentLabel(input)) \(money(recent, roundUp: false))"),
                    offersAdjustment: true)
            }
            let verb = input.method == .periodSum ? "" : (input.isDecreasing ? String(localized: "减") : String(localized: "增"))
            return GoalPaceSentence(
                text: String(localized: "按时完成需\(per)\(verb) \(amount(need, unit: unit, roundUp: true))，\(recentLabel(input)) \(amount(recent, unit: unit, roundUp: false))"),
                offersAdjustment: true)
        case .achieved, .quiet:
            return nil
        }
    }

    // MARK: - 片段

    private static func windowLabel(_ input: GoalPaceInput) -> String {
        switch input.method {
        case .measure: return String(localized: "照最近 4 周的趋势")
        case .saving: return String(localized: "照最近 \(min(input.monthlyChanges.count, GoalPaceJudge.savingMaxMonths)) 个月的节奏")
        case .periodSum: return String(localized: "照目前的节奏")
        case .twoPoint, .unsupported: return String(localized: "照目前的进度")
        }
    }

    private static func recentLabel(_ input: GoalPaceInput) -> String {
        switch input.method {
        case .measure: return String(localized: "近 4 周平均")
        case .saving: return String(localized: "近 \(min(input.monthlyChanges.count, GoalPaceJudge.savingMaxMonths)) 个月平均")
        case .periodSum: return String(localized: "目前日均")
        case .twoPoint, .unsupported: return String(localized: "目前平均")
        }
    }

    private static func perText(_ unit: GoalPaceRateUnit) -> String {
        switch unit {
        case .perDay: return String(localized: "每天")
        case .perWeek: return String(localized: "每周")
        case .perMonth: return String(localized: "每月")
        }
    }

    /// ≥10 取整（需要的量向上取整，最近的量四舍五入），<10 保留一位小数
    static func amount(_ value: Double, unit: String?, roundUp: Bool) -> String {
        let rounded: Double
        if value >= 10 {
            rounded = roundUp ? value.rounded(.up) : value.rounded()
        } else {
            rounded = roundUp ? (value * 10).rounded(.up) / 10 : (value * 10).rounded() / 10
        }
        let unitText = unit.flatMap { $0.isEmpty ? nil : " " + $0 } ?? ""
        return GoalMetricEvaluator.formatValue(rounded) + unitText
    }

    /// 金额按百元取整：需要的向上取、最近的四舍五入
    static func money(_ value: Double, roundUp: Bool) -> String {
        let hundreds = value / 100
        let rounded = (roundUp ? hundreds.rounded(.up) : hundreds.rounded()) * 100
        return NumberFormatter.currencyTrimmed.string(from: NSNumber(value: rounded)) ?? "¥\(Int(rounded))"
    }

    static func dayText(_ date: Date) -> String {
        GoalMetricEvaluator.displayDateFormatter.string(from: date)
    }
}
