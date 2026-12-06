//
//  TodayJudgmentSection.swift
//  Holo
//
//  「今天」顶部 AI 判断（2026-12-06 今天页重做）。
//
//  - 判断正文里的事实短句（claims）用橙色荧光笔标出，点开看依据（本地真值生成，不是模型写的）；
//  - 依据下可「准 / 不准」；不准再选原因，回执只陈述真正发生的事；
//  - 实时对照：短句所指的习惯已打卡、任务已不在待办 → 该短句立刻去高亮变灰，不再当事实陈述；
//    全部短句都过期 → 整句换成确定性收尾句，不让「早上的判断」在晚上继续说话。
//

import SwiftUI

struct TodayJudgmentSection: View {
    let brief: HoloTodayBriefRecord?
    let isLoading: Bool
    /// 实时事实簿（来自当前「今天」快照），用于判断短句是否仍成立。
    let liveFacts: HoloTodayBriefFactBook
    let onReplan: (String) -> Void
    /// 纠错：由上层执行并返回回执。
    let onClaimFeedback: (HoloTodayBriefClaim, HoloTodayClaimFeedbackReason) -> HoloTodayClaimFeedbackOutcome
    /// 「事实不对」后带用户去核对来源。
    let onReview: (HoloTodayBriefFactRef) -> Void

    @State private var selectedClaim: Int?
    @State private var isAskingReason = false
    @State private var receipt: String?
    @State private var isReplanExpanded = false
    @State private var replanDraft = ""
    @FocusState private var isReplanFocused: Bool

    private let quickMoods = ["今天很忙", "有点累", "今晚有空"]
    private static let claimScheme = "holo-claim"

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            headerRow
            if isReplanExpanded { replanComposer }

            if let brief {
                let resolved = HoloTodayBriefClaimResolver.resolve(
                    openingLine: brief.payload.openingLine, claims: brief.payload.claims, facts: liveFacts)
                openingText(brief.payload.openingLine, resolved: resolved)
                if let index = selectedClaim, resolved.indices.contains(index),
                   case .live(let evidence) = resolved[index].state {
                    evidencePanel(claim: resolved[index].source, evidence: evidence)
                }
                if let receipt {
                    Text(receipt)
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolAction)
                        .transition(.opacity)
                }
                if let avoid = brief.payload.avoidNote, !avoid.isEmpty,
                   !HoloTodayBriefClaimResolver.isFullyStale(resolved) {
                    avoidRow(avoid)
                }
            } else if isLoading {
                Text("正在梳理今天…")
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.vertical, HoloSpacing.sm)
            }
        }
        .animation(HoloAnimation.quick, value: isReplanExpanded)
        .animation(HoloAnimation.quick, value: selectedClaim)
        .animation(HoloAnimation.quick, value: isAskingReason)
    }

    // MARK: - 正文（荧光笔短句）

    private func openingText(_ line: String, resolved: [HoloTodayBriefResolvedClaim]) -> some View {
        let fullyStale = HoloTodayBriefClaimResolver.isFullyStale(resolved)
        let display = fullyStale ? Self.closingLine : line
        return Text(fullyStale ? AttributedString(display) : attributed(line, resolved: resolved))
            .holoText(.body)
            .foregroundStyle(Color.holoToolText)
            .lineSpacing(6)
            .tint(Color.holoToolText) // 链接默认染成强调色；荧光笔标记里文字保持墨色
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == Self.claimScheme, let i = Int(url.host ?? "") else { return .systemAction }
                toggleClaim(i)
                return .handled
            })
            .accessibilityIdentifier("today-brief-opening")
    }

    /// 所有判断依据的事实都已处理完时的收尾句（确定性、永远为真）。
    static let closingLine = "刚才提到的事都处理好了，剩下的时间留给自己。"

    private func attributed(_ line: String, resolved: [HoloTodayBriefResolvedClaim]) -> AttributedString {
        var result = AttributedString(line)
        for (index, claim) in resolved.enumerated() {
            guard let range = Range(claim.range, in: line),
                  let attrRange = result.range(of: String(line[range])) else { continue }
            switch claim.state {
            case .live:
                result[attrRange].backgroundColor = Color.holoPrimary.opacity(selectedClaim == index ? 0.34 : 0.20)
                result[attrRange].link = URL(string: "\(Self.claimScheme)://\(index)")
                result[attrRange].underlineStyle = nil
            case .stale:
                result[attrRange].foregroundColor = Color.holoToolTextSecondary
            }
        }
        return result
    }

    private func toggleClaim(_ index: Int) {
        receipt = nil
        isAskingReason = false
        selectedClaim = (selectedClaim == index) ? nil : index
    }

    // MARK: - 依据与纠错

    private func evidencePanel(claim: HoloTodayBriefClaim, evidence: HoloTodayBriefClaimEvidence) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("依据：\(evidence.detail)")
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolText)
            Text("来自 \(evidence.source)")
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)

            if isAskingReason {
                HStack(spacing: HoloSpacing.xs) {
                    reasonButton("事实不对", .notAccurate, claim)
                    reasonButton("今天不合适", .notToday, claim)
                    reasonButton("别再提这类", .neverAgain, claim)
                }
            } else {
                HStack(spacing: HoloSpacing.xs) {
                    Button("准") {
                        receipt = "好。"
                        selectedClaim = nil
                    }
                    .buttonStyle(.holoSecondary)
                    .frame(minWidth: 64)
                    Button("不准") { isAskingReason = true }
                        .buttonStyle(.holoGhostInk)
                }
            }
        }
        .padding(HoloSpacing.sm + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
        .transition(.opacity)
    }

    private func reasonButton(
        _ title: String, _ reason: HoloTodayClaimFeedbackReason, _ claim: HoloTodayBriefClaim
    ) -> some View {
        Button(title) {
            let outcome = onClaimFeedback(claim, reason)
            receipt = outcome.message
            selectedClaim = nil
            isAskingReason = false
            if let target = outcome.reviewTarget { onReview(target) }
        }
        .buttonStyle(.holoSecondary)
    }

    private func avoidRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.xs) {
            Image(systemName: "minus.circle")
                .holoIconSize(.sm, weight: .regular)
                .foregroundStyle(Color.holoToolTextSecondary)
            Text(text)
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(3)
        }
        .padding(.top, HoloSpacing.xs)
    }

    // MARK: - 头部与重排

    private var headerRow: some View {
        HStack(alignment: .center, spacing: HoloSpacing.sm) {
            HoloAIBadge(title: "今日判断")
            Spacer()
            Button(isReplanExpanded ? "收起" : "调整一下") {
                isReplanExpanded.toggle()
                isReplanFocused = isReplanExpanded
            }
            .buttonStyle(.holoGhostInk)
            .accessibilityIdentifier("today-replan-toggle")
        }
    }

    private var replanComposer: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: HoloSpacing.xs) {
                    ForEach(quickMoods, id: \.self) { mood in
                        Button { submitReplan(mood) } label: {
                            Text(mood)
                                .holoText(.metadata)
                                .foregroundStyle(Color.holoToolText)
                                .padding(.horizontal, HoloSpacing.sm + 4)
                                .padding(.vertical, 8)
                                .frame(minHeight: 36)
                                .background(Color.holoToolSurface)
                                .clipShape(Capsule())
                                .overlay { Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.75) }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack(spacing: HoloSpacing.sm) {
                TextField("比如：晚上回得晚，留两件轻的", text: $replanDraft)
                    .focused($isReplanFocused)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                    .padding(.horizontal, HoloSpacing.sm + 4)
                    .frame(minHeight: 44)
                    .background(Color.holoToolSurface)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                            .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                    }
                    .submitLabel(.send)
                    .onSubmit { submitReplan(replanDraft) }
                Button("重排") { submitReplan(replanDraft) }
                    .buttonStyle(.holoPrimary)
                    .disabled(replanDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
            }
        }
        .padding(.bottom, HoloSpacing.xs)
    }

    private func submitReplan(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isReplanFocused = false
        isReplanExpanded = false
        replanDraft = ""
        receipt = nil
        selectedClaim = nil
        onReplan(trimmed)
    }
}
