//
//  HealthSleepScoreRow.swift
//  Holo
//
//  主睡眠评分行（睡眠详情 · 时长目标进度条下方）。
//  有分：标题行 + 一句摘要，点按就地展开复算（基础 / 清醒 / 合计）；
//  无分：同位置展示原因，不给灰色 0 分。文字优先，分数不用红绿定性。
//  规则真源：Models/HealthSleepScore.swift；文案真源：方案 §3、§5。
//

import SwiftUI

extension HealthSleepScore.UnavailableReason {

    /// 详情页：评分行同位置展示的原因
    var text: String {
        switch self {
        case .sourceConflict: String(localized: "设备记录不一致，请查看来源与状态")
        case .mainAmbiguous: String(localized: "两段睡眠时长接近，暂不区分主睡眠")
        case .mainTooShort: String(localized: "只记录到较短的睡眠，暂未评分")
        case .possiblyIncomplete: String(localized: "记录可能不完整，暂未评分")
        case .wakeUnobservable: String(localized: "无法判断中途清醒情况")
        case .unreliableCoverage: String(localized: "中间有一段缺少可靠记录")
        }
    }

    /// 今日看板：一行放得下的短原因
    var shortText: String {
        switch self {
        case .sourceConflict: String(localized: "设备记录不一致")
        case .mainAmbiguous: String(localized: "两段睡眠相近")
        case .mainTooShort: String(localized: "睡眠较短，暂未评分")
        case .possiblyIncomplete: String(localized: "记录可能不完整")
        case .wakeUnobservable: String(localized: "无法判断中途清醒")
        case .unreliableCoverage: String(localized: "记录有缺口")
        }
    }
}

enum HealthSleepScoreText {

    /// 秒 → 本地化时长。秒位非零时显示到秒：展开复算时整分钟代入会算出不同分数，不能被显示掩盖。
    static func durationText(seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded()), 0)
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let secs = total % 60
        if hours > 0, minutes > 0 {
            if secs > 0 { return String(localized: "\(hours)小时\(minutes)分\(secs)秒") }
            return String(localized: "\(hours)小时\(minutes)分")
        }
        if hours > 0 {
            if secs > 0 { return String(localized: "\(hours)小时\(secs)秒") }
            return String(localized: "\(hours)小时")
        }
        if minutes > 0 {
            if secs > 0 { return String(localized: "\(minutes)分钟\(secs)秒") }
            return String(localized: "\(minutes)分钟")
        }
        return String(localized: "\(secs)秒")
    }

    /// 「主睡眠 7小时42分，中途清醒 18分钟」；完整分期内没有清醒记录时如实说记录到的情况
    static func summaryText(for scored: HealthSleepScore.Scored) -> String {
        let asleep = durationText(seconds: scored.asleepSeconds)
        let asleepText = String(localized: "主睡眠 \(asleep)")
        if scored.awakeSeconds > 0 {
            return String(localized: "\(asleepText)，中途清醒 \(durationText(seconds: scored.awakeSeconds))")
        }
        return String(localized: "\(asleepText)，完整分期内未记录到中途清醒")
    }
}

struct HealthSleepScoreRow: View {
    let outcome: HealthSleepScore.Outcome
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            header

            if case .scored(let scored) = outcome, isExpanded {
                breakdown(scored)
                    .transition(.opacity)
            }

            Text("入睡早晚、小睡和深睡占比不计分")
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, HoloSpacing.sm)
    }

    /// 标题行 + 摘要句。有分时整行可点按展开；无分时只是说明，不摆可点的样子。
    private var header: some View {
        let content = VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.sm) {
                Text("主睡眠评分")
                    .holoText(.body)
                    .foregroundStyle(Color.holoToolText)
                Spacer(minLength: HoloSpacing.sm)
                trailing
            }
            summary
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())

        return Group {
            if case .scored = outcome {
                Button {
                    withAnimation(HoloAnimation.standard) { isExpanded.toggle() }
                } label: { content }
                .buttonStyle(.plain)
            } else {
                content
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isExpandable ? (isExpanded ? String(localized: "已展开") : String(localized: "已收起")) : "")
        .accessibilityHint(isExpandable ? String(localized: "展开查看计算依据") : "")
    }

    @ViewBuilder
    private var trailing: some View {
        if case .scored(let scored) = outcome {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(scored.total)分")
                    .holoText(.sectionTitle)
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolText)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
        } else {
            Text("暂未评分")
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)
        }
    }

    private var summary: some View {
        Text(summaryText)
            .holoText(.supporting)
            .monospacedDigit()
            .foregroundStyle(Color.holoToolTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 展开后的复算：基础、扣分、合计各占一行，数值与规则一一对应
    private func breakdown(_ scored: HealthSleepScore.Scored) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HoloHairlineDivider()
                .padding(.vertical, HoloSpacing.xs)
            breakdownRow(title: String(localized: "时长基础"), detail: String(localized: "主睡眠 \(HealthSleepScoreText.durationText(seconds: scored.asleepSeconds)) / 目标 \(HealthSleepScoreText.durationText(seconds: scored.goalSeconds))"), value: String(localized: "\(scored.durationPoints)分"))
            breakdownRow(title: String(localized: "中途清醒"), detail: scored.awakeSeconds > 0
                            ? String(localized: "清醒 \(HealthSleepScoreText.durationText(seconds: scored.awakeSeconds)) · 前 10 分钟不扣，之后每 2 分钟扣 1 分")
                            : String(localized: "完整分期内未记录到中途清醒"),
                         value: String(localized: "−\(scored.awakePenalty)分"))
            breakdownRow(title: String(localized: "合计"), detail: nil, value: String(localized: "\(scored.total)分"))
        }
        .padding(.top, HoloSpacing.xs)
    }

    private func breakdownRow(title: String, detail: String?, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                if let detail {
                    Text(detail)
                        .holoText(.metadata)
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: HoloSpacing.sm)
            Text(value)
                .holoText(.body)
                .monospacedDigit()
                .foregroundStyle(Color.holoToolText)
        }
    }

    private var isExpandable: Bool {
        if case .scored = outcome { return true }
        return false
    }

    private var summaryText: String {
        switch outcome {
        case .scored(let scored): HealthSleepScoreText.summaryText(for: scored)
        case .unavailable(let reason): reason.text
        }
    }

    private var accessibilityLabel: String {
        switch outcome {
        case .scored(let scored):
            return String(localized: "主睡眠评分 \(scored.total) 分。\(HealthSleepScoreText.summaryText(for: scored))")
        case .unavailable(let reason):
            return String(localized: "主睡眠评分暂未评分。\(reason.text)")
        }
    }
}

#Preview {
    struct PreviewWrapper: View {
        @State private var expanded = false
        var body: some View {
            VStack(spacing: 24) {
                HealthSleepScoreRow(
                    outcome: .scored(.init(
                        endDate: Date(), start: Date(), asleepEnd: Date(),
                        asleepSeconds: 462 * 60, awakeSeconds: 18 * 60, goalSeconds: 8 * 3600,
                        durationPoints: 96, awakePenalty: 4, total: 92, version: 1
                    )),
                    isExpanded: $expanded
                )
                HealthSleepScoreRow(outcome: .unavailable(.wakeUnobservable), isExpanded: $expanded)
            }
            .padding(16)
            .holoSurface()
        }
    }
    return PreviewWrapper()
}
