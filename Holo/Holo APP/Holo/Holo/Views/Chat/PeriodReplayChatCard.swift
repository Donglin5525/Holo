//
//  PeriodReplayChatCard.swift
//  Holo
//
//  周期回放洞察在聊天消息流里的卡片（从记忆长廊迁移而来）
//  复用 MemoryInsightCardView 的卡片视觉，支持 loading / loaded / failed 三态
//

import SwiftUI

struct PeriodReplayChatCard: View {
    enum DisplayMode {
        /// 对话流紧凑摘要卡：定高克制展示，点按进入全屏阅读页（不原地展开顶飞内容）
        case compact
        /// 全屏阅读页完整展示：默认直接展开所有洞察与证据，支持点击推荐追问
        case fullReader
    }

    let message: ChatMessageViewData
    var mode: DisplayMode = .compact
    var onOpenReader: (() -> Void)? = nil
    var onSelectQuestion: ((String) -> Void)? = nil

    /// 本周期范围内的计划台账（对账区块数据源，实时读取）
    @State private var periodPlans: [LifePlanSnapshot] = []

    var body: some View {
        if let payload = message.insightResult {
            switch mode {
            case .compact:
                compactCard(payload: payload)
            case .fullReader:
                fullReaderCard(payload: payload)
            }
        } else if message.isStreaming || message.periodReplayJob != nil {
            statusCard
        }
    }

    // MARK: - 上周对账（LifePlan）

    /// 该周期有过计划时，回放卡内追加「上周对账」区块：完成情况 + 接受/拒绝清单
    @ViewBuilder
    private var planReconciliationSection: some View {
        if let plan = periodPlans.first {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "calendar.badge.checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.holoPrimary)
                    Text("上周对账")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.holoTextPrimary)
                    Spacer()
                    Text("\(plan.acceptedActionCount)/\(plan.actions.count) 行动已接受")
                        .font(.holoLabel)
                        .foregroundColor(.holoTextSecondary)
                }

                ForEach(plan.priorities) { priority in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: priorityDecisionIcon(priority.userDecision))
                            .font(.system(size: 11))
                            .foregroundColor(priorityDecisionColor(priority.userDecision))
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(priority.outcome)
                                .font(.system(size: 13))
                                .foregroundColor(.holoTextPrimary)
                            if priority.userDecision == "accepted", priority.goalID != nil {
                                Text("已建为目标")
                                    .font(.holoLabel)
                                    .foregroundColor(.holoSuccess)
                            } else if priority.userDecision == "rejected" {
                                Text("你未采纳这个重点")
                                    .font(.holoLabel)
                                    .foregroundColor(.holoTextSecondary)
                            }
                        }
                    }
                }

                let rejected = plan.actions.filter { $0.status == "rejected" }
                if !rejected.isEmpty {
                    Text("拒绝：\(rejected.map(\.payload.displayTitle).joined(separator: "、"))")
                        .font(.holoLabel)
                        .foregroundColor(.holoTextSecondary)
                        .lineLimit(2)
                }
            }
            .padding(12)
            .background(Color.holoPrimary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
            .task(id: message.id) {
                guard periodPlans.isEmpty,
                      let job = message.periodReplayJob else { return }
                periodPlans = LifePlanRepository.shared.fetchPlans(
                    periodStartIn: job.periodStart, job.periodEnd
                )
            }
        }
    }

    private func priorityDecisionIcon(_ decision: String?) -> String {
        switch decision {
        case "accepted", "edited": return "checkmark.circle.fill"
        case "rejected": return "xmark.circle"
        default: return "circle.dashed"
        }
    }

    private func priorityDecisionColor(_ decision: String?) -> Color {
        switch decision {
        case "accepted", "edited": return .holoSuccess
        case "rejected": return .holoTextSecondary
        default: return .holoTextSecondary
        }
    }

    // MARK: - Status

    private var statusCard: some View {
        let job = message.periodReplayJob
        let isFailed = job?.state == .failed

        return ChatCardView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    if isFailed {
                        Image(systemName: "arrow.clockwise.circle.fill")
                            .font(.title2)
                            .foregroundColor(.holoPrimary)
                    } else {
                        ProgressView()
                            .tint(.holoPrimary)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text(isFailed ? String(localized: "回放还没有生成完整") : String(localized: "Holo 正在生成回放"))
                            .font(.headline)
                            .foregroundColor(.holoTextPrimary)
                        // 云端轨道的进度文案（上传中/云端生成中）经 content 更新进快照；
                        // 本地轨道 content 与 statusText 同源，显示逻辑不受影响。
                        let progressText = message.content.isEmpty
                            ? (job?.statusText ?? String(localized: "正在回顾这段时间的记录…"))
                            : message.content
                        Text(progressText)
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.holoTextSecondary)
                            .lineLimit(3)
                    }
                }

                if isFailed {
                    Button {
                        HoloPeriodReplayCoordinator.shared.continueGeneration(messageId: message.id)
                    } label: {
                        Label("继续生成", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.holoPrimary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Compact Chat Card

    /// 对话流紧凑摘要卡：定高克制展示，点击整卡进入全屏阅读页，不原地展开顶飞消息流。
    private func compactCard(payload: MemoryInsightPayload) -> some View {
        Button {
            onOpenReader?()
        } label: {
            ChatCardView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.holoPrimary)
                            .frame(width: 28, height: 28)
                            .background(Color.holoPrimary.opacity(0.09))
                            .clipShape(Circle())

                        VStack(alignment: .leading, spacing: 2) {
                            if let periodLabel = message.periodReplayJob?.periodLabel, !periodLabel.isEmpty {
                                Text(periodLabel)
                                    .font(.caption)
                                    .foregroundColor(.holoTextSecondary)
                            }
                            Text(displayText(payload.title))
                                .font(.headline)
                                .foregroundColor(.holoTextPrimary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)
                    }

                    if !payload.summary.isEmpty {
                        Text(displayText(payload.summary))
                            .font(.subheadline)
                            .foregroundColor(.holoTextSecondary)
                            .lineLimit(3)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !payload.cards.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(payload.cards.prefix(3).enumerated()), id: \.offset) { _, card in
                                HStack(spacing: 7) {
                                    Image(systemName: cardIcon(for: card.type))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(cardIconColor(for: card.type))
                                        .frame(width: 16, height: 16)
                                    Text(displayText(card.title))
                                        .font(.caption)
                                        .foregroundColor(.holoTextPrimary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }

                    Divider()
                        .opacity(0.45)

                    HStack {
                        if !payload.cards.isEmpty {
                            Text(String(localized: "\(payload.cards.count) 张洞察"))
                                .font(.caption)
                                .foregroundColor(.holoTextSecondary)
                        }
                        Spacer()
                        HStack(spacing: 4) {
                            Text("查看完整回放")
                                .font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.bold))
                        }
                        .foregroundColor(.holoPrimary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Full Reader Card

    /// 全屏阅读页完整展示：默认直接展开所有洞察与证据，并支持点击推荐追问。
    private func fullReaderCard(payload: MemoryInsightPayload) -> some View {
        ChatCardView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.holoPrimary)
                            .frame(width: 28, height: 28)
                            .background(Color.holoPrimary.opacity(0.09))
                            .clipShape(Circle())

                        VStack(alignment: .leading, spacing: 2) {
                            if let periodLabel = message.periodReplayJob?.periodLabel, !periodLabel.isEmpty {
                                Text(periodLabel)
                                    .font(.caption)
                                    .foregroundColor(.holoTextSecondary)
                            }
                            Text(displayText(payload.title))
                                .font(.headline)
                                .foregroundColor(.holoTextPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)
                    }

                    if !payload.summary.isEmpty {
                        Text(displayText(payload.summary))
                            .font(.body)
                            .foregroundColor(.holoTextSecondary)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                // 上周对账（该周期有计划台账时展示；洞察=发生了什么，对账=承诺兑现如何）
                planReconciliationSection

                if !payload.cards.isEmpty {
                    Divider()
                        .opacity(0.5)

                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(payload.cards.enumerated()), id: \.offset) { index, card in
                            insightCardRow(card, showsDetail: true)

                            if index < payload.cards.count - 1 {
                                Divider()
                                    .opacity(0.35)
                            }
                        }
                    }
                }

                if !payload.suggestedQuestions.isEmpty {
                    Divider()
                        .opacity(0.5)
                    suggestedQuestionsSection(payload.suggestedQuestions)
                }
            }
        }
    }

    @ViewBuilder
    private func suggestedQuestionsSection(_ questions: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("你还可以继续问")
                .font(.caption.weight(.semibold))
                .foregroundColor(.holoTextSecondary)
            ForEach(questions.prefix(3), id: \.self) { question in
                let cleaned = displayText(question)
                if let onSelectQuestion {
                    Button {
                        onSelectQuestion(cleaned)
                    } label: {
                        HStack(spacing: 8) {
                            Text(cleaned)
                                .font(.subheadline)
                                .foregroundColor(.holoTextPrimary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.holoPrimary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.holoPrimary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("· \(cleaned)")
                        .font(.subheadline)
                        .foregroundColor(.holoTextPrimary)
                        .lineSpacing(3)
                }
            }
        }
    }

    // MARK: - Insight Card Row

    private func insightCardRow(_ card: MemoryInsightCard, showsDetail: Bool) -> some View {
        let visibleEvidence = card.evidence.compactMap { Self.sanitizedEvidenceLabel($0.label) }
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 9) {
                Image(systemName: cardIcon(for: card.type))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(cardIconColor(for: card.type))
                    .frame(width: 24, height: 24)
                    .background(cardIconColor(for: card.type).opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))

                Text(displayText(card.title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.holoTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showsDetail {
                Text(displayText(card.body))
                    .font(.subheadline)
                    .foregroundColor(.holoTextSecondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showsDetail && !visibleEvidence.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(visibleEvidence.prefix(2).enumerated()), id: \.offset) { _, label in
                        HStack(alignment: .top, spacing: 6) {
                            Circle()
                                .fill(Color.holoTextSecondary.opacity(0.55))
                                .frame(width: 3, height: 3)
                                .padding(.top, 6)

                            Text(displayText(label))
                                .font(.caption)
                                .foregroundColor(.holoTextSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Card Style Helpers

    private func cardIcon(for type: MemoryInsightCardType) -> String {
        switch type {
        case .habit: return "figure.run"
        case .finance: return "yensign.circle"
        case .task: return "checkmark.circle"
        case .thought: return "bubble.left"
        case .milestone: return "flag.fill"
        case .crossDomain: return "point.3.connected.trianglepath.dotted"
        case .overview: return "circle.grid.2x2"
        case .anomaly: return "eye.fill"
        }
    }

    private func cardIconColor(for type: MemoryInsightCardType) -> Color {
        switch type {
        case .habit: return .holoPrimary
        case .finance: return .holoPrimary
        case .task: return .green
        case .thought: return .purple
        case .milestone: return .orange
        case .crossDomain: return .blue
        case .overview: return .holoTextSecondary
        case .anomaly: return .orange
        }
    }

    /// 兜底拦截历史/模型偶发泄露的底层 JSON 英文字段与枚举值（如 dataAvailability: partiallyAvailable），
    /// 避免把内部技术字段直接暴露给用户。
    static func sanitizedEvidenceLabel(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let leakedTokens = [
            "dataAvailability",
            "partiallyAvailable",
            "notAvailable",
            "fullyAvailable",
            "recordedDayCount",
            "workoutSessionCount",
            "sleepDurationHours",
            "previousPeriodSleepHours",
            "previousPeriodStepCount",
            "bedtimeMinuteOfDay",
            "wakeMinuteOfDay",
            "moduleHint",
            "sourceType"
        ]
        if leakedTokens.contains(where: { trimmed.localizedCaseInsensitiveContains($0) }) {
            return nil
        }
        return trimmed
    }

    /// 生成结果会携带 warning/critical 等内部严重级别；用户只需要看到事实本身。
    /// 正则清洗结果按原文缓存：洞察卡一屏多张、每张十几个文本段，全页重算时
    /// 逐段重跑正则会滚雪球；清洗是纯函数，同一原文结果恒定。
    private static let displayTextCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 1000
        return cache
    }()

    private func displayText(_ text: String) -> String {
        if let cached = Self.displayTextCache.object(forKey: text as NSString) {
            return cached as String
        }
        let cleaned = text
            .replacingOccurrences(
                of: #"\s*[\(\[（【]?\s*(?:warning|waring|critical)\s*[\)\]）】]?"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        Self.displayTextCache.setObject(cleaned as NSString, forKey: text as NSString)
        return cleaned
    }
}
