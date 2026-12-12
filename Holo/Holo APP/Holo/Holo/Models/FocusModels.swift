//
//  FocusModels.swift
//  Holo
//
//  专注（番茄钟）模块基础值类型：意向、关联对象、会话快照。
//  纯值类型、无 Core Data / UI 依赖，统计与计时核心都建立在它之上（可直接单测）。
//  方案：docs/habits/plans/2026-12-04-专注模块实施方案.md
//

import Foundation

/// 专注意向（产品口径 2026-12-04：原称「皮肤」，改称「意向」）。
/// 只决定「专注中」界面与开始页预览的样子，不进统计。
nonisolated enum FocusTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case incense
    case moon
    case ink
    case tide
    case ring

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .incense: return String(localized: "线香")
        case .moon: return String(localized: "月相")
        case .ink: return String(localized: "墨晕")
        case .tide: return String(localized: "潮汐")
        case .ring: return String(localized: "年轮")
        }
    }

    /// 一句话说明（开始页与弹层里，帮用户知道这款意向是什么）
    var blurb: String {
        switch self {
        case .incense: return String(localized: "一炷香慢慢烧短，灰落下来")
        case .moon: return String(localized: "月亮从新月走到满月")
        case .ink: return String(localized: "一滴墨在宣纸上慢慢晕开")
        case .tide: return String(localized: "水位缓缓涨起，休息时退潮")
        case .ring: return String(localized: "一圈年轮慢慢长满")
        }
    }

    /// 单次专注的叫法（专注中副标题）
    var unitName: String {
        switch self {
        case .incense: return String(localized: "一炷香")
        case .moon: return String(localized: "一轮月盈")
        case .ink: return String(localized: "一滴墨")
        case .tide: return String(localized: "一次涨潮")
        case .ring: return String(localized: "长一圈")
        }
    }

    /// 完成时的一行安静的字（不用庆祝腔）
    var doneTitle: String {
        switch self {
        case .incense: return String(localized: "一炷香燃尽")
        case .moon: return String(localized: "月圆了")
        case .ink: return String(localized: "墨晕开了")
        case .tide: return String(localized: "潮涨满了")
        case .ring: return String(localized: "年轮合上了")
        }
    }

    /// 放下时的说明（不惩罚，只是一个缺口）
    var gaveTitle: String {
        switch self {
        case .incense: return String(localized: "香熄了")
        case .moon: return String(localized: "月未满")
        case .ink: return String(localized: "墨未干")
        case .tide: return String(localized: "潮退了")
        case .ring: return String(localized: "这圈没合上")
        }
    }

    /// 无法识别的存量值回退到月相
    static func resolve(_ raw: String?) -> FocusTheme {
        raw.flatMap(FocusTheme.init(rawValue:)) ?? .moon
    }
}

/// 专注关联对象类别
nonisolated enum FocusBindingKind: String, Codable, Sendable {
    case none = ""
    case habit
    case task
}

/// 专注关联对象（逻辑外键 + 标题快照；对象被删后记录仍可展示）
nonisolated struct FocusBinding: Codable, Equatable, Hashable, Sendable {
    var kind: FocusBindingKind
    var id: UUID?
    var title: String?

    static let none = FocusBinding(kind: .none, id: nil, title: nil)

    static func habit(id: UUID, title: String) -> FocusBinding {
        FocusBinding(kind: .habit, id: id, title: title)
    }

    static func task(id: UUID, title: String) -> FocusBinding {
        FocusBinding(kind: .task, id: id, title: title)
    }

    var isBound: Bool { kind != .none && id != nil }

    /// 列表 ForEach 用的稳定标识（`id` 是业务外键，且可能为空）
    var listID: String { "\(kind.rawValue):\(id?.uuidString ?? "-")" }

    /// 是否指向同一对象（标题快照不参与比较）
    func isSameTarget(as other: FocusBinding) -> Bool {
        kind == other.kind && id == other.id
    }
}

/// 一次专注的值类型快照（统计层只认它，不碰 Core Data）
nonisolated struct FocusSessionSnapshot: Equatable, Identifiable, Sendable {
    var id: UUID
    var startedAt: Date
    var plannedSeconds: Int
    var spentSeconds: Int
    var completed: Bool
    var binding: FocusBinding
    var theme: FocusTheme

    /// 完成的专注按计划时长计；放下的不计入专注时长
    var countedMinutes: Int { completed ? plannedSeconds / 60 : 0 }
}
