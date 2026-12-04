//
//  PersonalPageSummary.swift
//  Holo
//
//  个人页右侧属性行值与最惨新用户引导句的纯函数计算。
//  不触碰任何 Core Data / 单例，便于单测全量覆盖。
//

import Foundation

nonisolated enum PersonalPageSummary {
    enum GrowthValue: Equatable {
        case hidden
        case empty
        case days(Int)
    }

    static func goalsValue(activeCount: Int) -> String {
        guard activeCount > 0 else { return String(localized: "还没有") }
        return String(localized: "\(activeCount) 个进行中")
    }

    static func memoryValue(automaticEnabled: Bool, assistedEnabled: Bool, inboxSummary: String) -> String {
        guard automaticEnabled || assistedEnabled else {
            return String(localized: "已关闭")
        }
        let trimmed = inboxSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return String(localized: "已开启")
    }

    static func growthValue(recordedDays: Int?) -> GrowthValue {
        guard let recordedDays else { return .hidden }
        guard recordedDays > 0 else { return .empty }
        return .days(recordedDays)
    }

    static func profileValue(hasProfile: Bool) -> String {
        hasProfile ? String(localized: "已填写") : String(localized: "未填写")
    }

    /// 资料行弱化文案：空串、纯空白、兜底代词「你」均视为未设置昵称。
    static func nicknameLine(rawName: String?, fallbackPronoun: String = "你") -> (lead: String, action: String) {
        let trimmed = (rawName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != fallbackPronoun else {
            return (String(localized: "未设置昵称"), String(localized: "去填写"))
        }
        return (trimmed, String(localized: "编辑资料"))
    }

    /// 新用户最惨态底部提示句：昵称未设、活跃目标为 0、无个人档案、记录天数 ≤ 1 同时满足才出现。
    static func showsGrowHint(
        nicknameSet: Bool,
        activeGoalCount: Int,
        hasProfile: Bool,
        recordedDays: Int?
    ) -> Bool {
        !nicknameSet && activeGoalCount == 0 && !hasProfile && (recordedDays ?? 0) <= 1
    }
}
