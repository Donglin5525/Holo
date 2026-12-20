//
//  FinanceTagAnalysisSection.swift
//  Holo
//
//  统计页「标签」页签：上下两段「对象」「标签」（2026-12-19 原型 ①）
//  - 每段：标题 + 右侧小结 → 覆盖进度条 → 一句说明 → 按净额排行 → 段末「没有标」一行
//  - 占比分母统一是本期总支出（统计口径，受全局筛选影响）；一笔账带多个标签时每个标签各算一次
//  - 点行以推入方式打开明细：上报给 FinanceAnalysisView 统一渲染推入层
//

import SwiftUI

struct FinanceTagAnalysisSection: View {
    @ObservedObject var state: FinanceAnalysisState
    /// 点排行行 / 「没有标」行：上报给分析页统一渲染推入明细
    var onOpenDetail: (FinanceTagDetailTarget) -> Void

    /// 排行数据：各对象 / 标签的本期净支出（随时间范围与全局筛选重取）
    @State private var stats: [FinanceTagStat] = []

    /// 两段的种类（rawValue 同时用作无障碍标识后缀）
    private enum FinanceTagRankKind: String {
        case object
        case tag

        var title: String {
            switch self {
            case .object: return String(localized: "对象")
            case .tag: return String(localized: "标签")
            }
        }

        /// 小结的前半句：「标了对象 ¥20,185 · 60%」
        var coveredLabel: String {
            switch self {
            case .object: return String(localized: "标了对象")
            case .tag: return String(localized: "至少带一个标签")
            }
        }

        /// 段内说明：占比的分母与「各算一次」的口径
        var note: String {
            switch self {
            case .object:
                return String(localized: "占比按本期总支出来算。一笔账同时标了几个对象时，会在每个对象里各算一次。")
            case .tag:
                return String(localized: "占比按本期总支出来算。一笔账可以带多个标签，会在每个标签里各算一次，所以各行加起来会超过 100%。")
            }
        }

        /// 段末「没有标」那一行打开的明细
        var untaggedTarget: FinanceTagDetailTarget {
            self == .object ? .noObject : .noTag
        }

        /// 本期一笔都没标过时的提示
        var emptyTip: String {
            switch self {
            case .object: return String(localized: "这个范围内还没有标过「对象」的账。")
            case .tag: return String(localized: "这个范围内还没有标过「标签」的账。")
            }
        }
    }

    /// 两段共用的底数：统计页当前交易集合里的支出侧账单（与汇总卡同口径）
    private struct FinanceTagPeriodBase {
        var hasBills = false
        var totalExpense: Decimal = 0
        /// 标了对象的账：金额合计
        var objectCovered: Decimal = 0
        /// 没有标对象的账：笔数与金额
        var noObjectCount = 0
        var noObjectExpense: Decimal = 0
        /// 至少带一个标签的账：金额合计
        var tagCovered: Decimal = 0
        /// 没有带标签的账：笔数与金额
        var noTagCount = 0
        var noTagExpense: Decimal = 0
    }

    var body: some View {
        let period = makePeriod()
        VStack(alignment: .leading, spacing: 0) {
            if period.hasBills {
                section(.object, period: period)
                HoloHairlineDivider()
                section(.tag, period: period)
            } else {
                tip(String(localized: "当前筛选条件下没有账单"))
                    .padding(.top, 20)
            }
        }
        .onAppear { reload() }
        .onChange(of: state.currentDateRange.start) { _, _ in reload() }
        .onChange(of: state.currentDateRange.end) { _, _ in reload() }
        .onChange(of: state.globalFilter.statisticsScope) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeTagsDidChange)) { _ in reload() }
    }

    // MARK: - 分段

    private func section(_ kind: FinanceTagRankKind, period: FinanceTagPeriodBase) -> some View {
        let isObject = kind == .object
        let rows = stats.filter { $0.isObject == isObject }
        let covered = isObject ? period.objectCovered : period.tagCovered
        let untaggedCount = isObject ? period.noObjectCount : period.noTagCount
        let untaggedExpense = isObject ? period.noObjectExpense : period.noTagExpense
        let coveredPercent = Self.percent(covered, of: period.totalExpense)

        return VStack(alignment: .leading, spacing: 0) {
            // 标题行：左标题，右小结
            HStack(alignment: .firstTextBaseline) {
                Text(kind.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Text("\(kind.coveredLabel) \(Self.money(covered)) · \(coveredPercent)%")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
            }
            .padding(.top, 14)
            .padding(.bottom, 10)

            coverBar(coveredPercent: coveredPercent)
                .padding(.top, 8)

            Text(kind.note)
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
                .padding(.top, 8)

            if rows.isEmpty {
                tip(kind.emptyTip)
                    .padding(.top, 12)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                        rankRow(item, index: index, isObject: isObject, totalExpense: period.totalExpense)
                        if index < rows.count - 1 {
                            HoloHairlineDivider(leadingInset: 44)
                        }
                    }
                }
                .padding(.top, 6)

                if untaggedCount > 0 {
                    HoloHairlineDivider()
                    untaggedRow(kind: kind, count: untaggedCount, expense: untaggedExpense, totalExpense: period.totalExpense)
                }
            }
        }
        .accessibilityIdentifier("analysis.tag.section.\(kind.rawValue)")
    }

    /// 10pt 覆盖进度条：已标部分暖墨实色，未标部分内衬底 + 描边，两段之间留 2pt 缝
    private func coverBar(coveredPercent: Int) -> some View {
        GeometryReader { proxy in
            HStack(spacing: 2) {
                if coveredPercent > 0 {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.holoToolText)
                        .frame(width: proxy.size.width * CGFloat(coveredPercent) / 100)
                }
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.holoToolInset)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                    )
            }
        }
        .frame(height: 10)
        .accessibilityElement(children: .ignore)
    }

    /// 排行行（与类别页图例行同一规格）：32pt 圆底 + 名称 / 笔数 / 金额 + 占本期总支出的比例条
    private func rankRow(_ item: FinanceTagStat, index: Int, isObject: Bool, totalExpense: Decimal) -> some View {
        let palette = Color.holoChartCategoryPalette
        let color = palette[index % palette.count]
        let percent = Self.percent(item.netExpense, of: totalExpense)
        return Button {
            onOpenDetail(.tag(item.name))
        } label: {
            HStack(spacing: 12) {
                rankGlyph(color: color, text: isObject ? String(item.name.prefix(1)) : nil)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.name)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                        Text("\(item.count) 笔")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Spacer(minLength: 8)
                        Text(Self.money(item.netExpense))
                            .font(.system(size: 14, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .layoutPriority(1)
                    }

                    HStack(spacing: 10) {
                        HoloHairlineProgressTrack(progress: Double(percent) / 100, tint: color, height: 3)
                        Text("\(percent)%")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .frame(minWidth: 34, alignment: .trailing)
                    }
                }
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 段末「没有标对象的账 / 没有带标签的账」：虚线圆底 + 笔数 / 金额 / 占比，行尾 chevron，可点进明细
    private func untaggedRow(kind: FinanceTagRankKind, count: Int, expense: Decimal, totalExpense: Decimal) -> some View {
        let percent = Self.percent(expense, of: totalExpense)
        return Button {
            onOpenDetail(kind.untaggedTarget)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .strokeBorder(Color.holoToolBorder, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    Image(systemName: "tag")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(kind.untaggedTarget.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                        Text("\(count) 笔")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Spacer(minLength: 8)
                        Text(Self.money(expense))
                            .font(.system(size: 14, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .layoutPriority(1)
                    }

                    HStack(spacing: 10) {
                        HoloHairlineProgressTrack(progress: Double(percent) / 100, tint: .holoChartStone, height: 3)
                        Text("\(percent)%")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .frame(minWidth: 34, alignment: .trailing)
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.leading, 2)
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("analysis.tag.untagged.\(kind.rawValue)")
    }

    /// 32pt 圆底：类别色 13% 底 + 同色内描边；对象放名字首字，标签放 tag 图标
    private func rankGlyph(color: Color, text: String?) -> some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.13))
            Circle()
                .strokeBorder(color.opacity(0.7), lineWidth: 1.5)
            if let text {
                Text(text)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
            } else {
                Image(systemName: "tag")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoToolText)
            }
        }
        .frame(width: 32, height: 32)
    }

    /// 提示块：内衬底小圆角
    private func tip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .lineSpacing(5)
            .foregroundStyle(Color.holoToolTextSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.holoToolInset)
            )
    }

    // MARK: - 取数与换算

    private func reload() {
        let (start, end) = state.currentDateRange
        stats = FinanceTagRepository.shared.tagStats(
            in: start...end,
            scope: state.globalFilter.statisticsScope
        )
    }

    /// 从统计页当前交易集合算两段的底数。统计口径：不含对账调整流水，退款笔按负支出冲减、不计笔数
    private func makePeriod() -> FinanceTagPeriodBase {
        let objectNames = FinanceTagRepository.shared.objectTagNames
        var period = FinanceTagPeriodBase()
        period.hasBills = !state.transactions.isEmpty
        for tx in state.transactions {
            guard !tx.isReconciliationAdjustment, tx.statisticsType == .expense else { continue }
            let tags = tx.tags ?? []
            let amount = tx.statisticsAmount
            period.totalExpense += amount

            if objectNames.isDisjoint(with: tags) {
                period.noObjectExpense += amount
                if !tx.isRefund { period.noObjectCount += 1 }
            } else {
                period.objectCovered += amount
            }

            if tags.allSatisfy({ objectNames.contains($0) }) {
                period.noTagExpense += amount
                if !tx.isRefund { period.noTagCount += 1 }
            } else {
                period.tagCovered += amount
            }
        }
        return period
    }

    /// 占本期总支出的百分比（整数，四舍五入；分母为 0 或净额为负记 0）
    private static func percent(_ amount: Decimal, of total: Decimal) -> Int {
        guard total > 0, amount > 0 else { return 0 }
        let ratio = Double(truncating: (amount / total) as NSDecimalNumber)
        return Int((ratio * 100).rounded())
    }

    /// 金额文案：「¥20,185」（去尾零，退款冲过头也不显示负数）
    private static func money(_ amount: Decimal) -> String {
        NumberFormatter.currencyTrimmed.string(from: max(0, amount) as NSDecimalNumber) ?? "¥0"
    }
}
