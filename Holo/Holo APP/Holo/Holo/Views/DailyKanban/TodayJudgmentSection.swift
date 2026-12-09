//
//  TodayJudgmentSection.swift
//  Holo
//
//  「今天」顶部 AI 判断（2026-12-07 方向 A · 纸本主舞台）：
//  - 18pt 刊物衬线导语，去掉脏橙色背景涂抹，改为虚线下划线标记可查依据的事实短句；
//  - 点开短句展开暖沙依据卡片（深墨「准」+ 描边「不准」→ 纠错理由，苔绿回执）；
//  - 右上「调整节奏」改为半屏抽屉，不在首屏顶部内联撑开输入框。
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

    @State private var selectedClaimKey: String?
    @State private var isAskingReason = false
    @State private var receipt: String?
    @State private var isReplanSheetPresented = false
    @State private var replanDraft = ""
    @FocusState private var isReplanFocused: Bool

    private let quickMoods = ["今天很忙", "有点累", "今晚有空"]
    private static let claimScheme = "holo-claim"

    private func claimKey(_ claim: HoloTodayBriefClaim) -> String {
        "\(claim.fact.lowercased())|\(claim.text)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm + 2) {
            headerRow

            if let brief {
                let resolved = HoloTodayBriefClaimResolver.resolve(
                    openingLine: brief.payload.openingLine, claims: brief.payload.claims, facts: liveFacts)
                let fullyStale = HoloTodayBriefClaimResolver.isFullyStale(resolved)
                let hasLiveClaim = resolved.contains {
                    if case .live = $0.state { return true }
                    return false
                }
                let activeSelection: (claim: HoloTodayBriefClaim, evidence: HoloTodayBriefClaimEvidence)? = {
                    guard let key = selectedClaimKey else { return nil }
                    for item in resolved where claimKey(item.source) == key {
                        if case .live(let evidence) = item.state {
                            return (item.source, evidence)
                        }
                    }
                    return nil
                }()

                openingText(brief.payload.openingLine, resolved: resolved, fullyStale: fullyStale)
                    .opacity(isLoading ? 0.55 : 1)

                if !fullyStale && hasLiveClaim && activeSelection == nil && receipt == nil && !isLoading {
                    Text("点带虚线的判断短句，可查依据与纠错")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
                }

                if let activeSelection {
                    evidencePanel(claim: activeSelection.claim, evidence: activeSelection.evidence)
                }

                if let receipt {
                    Text(receipt)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.holoSuccessText)
                        .transition(.opacity)
                }

                if let avoid = brief.payload.avoidNote, !avoid.isEmpty, !fullyStale {
                    avoidRow(avoid)
                }
            } else if isLoading {
                Text("正在梳理今天…")
                    .font(.holoEditorialSerifFixed(size: 17))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.vertical, HoloSpacing.xs)
            }
        }
        .animation(HoloAnimation.quick, value: selectedClaimKey)
        .animation(HoloAnimation.quick, value: isAskingReason)
        .animation(HoloAnimation.quick, value: receipt)
        .onChange(of: brief?.generatedAt) { _, _ in
            selectedClaimKey = nil
            isAskingReason = false
            receipt = nil
        }
        .sheet(isPresented: $isReplanSheetPresented) {
            replanSheet
                .holoSheetWidth(.form)
        }
    }

    // MARK: - 正文（衬线导语 + 虚线短句）

    private func openingText(
        _ line: String,
        resolved: [HoloTodayBriefResolvedClaim],
        fullyStale: Bool
    ) -> some View {
        let display = fullyStale ? Self.closingLine : line
        return Text(fullyStale ? AttributedString(display) : attributed(line, resolved: resolved))
            .font(.holoEditorialSerifFixed(size: 18, bold: false))
            .foregroundStyle(Color.holoToolText)
            .lineSpacing(7)
            .tint(Color.holoToolText) // 链接默认染成强调色；导语保持墨色文字
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == Self.claimScheme,
                      let i = Int(url.host ?? ""),
                      resolved.indices.contains(i) else { return .systemAction }
                toggleClaim(resolved[i].source)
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
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            let attrRange = lower..<upper
            switch claim.state {
            case .live:
                let isSelected = (selectedClaimKey == claimKey(claim.source))
                result[attrRange].foregroundColor = isSelected ? Color.holoToolAction : Color.holoToolText
                result[attrRange].underlineStyle = Text.LineStyle(
                    pattern: isSelected ? .solid : .dash,
                    color: isSelected ? Color.holoToolAction : Color.holoToolAction.opacity(0.65)
                )
                result[attrRange].link = URL(string: "\(Self.claimScheme)://\(index)")
            case .stale:
                result[attrRange].foregroundColor = Color.holoToolTextSecondary
                result[attrRange].strikethroughStyle = .single
                result[attrRange].underlineStyle = nil
            }
        }
        return result
    }

    private func toggleClaim(_ claim: HoloTodayBriefClaim) {
        let key = claimKey(claim)
        receipt = nil
        isAskingReason = false
        selectedClaimKey = (selectedClaimKey == key) ? nil : key
    }

    private func showReceipt(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        receipt = trimmed
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if receipt == trimmed { receipt = nil }
        }
    }

    // MARK: - 依据与纠错（暖沙卡片）

    private func evidencePanel(claim: HoloTodayBriefClaim, evidence: HoloTodayBriefClaimEvidence) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                Text("依据：\(evidence.detail)")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolText)
                    .lineSpacing(3)
                Text("来自 \(evidence.source)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }

            if isAskingReason {
                HStack(spacing: HoloSpacing.xs) {
                    reasonButton("事实不对", .notAccurate, claim)
                    reasonButton("今天不合适", .notToday, claim)
                    reasonButton("别再提这类", .neverAgain, claim)
                }
            } else {
                HStack(spacing: HoloSpacing.xs) {
                    Button {
                        showReceipt("好，继续按这个节奏走。")
                        selectedClaimKey = nil
                    } label: {
                        Text("准")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolBackground)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 36)
                            .background(Color.holoToolText, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        isAskingReason = true
                    } label: {
                        Text("不准")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(Color.holoToolSurface, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .transition(.opacity)
    }

    private func reasonButton(
        _ title: String, _ reason: HoloTodayClaimFeedbackReason, _ claim: HoloTodayBriefClaim
    ) -> some View {
        Button {
            let outcome = onClaimFeedback(claim, reason)
            showReceipt(outcome.message)
            selectedClaimKey = nil
            isAskingReason = false
            if let target = outcome.reviewTarget { onReview(target) }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.holoToolText)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(Color.holoToolSurface, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                }
        }
        .buttonStyle(.plain)
    }

    private func avoidRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.xs) {
            Image(systemName: "minus.circle")
                .holoIconSize(.xs, weight: .regular)
                .foregroundStyle(Color.holoToolTextSecondary)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(3)
        }
        .padding(.top, 2)
    }

    // MARK: - 头部与半屏调整节奏抽屉

    private var headerRow: some View {
        HStack(alignment: .center, spacing: HoloSpacing.sm) {
            HoloAIBadge(title: "今日判断")
            Spacer()
            if isLoading {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("正在重排…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .frame(minHeight: 32)
            } else {
                Button {
                    isReplanSheetPresented = true
                } label: {
                    Text("调整节奏")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("today-replan-toggle")
            }
        }
    }

    private var replanSheet: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HStack {
                Text("告诉 Holo 现在的状态")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Button("取消") {
                    isReplanSheetPresented = false
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: HoloSpacing.xs) {
                    ForEach(quickMoods, id: \.self) { mood in
                        Button {
                            submitReplan(mood)
                        } label: {
                            Text(mood)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color.holoToolText)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 38)
                                .background(Color.holoToolInset, in: Capsule())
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

            Spacer(minLength: 0)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.top, HoloSpacing.lg)
        .padding(.bottom, HoloSpacing.md)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .onAppear {
            isReplanFocused = true
        }
    }

    private func submitReplan(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isReplanFocused = false
        isReplanSheetPresented = false
        replanDraft = ""
        receipt = nil
        selectedClaimKey = nil
        onReplan(trimmed)
    }
}
