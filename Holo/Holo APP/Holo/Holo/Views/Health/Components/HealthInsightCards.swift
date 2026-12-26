//
//  HealthInsightCards.swift
//  Holo
//
//  健康页周期段的 AI 洞察卡组。
//  口径来源：2026-11-10 健康页方案 A 拍板③（洞察卡挪到趋势之后、只在有真结论时出现）
//  + 2026-11-11 周期洞察整改（周期洞察卡拆出日期流原地不动、卡头带真实日期范围徽章）。
//  - 挂在周期段，不随切日滑动——「不动」本身说明它是跨天的全局观察；
//  - 有真结论才出对应的卡：核心洞察卡 / 生活闭环卡，点卡或点行打开「为什么这么说」依据弹层；
//  - 尚无结论时只出一张「HOLO 洞察」卡，一句话说清现状（分析中 / 数据不足 / 没完成 / 没发现），
//    不放转圈——「分析中」只跟生成任务的真实在飞状态绑定，任务一结束必离开该态；
//  - 用户未授权 AI 数据处理时整组不出现。
//  进页触发（播种缓存 + 发起按需生成）由健康页持有并在页面出现时调用：本卡组在首屏折叠线以下，
//  挂在卡组自己的出现回调上要等滚到可见才触发（2026-12-25 模拟器实测），这里只负责展示。
//

import SwiftUI

struct HealthInsightCards: View {
    /// 页面状态，由健康页持有并负责 load()
    let viewModel: HealthInsightViewModel
    /// 点开的洞察（核心洞察或生活闭环行），非空时弹依据层
    @State private var presentedInsight: GeneratedHealthInsight?
    /// AI 数据处理授权：需直接观察，用户在设置里改完后这里才会即时响应
    @ObservedObject private var consent = HoloAIDataProcessingConsent.shared
    /// 切天横滑的实时手势标记：快速轻扫时抑制点击，防误触进弹层
    @Environment(\.daySwipeGestureState) private var daySwipeState

    /// 核心洞察标题字号（衬线，与页内卡片标题同为 17pt 档）
    private static let titleSize: CGFloat = 17

    var body: some View {
        cards
            .onReceive(NotificationCenter.default.publisher(for: .holoAIDataProcessingConsentDidChange)) { _ in
                // 用户刚打开 AI 数据处理：立即补跑一次，不用等下次进页
                if consent.isGranted {
                    viewModel.load()
                }
            }
            .sheet(item: $presentedInsight) { insight in
                HealthInsightEvidenceSheet(
                    insight: insight,
                    evidence: viewModel.snapshot?.evidence ?? [],
                    periodBadgeText: viewModel.periodBadgeText
                )
            }
    }

    // MARK: - 卡组

    @ViewBuilder
    private var cards: some View {
        switch viewModel.displayState(isConsentGranted: consent.isGranted) {
        case .hidden:
            EmptyView()
        case .waiting(let reason):
            statusCard(reason)
        case .content(let core, let loops):
            if let core {
                coreInsightCard(core)
            }
            if !loops.isEmpty {
                lifestyleCard(loops)
            }
        }
    }

    // MARK: - 尚无结论：一张卡说清现状

    private func statusCard(_ reason: HealthInsightWaitReason) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            aiBadge("HOLO 洞察")

            Text(reason.line)
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            // 失败后 30 分钟节流期内不可重试（canRefresh 为假），此时只留「稍后会自动再试」那句话
            if reason == .failed, viewModel.canRefresh() {
                Button {
                    viewModel.refresh()
                } label: {
                    HStack(spacing: HoloSpacing.xs) {
                        Text("重新分析")
                        Text(verbatim: "→")
                    }
                }
                .buttonStyle(.holoGhostAI)
                .accessibilityIdentifier("health.insight.retry")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(HoloSpacing.md)
        .holoSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("health.insight.status")
    }

    // MARK: - 核心洞察卡

    private func coreInsightCard(_ insight: GeneratedHealthInsight) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            insightHeader(badgeText: viewModel.periodBadgeText)

            // 洞察标题是「讲话」的地方：用随包衬线体（设计规范 2026-11-24 双轨排印）
            Text(insight.title)
                .font(.holoEditorialSerif(size: Self.titleSize, bold: true))
                .foregroundStyle(Color.holoToolText)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            Text(insight.summary)
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            HoloHairlineDivider()

            footerLink(detail: String(localized: "证据 · \(evidenceCount(for: insight)) 条"))
        }
        .padding(HoloSpacing.md)
        .holoSurface()
        .contentShape(Rectangle())
        .onTapGesture { open(insight) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("health.insight.core")
    }

    /// 这条洞察引用到的证据条数（与依据弹层同一口径：只数快照里真实存在的证据）
    private func evidenceCount(for insight: GeneratedHealthInsight) -> Int {
        let evidenceIDs = Set(insight.evidenceIds)
        return (viewModel.snapshot?.evidence ?? []).filter { evidenceIDs.contains($0.id) }.count
    }

    // MARK: - 生活闭环卡

    private func lifestyleCard(_ loops: [GeneratedHealthInsight]) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text("生活闭环")
                    .holoText(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.holoToolText)
                    .layoutPriority(1)
                Spacer()
                Text("近 \(periodDays) 天 · \(loops.count) 条关联")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            VStack(spacing: 0) {
                ForEach(Array(loops.enumerated()), id: \.offset) { index, loop in
                    loopRow(loop)
                    if index < loops.count - 1 {
                        HoloHairlineDivider()
                    }
                }
            }
        }
        .padding(HoloSpacing.md)
        .holoSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("health.insight.loops")
    }

    /// 闭环行：纯文字 + 右侧箭头，整行可点开依据（不给每行配图标方块，设计规范「图标克制」）
    private func loopRow(_ loop: GeneratedHealthInsight) -> some View {
        HStack(alignment: .center, spacing: HoloSpacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                Text(loop.title)
                    .holoText(.supporting)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)
                Text(loop.summary)
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .holoIconSize(.xs, weight: .semibold)
                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.5))
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .onTapGesture { open(loop) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// 洞察窗口天数：快照 period 的真实天数，无快照时退回固定窗口
    private var periodDays: Int {
        viewModel.snapshot?.period.days ?? HealthThresholds.insightWindowDays
    }

    // MARK: - 共用部件

    /// 卡头：AI 标识 + 周期徽章（右对齐）；一行放不下时徽章降级到第二行
    @ViewBuilder
    private func insightHeader(badgeText: String?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: HoloSpacing.sm) {
                aiBadge("HOLO 洞察")
                if let badgeText {
                    HealthInsightPeriodBadge(text: badgeText)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                aiBadge("HOLO 洞察")
                if let badgeText {
                    HealthInsightPeriodBadge(text: badgeText)
                }
            }
        }
    }

    private func aiBadge(_ title: LocalizedStringKey) -> some View {
        HoloAIBadge(title: title)
            .fixedSize(horizontal: true, vertical: false)
    }

    /// 卡内「可点开」尾行：说明 + 右侧箭头，与页内作息回顾卡的「查看依据」同款
    private func footerLink(detail: String) -> some View {
        HStack(spacing: HoloSpacing.xs) {
            Text(detail)
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
            Spacer()
            Image(systemName: "chevron.right")
                .holoIconSize(.xs, weight: .semibold)
                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.5))
        }
    }

    private func open(_ insight: GeneratedHealthInsight) {
        guard daySwipeState?.isSwiping != true else { return }
        presentedInsight = insight
    }
}

/// 洞察周期徽章「近 N 天 · 起日–止日」：洞察卡头与「为什么这么说」弹层同款。
struct HealthInsightPeriodBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(.caption2, weight: .medium))
            .foregroundStyle(Color.holoAI)
            .padding(.horizontal, HoloSpacing.sm)
            .padding(.vertical, 3)
            .background(Color.holoAI.opacity(0.10))
            .clipShape(Capsule())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}
