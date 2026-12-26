//
//  HealthInsightViewModel.swift
//  Holo
//
//  健康洞察 UI 状态（2026-11-09 后台隐性生成改造）：
//  页面只读缓存——打开立即显示缓存/保底文案，生成由 HealthInsightScheduler
//  在后台单飞行完成，页面通过 @Observable 转发实时更新，离开页面不取消生成。
//
//  2026-12-25 接回健康页（东林：「AI 健康洞察需要加上，不是我有意拿掉的」）：
//  11-17 健康分析方案第三步曾让「健康页出现即发起生成」退出，洞察自此既不展示也不再生成；
//  现按 11-10 健康页方案 A / 11-11 周期洞察整改口径接回——页面出现即播种并按需生成，
//  并把快照 + 生成进度推导成单一的展示状态，供周期段洞察卡如实呈现。
//

import SwiftUI

/// 健康页洞察卡的展示状态（由快照 + 生成进度推导，纯函数，便于单测）。
enum HealthInsightDisplayState: Equatable {
    /// 用户未授权 AI 数据处理：整组卡不出现
    case hidden
    /// 尚无可展示的结论：只出一张「HOLO 洞察」卡，一句话说清现状
    case waiting(HealthInsightWaitReason)
    /// 有真结论：核心洞察 / 生活闭环，有哪张出哪张
    case content(core: GeneratedHealthInsight?, loops: [GeneratedHealthInsight])
}

/// 「HOLO 洞察」卡尚无结论时的四种现状。
enum HealthInsightWaitReason: Equatable {
    /// 分析进行中，或刚进页还没开始
    case analyzing
    /// 近 14 天没有睡眠记录，不调模型
    case insufficientData
    /// 最近一次分析没有完成（失败，或失败后的 30 分钟节流期内）
    case failed
    /// 分析完成，但没有通过校验的结论
    case nothingFound

    /// 卡内那句现状说明（复用既有词条，中英均已有译文）
    var line: String {
        switch self {
        case .analyzing:
            return String(localized: "HOLO 正在分析近 \(HealthThresholds.insightWindowDays) 天的记录。")
        case .insufficientData:
            return HealthInsightFallbackBuilder.accumulatingSummary
        case .failed:
            return String(localized: "这次分析没有完成，稍后会自动再试。")
        case .nothingFound:
            return String(localized: "这 14 天没有发现明显的跨域规律。继续记录，HOLO 会持续观察。")
        }
    }
}

@MainActor
@Observable
final class HealthInsightViewModel {

    private let scheduler: HealthInsightScheduler

    /// 页面显示快照：转发单飞行生成器的 @Observable 状态，生成完成即实时更新。
    var snapshot: GeneratedHealthInsightSnapshot? { scheduler.snapshot }

    /// 是否有生成在飞（转发调度器的真实任务状态）。
    var isGenerating: Bool { scheduler.isGenerating }

    init(scheduler: HealthInsightScheduler? = nil) {
        self.scheduler = scheduler ?? .shared
    }

    /// 页面打开：播种只读显示快照（有缓存立即显示）+ 发起后台按需生成（不等待，离开页面不取消）。
    /// 单飞行 + 新鲜度 + 失败节流都在调度器与缓存层兜住，重复调用不会多调模型。
    func load() {
        scheduler.seedSnapshotForDisplay()
        scheduler.recordHealthPageVisit()
        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
    }

    /// 手动刷新：每天 3 次上限（cache 层），绕过新鲜度规则，走单飞行生成器。
    func refresh() {
        scheduler.refreshManually()
    }

    /// 手动刷新是否可用（UI 按钮禁用判断）。
    func canRefresh() -> Bool {
        scheduler.canRefreshManually()
    }

    /// 洞察周期徽章文案「近 N 天 · 起日–止日」（卡头与依据弹层同源）：有快照即有值。
    var periodBadgeText: String? {
        snapshot.map { Self.periodBadgeText(for: $0.period) }
    }

    /// 当前展示状态。授权状态由调用方传入（它存在 ObservableObject 里，需由视图直接观察）。
    func displayState(isConsentGranted: Bool) -> HealthInsightDisplayState {
        Self.resolve(snapshot: snapshot, isGenerating: isGenerating, isConsentGranted: isConsentGranted)
    }

    /// 快照 + 生成进度 → 展示状态。
    /// 顺序：未授权不出现 → 有真结论就显示（刷新在途时也保留旧结论）→ 在途/未播种算分析中 → 按状态说实话。
    /// 本地兜底 core（fallback-core-* 前缀）不是真洞察，不算有结论（11-10 诊断 P0：兜底话与「状态很好」自相矛盾）。
    static func resolve(
        snapshot: GeneratedHealthInsightSnapshot?,
        isGenerating: Bool,
        isConsentGranted: Bool
    ) -> HealthInsightDisplayState {
        guard isConsentGranted else { return .hidden }

        let core = snapshot?.coreInsight.flatMap { HealthInsightFallbackBuilder.isFallbackCore($0) ? nil : $0 }
        let loops = snapshot?.lifestyleLoops ?? []
        if core != nil || !loops.isEmpty {
            return .content(core: core, loops: loops)
        }

        if isGenerating || snapshot == nil {
            return .waiting(.analyzing)
        }

        switch snapshot?.status {
        case .insufficientData:
            return .waiting(.insufficientData)
        case .fresh, .cached:
            // 模型跑过，但没有通过校验的结论
            return .waiting(.nothingFound)
        case .fallback, .generating, .disabled, .none:
            // 无缓存的保底种子，且此刻没有生成在跑：最近一次没跑完（失败 / 后台被系统取消）
            return .waiting(.failed)
        }
    }

    /// 周期徽章文案：日期随 App 语言（MMMd），止日取窗口内最后一天。
    /// 快照 period.end 是开区间上界（明日 0 点），直接格式化会多显示一天。
    /// 跨年窗口起止日都带年份——只给起日带年份会读成「2025年12月30日–1月12日」，止日像在起日之前。
    static func periodBadgeText(
        for period: HealthInsightPeriod,
        locale: Locale = SeedLanguage.current.displayLocale,
        calendar: Calendar = .current
    ) -> String {
        let lastDay = calendar.date(byAdding: .day, value: -1, to: period.end) ?? period.end
        let formatters = HealthInsightBadgeFormatters.formatters(for: locale)
        let crossYear = !calendar.isDate(period.start, equalTo: lastDay, toGranularity: .year)
        let formatter = crossYear ? formatters.crossYear : formatters.day
        let startText = formatter.string(from: period.start)
        let endText = formatter.string(from: lastDay)
        return String(localized: "近 \(period.days) 天 · \(startText)–\(endText)")
    }
}

/// 徽章日期格式器缓存：DateFormatter 创建成本高，卡片 body 在切天动画期间会反复求值，
/// 按 App 语言各缓存一份（同 locales 只建一次）。
@MainActor
private enum HealthInsightBadgeFormatters {

    private static var cache: [String: (day: DateFormatter, crossYear: DateFormatter)] = [:]

    static func formatters(for locale: Locale) -> (day: DateFormatter, crossYear: DateFormatter) {
        if let cached = cache[locale.identifier] {
            return cached
        }
        let made = (day: make(template: "MMMd", locale: locale), crossYear: make(template: "yMMMd", locale: locale))
        cache[locale.identifier] = made
        return made
    }

    private static func make(template: String, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}
