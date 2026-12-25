import SwiftUI

// 「一个发现」洞察展示（方向 A · 纸本手札 · 2026-12-14 东林拍板原型 1:1 落实）：
// - 无外层白卡，直接落在纸底（holoToolBackground）；
// - 顶行单行轻眉标（领域 × 领域 · 今日 + 右侧额度）；
// - 24pt 刊物衬线大标题（HoloNoteSerif）+ 舒展正文；
// - 一体式浅暖依据抽屉（标题栏 + 细线分隔行 + 白底微框模块标签 + 深墨正文）；
// - 底部单行轻反馈（左侧朱砂胶囊「对，记住」，右侧两枚轻文字键「不太准确 / 放一放」）。
struct DiscoveryInsightCardView: View {
    let card: DiscoveryTopicStore.QueuedCard
    var quotaTrailing: String? = nil
    @Binding var showsEvidence: Bool
    let isDisabled: Bool
    let onConfirm: () -> Void
    let onInaccurate: () -> Void
    let onDefer: () -> Void

    static let domainTitles: [String: String] = [
        "finance": "财务", "health": "健康", "habit": "习惯",
        "thought": "想法", "task": "任务", "goal": "目标", "profile": "画像",
        "conversation": "对话",
    ]

    static let domainSymbols: [String: String] = [
        "finance": "creditcard.circle",
        "health": "heart.text.square",
        "habit": "checkmark.seal",
        "thought": "lightbulb",
        "task": "checklist",
        "goal": "target",
        "profile": "person.crop.circle",
        "conversation": "bubble.left",
    ]

    private var domains: [String] {
        (card.sourceDomains ?? []).filter { Self.domainTitles[$0] != nil }
    }

    private var domainEyebrow: String {
        let joined = domains.map { Self.domainTitles[$0] ?? $0 }.joined(separator: " × ")
        return joined.isEmpty ? "今日发现" : "\(joined) · 今日"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 1. 单行轻眉标（领域 × 领域 · 今日 + 额度）
            HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.sm) {
                Text(domainEyebrow)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                Spacer(minLength: HoloSpacing.sm)
                if let quotaTrailing {
                    Text(quotaTrailing)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)

            // 2. 刊物衬线大标题（原型 24px → 24pt 固定字号）
            Text(card.title)
                .font(.holoEditorialSerifFixed(size: 24, bold: true))
                .foregroundStyle(Color.holoToolText)
                .lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)

            // 3. 舒展洞察正文
            Text(card.body)
                .font(.system(size: 15.5))
                .foregroundStyle(Color.holoToolText)
                .lineSpacing(7)
                .fixedSize(horizontal: false, vertical: true)

            // 4. 一体式浅暖依据抽屉
            evidenceDrawer

            // 5. 轻提问 / 可选小动作
            if let prompt = card.prompt, !prompt.isEmpty {
                Text(prompt)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 6. 单行轻反馈（左主右轻，一页一橙）
            actionBar
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.discovery.insight.card")
    }

    // MARK: - 一体式浅暖依据抽屉（层级清晰：正文 > 证据块 > 单条依据）

    @ViewBuilder
    private var evidenceDrawer: some View {
        let lines = card.evidenceLines ?? []
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(HoloAnimation.replayReveal) { showsEvidence.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text("Holo 是怎么看出来的")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolText)
                        Text("· \(lines.count) 条记录")
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
                        Spacer(minLength: HoloSpacing.xs)
                        HStack(spacing: 4) {
                            Text(showsEvidence ? "收起" : "展开")
                                .font(.system(size: 12, weight: .medium))
                            Image(systemName: showsEvidence ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(Color.holoToolTextSecondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.discovery.insight.evidenceToggle")

                if showsEvidence {
                    HoloHairlineDivider()
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            if index > 0 {
                                HoloHairlineDivider()
                            }
                            let domainKey = card.evidenceDomains?.safe(at: index) ?? ""
                            let domainLabel = Self.domainTitles[domainKey] ?? "记录"
                            HStack(alignment: .top, spacing: 10) {
                                Text(domainLabel)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.holoToolTextSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(Color.holoToolSurface)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                                    )
                                    .padding(.top, 1)
                                Text(line)
                                    .font(.system(size: 13))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.holoToolText)
                                    .lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 10)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.holoToolInset)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
            )
        }
    }

    // MARK: - 单行轻反馈（左侧朱砂主按钮 + 右侧轻文字操作）

    private var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: HoloSpacing.sm) {
                confirmButton
                Spacer(minLength: HoloSpacing.xs)
                secondaryActions
            }
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                confirmButton
                secondaryActions
            }
        }
        .disabled(isDisabled)
        .accessibilityElement(children: .contain)
    }

    private var confirmButton: some View {
        Button(action: onConfirm) {
            Text(HoloMemoryActionCopy.confirm)
                .lineLimit(1)
        }
        .buttonStyle(.holoPrimary)
        .accessibilityIdentifier("chat.discovery.insight.confirm")
    }

    private var secondaryActions: some View {
        HStack(spacing: 4) {
            Button(action: onInaccurate) {
                Text(HoloMemoryActionCopy.inaccurate)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityIdentifier("chat.discovery.insight.inaccurate")

            Button(action: onDefer) {
                Text("放一放")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityIdentifier("chat.discovery.insight.defer")
        }
    }
}

private extension Array {
    func safe(at index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - 撞墙 / Holo 还注意到的事（方向 A · 无卡纸本）

enum DiscoveryWallState: Equatable {
    case freeWalled(clues: [DiscoveryTeaserClue], resetText: String)
    case plusExhausted(limit: Int, resetText: String)
    case plusPickable(clues: [DiscoveryTeaserClue], remaining: Int, pickingId: String?)
    case syncing
}

struct DiscoveryQuotaWallCard: View {
    let state: DiscoveryWallState
    let onLearnPlus: () -> Void
    let onPick: (DiscoveryTeaserClue) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.discovery.insight.quotaWall")
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .freeWalled(let clues, let resetText):
            freeWalled(clues: clues, resetText: resetText)
        case .plusExhausted(let limit, let resetText):
            VStack(alignment: .leading, spacing: 10) {
                Text("这周的 \(limit) 件都看完了")
                    .font(.holoEditorialSerifFixed(size: 21, bold: true))
                    .foregroundStyle(Color.holoToolText)
                Text("\(resetText)之后，Holo 会接着帮你看。")
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineSpacing(5)
            }
        case .plusPickable(let clues, let remaining, let pickingId):
            HStack {
                Text("Holo 还注意到的事")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Text("本周还能看 \(remaining) 件")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.8))
            }
            Text("挑一件，让 Holo 先帮你细看")
                .font(.holoEditorialSerifFixed(size: 21, bold: true))
                .foregroundStyle(Color.holoToolText)
            VStack(spacing: 0) {
                ForEach(Array(clues.enumerated()), id: \.element.id) { index, clue in
                    if index > 0 { HoloHairlineDivider() }
                    clueRow(clue, trailing: pickButton(clue, pickingId: pickingId))
                }
            }
        case .syncing:
            Text("会员状态还在同步，过几分钟再打开看看。")
                .font(.system(size: 14.5))
                .foregroundStyle(Color.holoToolTextSecondary)
        }
    }
}

private extension DiscoveryQuotaWallCard {

    @ViewBuilder
    func freeWalled(clues: [DiscoveryTeaserClue], resetText: String) -> some View {
        HStack {
            Text("这周的发现你已经看过了")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
            Spacer()
            plusCoinEmblem(size: 24)
        }
        if clues.isEmpty {
            Text("开通 Plus，每周最多 \(DiscoveryPlusCopy.plusWeeklyLimit) 件")
                .font(.holoEditorialSerifFixed(size: 21, bold: true))
                .foregroundStyle(Color.holoToolText)
        } else {
            Text("Holo 还注意到 \(clues.count) 件事，先帮你记着")
                .font(.holoEditorialSerifFixed(size: 21, bold: true))
                .foregroundStyle(Color.holoToolText)
            VStack(spacing: 0) {
                ForEach(Array(clues.enumerated()), id: \.element.id) { index, clue in
                    if index > 0 { HoloHairlineDivider() }
                    clueRow(clue, trailing: EmptyView(), muted: true)
                }
            }
        }
        VStack(spacing: 10) {
            Button(action: onLearnPlus) {
                Text("开通 Plus，让 Holo 帮我看")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(HoloPlusTheme.ctaGradient)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.discovery.insight.quotaWall.plus")
            Text("\(resetText)会有下一件免费发现")
                .font(.system(size: 12.5))
                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
                .frame(maxWidth: .infinity)
        }
        .padding(.top, 4)
    }

    func plusCoinEmblem(size: CGFloat) -> some View {
        HoloPlusEmblem(size: size, tier: .plus)
            .background(Circle().fill(HoloPlusTheme.darkGradient))
            .overlay(Circle().strokeBorder(HoloPlusTheme.strokeColor.opacity(0.6), lineWidth: 1))
    }

    func clueRow<Trailing: View>(_ clue: DiscoveryTeaserClue, trailing: Trailing, muted: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(clue.text)
                .font(.system(size: 14.5))
                .foregroundStyle(muted ? Color.holoToolTextSecondary : Color.holoToolText)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    func pickButton(_ clue: DiscoveryTeaserClue, pickingId: String?) -> some View {
        if pickingId == clue.id {
            Text("正在看…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
        } else {
            Button("帮我看") { onPick(clue) }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.holoToolAction)
                .padding(.horizontal, 13)
                .frame(minHeight: 34)
                .background(
                    Capsule().fill(Color.holoToolAction.opacity(0.10))
                )
                .buttonStyle(HoloPressStyle())
                .disabled(pickingId != nil)
                .accessibilityIdentifier("chat.discovery.insight.pick")
        }
    }
}
