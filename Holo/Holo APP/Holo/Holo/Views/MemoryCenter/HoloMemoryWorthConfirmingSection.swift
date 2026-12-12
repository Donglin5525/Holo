//
//  HoloMemoryWorthConfirmingSection.swift
//  Holo
//
//  「值得确认」分段（减法版原型 ②；方案 v2.2 §5）：
//  一次最多 3 条，可主动查看全部成熟候选；不展示后台半成品数量、
//  不做红点/推送/每日清空任务。
//  卡片减法：统计表 8 个数字 → 一句人话（完整数据点卡片展开「看数据」）；
//  4 个等权按钮 → 「对，记住」主按钮 + 「不太准确」+「···」（修改/先放一放收进菜单）。
//  三个动作文案统一由 HoloMemoryActionCopy 提供。
//

import SwiftUI

struct HoloMemoryWorthConfirmingSection: View {
    @ObservedObject var viewModel: HoloMemoryCenterViewModel
    @Binding var portraitStore: PortraitStore
    let onOpenChat: () -> Void

    @State private var correctingKnowledge: HoloResolvedKnowledge?
    @State private var correctionText = ""
    @State private var inaccurateKnowledge: HoloResolvedKnowledge?
    @State private var isSynthesizing = false
    @State private var portraitBanner: String?

    var body: some View {
        let merged = HoloMemoryPendingMerger.merge(
            portraitStore: portraitStore,
            worthConfirming: viewModel.worthConfirming
        )
        let items = viewModel.showsAllWorthConfirming
            ? merged.allItems
            : merged.recommendedItems
        let hasKnowledgeCard = items.contains {
            if case .knowledge = $0 { return true }
            return false
        }

        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            headerNoticeRow

            if let banner = portraitBanner {
                portraitStatusBanner(banner)
            }

            if merged.hasMore || viewModel.showsAllWorthConfirming {
                HStack {
                    Spacer()
                    Button {
                        withAnimation(HoloAnimation.standard) {
                            viewModel.showsAllWorthConfirming.toggle()
                        }
                    } label: {
                        Text(viewModel.showsAllWorthConfirming ? "只看推荐" : "查看全部")
                            .holoText(.supporting)
                            .foregroundStyle(Color.holoToolAction)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("memoryCenter.worthConfirming.toggleAll")
                }
            }

            if items.isEmpty && merged.clarification == nil {
                Text("眼下没有值得确认的规律。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.8))
                    .padding(.top, 10)
            } else {
                ForEach(items) { item in
                    switch item {
                    case .portrait(let entry):
                        HoloMemoryWorthConfirmingCard(
                            portrait: entry,
                            onConfirm: {
                                HoloPortraitSynthesisRuntime.confirmEntry(key: entry.key)
                                portraitStore = HoloPortraitSynthesisRuntime.loadStore()
                                portraitBanner = "已记住「\(PortraitTextSanitizer.sanitize(entry.statement))」"
                            },
                            onInaccurate: {
                                HoloPortraitSynthesisRuntime.rejectEntry(key: entry.key)
                                portraitStore = HoloPortraitSynthesisRuntime.loadStore()
                                portraitBanner = "已移出并记住不再推断该项"
                            }
                        )
                    case .knowledge(let knowledge):
                        HoloMemoryWorthConfirmingCard(
                            knowledge: knowledge,
                            onConfirm: { Task { await viewModel.performKnowledge(.confirm, on: knowledge) } },
                            onCorrect: {
                                correctionText = knowledge.displayText
                                correctingKnowledge = knowledge
                            },
                            onInaccurate: { inaccurateKnowledge = knowledge },
                            onDefer: { Task { await viewModel.performKnowledge(.deferCooldown, on: knowledge) } }
                        )
                    }
                }

                if hasKnowledgeCard {
                    Text("为什么这么说？点卡片可看完整依据")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }

                if let clarification = merged.clarification {
                    HoloMemoryClarificationCard(
                        clarification: clarification,
                        onOpenChat: onOpenChat,
                        onIgnore: {
                            HoloPortraitSynthesisRuntime.rejectEntry(key: clarification.key)
                            portraitStore = HoloPortraitSynthesisRuntime.loadStore()
                        }
                    )
                    .padding(.top, items.isEmpty ? 0 : 4)
                }
            }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("memoryCenter.worthConfirming")
        .sheet(item: $correctingKnowledge) { knowledge in
            HoloMemoryKnowledgeCorrectionSheet(
                original: knowledge.displayText,
                text: $correctionText,
                onSave: {
                    let statement = correctionText
                    correctingKnowledge = nil
                    Task { await viewModel.performKnowledge(.correct(statement: statement), on: knowledge) }
                },
                onCancel: { correctingKnowledge = nil }
            )
        }
        .sheet(item: $inaccurateKnowledge) { knowledge in
            HoloMemoryInaccurateFeedbackSheet(
                onCancel: { inaccurateKnowledge = nil },
                onSubmit: { reason, scope in
                    inaccurateKnowledge = nil
                    Task {
                        await viewModel.performKnowledge(
                            .markInaccurate(reason: reason, scope: scope),
                            on: knowledge
                        )
                    }
                }
            )
        }
    }

    private var headerNoticeRow: some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 14))
                .foregroundStyle(Color.holoToolTextSecondary)
            (
                Text("Holo 从你的记录里看到的规律，")
                    .foregroundStyle(Color.holoToolTextSecondary)
                + Text("确认后才会在相关帮助里使用")
                    .foregroundStyle(Color.holoToolText)
                + Text("。")
                    .foregroundStyle(Color.holoToolTextSecondary)
            )
            .font(.system(size: 12.5))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                Task { await triggerRefresh() }
            } label: {
                HStack(spacing: 4) {
                    if isSynthesizing {
                        ProgressView()
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    Text(isSynthesizing ? "分析中" : "更新洞察")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Color.holoToolAction)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.holoToolSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.5))
            }
            .disabled(isSynthesizing)
            .fixedSize()
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12))
    }

    private func portraitStatusBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                portraitBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12))
    }

    private func triggerRefresh() async {
        isSynthesizing = true
        portraitBanner = nil
        let result = await HoloPortraitSynthesisRuntime.runIfDue(force: true)
        portraitStore = HoloPortraitSynthesisRuntime.loadStore()
        isSynthesizing = false
        if let err = result.errorMessage {
            NSLog("[HoloMemoryWorthConfirming] 手动更新洞察失败: %@", err)
            portraitBanner = "这次分析暂时没成功，请稍后再试"
        } else if let reason = result.skipReason {
            portraitBanner = reason
        } else if let report = result.applyReport {
            if report.upsertedKeys.isEmpty {
                portraitBanner = "当前画像已是最新，暂无新增洞察"
            } else {
                portraitBanner = "已更新 \(report.upsertedKeys.count) 条画像与洞察"
            }
        }
    }
}

/// 统一待确认卡片（减法原型 ②）：动态画像推测与知识库规律共用同一卡片与按钮交互。
/// 主按钮「对，记住」+ 次按钮「不太准确」；知识卡额外提供「···」（修改/先放一放）与点陈述区展开完整依据。
struct HoloMemoryWorthConfirmingCard: View {
    private let sourceLabel: String
    private let statementText: String
    private let supportingText: String?
    private let evidenceSnapshot: HoloKnowledgeEvidenceSnapshot?
    private let onConfirm: () -> Void
    private let onInaccurate: () -> Void
    private let onCorrect: (() -> Void)?
    private let onDefer: (() -> Void)?

    @State private var showsFullEvidence = false

    init(
        knowledge: HoloResolvedKnowledge,
        onConfirm: @escaping () -> Void,
        onCorrect: @escaping () -> Void,
        onInaccurate: @escaping () -> Void,
        onDefer: @escaping () -> Void
    ) {
        self.sourceLabel = "从记录里看到"
        self.statementText = knowledge.displayText
        self.supportingText = Self.statsSentence(for: knowledge)
        self.evidenceSnapshot = knowledge.latestEvidenceSnapshot
        self.onConfirm = onConfirm
        self.onInaccurate = onInaccurate
        self.onCorrect = onCorrect
        self.onDefer = onDefer
    }

    init(
        portrait: PortraitEntry,
        onConfirm: @escaping () -> Void,
        onInaccurate: @escaping () -> Void
    ) {
        self.sourceLabel = "\(portrait.dimension.displayTitle) · 推测"
        self.statementText = PortraitTextSanitizer.sanitize(portrait.statement)
        let cleanedEvidence = PortraitTextSanitizer.sanitize(portrait.evidenceSummary)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.supportingText = cleanedEvidence.isEmpty ? nil : cleanedEvidence
        self.evidenceSnapshot = nil
        self.onConfirm = onConfirm
        self.onInaccurate = onInaccurate
        self.onCorrect = nil
        self.onDefer = nil
    }

    private var canExpandEvidence: Bool {
        onCorrect != nil || onDefer != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(sourceLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer(minLength: 0)
                if onCorrect != nil || onDefer != nil {
                    Menu {
                        if let onCorrect {
                            Button("修改") { onCorrect() }
                        }
                        if let onDefer {
                            Button(HoloMemoryActionCopy.defer_) { onDefer() }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .frame(width: 32, height: 24)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("更多操作")
                }
            }
            .frame(minHeight: 24)

            if canExpandEvidence {
                Button {
                    withAnimation(HoloAnimation.standard) { showsFullEvidence.toggle() }
                } label: {
                    statementBlock(showChevron: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("memoryCenter.worthConfirming.text")
            } else {
                statementBlock(showChevron: false)
                    .accessibilityIdentifier("memoryCenter.worthConfirming.text")
            }

            HStack(spacing: 8) {
                Button(action: onConfirm) {
                    Text(HoloMemoryActionCopy.confirm)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoToolOnAction)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.holoToolAction, in: RoundedRectangle(cornerRadius: HoloRadius.md))
                }
                .accessibilityIdentifier("memoryCenter.worthConfirming.confirm")

                Button(action: onInaccurate) {
                    Text(HoloMemoryActionCopy.inaccurate)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                        .padding(.horizontal, 14)
                        .frame(minWidth: 88, minHeight: 44)
                        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: HoloRadius.md))
                        .overlay(RoundedRectangle(cornerRadius: HoloRadius.md).strokeBorder(Color.holoToolBorder, lineWidth: 0.5))
                }
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("memoryCenter.worthConfirming.inaccurate")
            }
        }
        .padding(HoloSpacing.md)
        .holoSurface()
    }

    private func statementBlock(showChevron: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 4) {
                Text(statementText)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if showChevron {
                    Image(systemName: showsFullEvidence ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.6))
                        .padding(.top, 3)
                }
            }

            if let supportingText {
                Text(supportingText)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showChevron && showsFullEvidence {
                HoloMemoryEvidenceStatsList(
                    data: evidenceSnapshot.map(HoloMemoryEvidenceStatsData.init(snapshot:))
                )
                .padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: 一句人话统计（原型 ②：42 次里 30 次式的翻译；不堆 8 个数字）

    private static func statsSentence(for knowledge: HoloResolvedKnowledge) -> String {
        guard let snapshot = knowledge.latestEvidenceSnapshot else {
            return "依据已记录，点开可看完整依据。"
        }
        var sentence = ""
        let count = snapshot.independentEventCount
        if let windowText = Self.windowText(snapshot) {
            sentence = count > 0
                ? "看了\(windowText)的 \(count) 条记录"
                : "看了\(windowText)的记录"
        } else if count > 0 {
            sentence = "看了 \(count) 条记录"
        } else {
            sentence = "看了你的相关记录"
        }
        if let coverage = snapshot.coveragePercent {
            sentence += "，约 \(Int((coverage * 100).rounded()))% 的情况相符"
        }
        if !snapshot.counterRefs.isEmpty {
            sentence += "，也有 \(snapshot.counterRefs.count) 次例外"
        } else if snapshot.counterexampleSearch == .searchedNoneFound {
            sentence += "，没找到反例"
        }
        return sentence + "。"
    }

    /// 观察窗 → 「最近 N 周」；窗口不可得时返回 nil。
    static func windowText(_ snapshot: HoloKnowledgeEvidenceSnapshot) -> String? {
        guard let from = snapshot.observationWindowFrom,
              let to = snapshot.observationWindowTo,
              to > from else { return nil }
        let weeks = max(1, Int((to.timeIntervalSince(from) / 86_400 / 7).rounded()))
        return "最近 \(weeks) 周"
    }
}

/// 待求证轻追问卡（与上方待确认卡片保持同一白底表面、同高度圆角按钮体系）。
struct HoloMemoryClarificationCard: View {
    let clarification: PortraitClarification
    let onOpenChat: () -> Void
    let onIgnore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolAction)
                    Text("想向你确认一件事")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }

                Text(PortraitTextSanitizer.sanitize(clarification.question))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button(action: onOpenChat) {
                    Text("去聊聊告诉 Holo")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoToolAction)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Color.holoToolAction.opacity(0.12), in: RoundedRectangle(cornerRadius: HoloRadius.md))
                }

                Button(action: onIgnore) {
                    Text("忽略")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                        .padding(.horizontal, 14)
                        .frame(minWidth: 76, minHeight: 44)
                        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: HoloRadius.md))
                        .overlay(RoundedRectangle(cornerRadius: HoloRadius.md).strokeBorder(Color.holoToolBorder, lineWidth: 0.5))
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(HoloSpacing.md)
        .holoSurface()
    }
}

/// 完整数据卡（「看数据」展开态，原型 ④）：窗口、记录数、覆盖、例外、
/// 反例检索、组成记录清单；数据字段全部保留，不删数据只收层级。
/// 知识层（值得确认卡）与记录层（详情页规律型）共用同一展示。
nonisolated struct HoloMemoryEvidenceStatsData {
    var windowFrom: Date?
    var windowTo: Date?
    var eventCount: Int
    var coveragePercent: Double?
    var counterCount: Int
    var counterexampleSearch: HoloKnowledgeCounterexampleSearchStatus?
    var supportRefs: [HoloMemoryEvidenceRef]

    init(snapshot: HoloKnowledgeEvidenceSnapshot) {
        windowFrom = snapshot.observationWindowFrom
        windowTo = snapshot.observationWindowTo
        eventCount = snapshot.independentEventCount
        coveragePercent = snapshot.coveragePercent
        counterCount = snapshot.counterRefs.count
        counterexampleSearch = snapshot.counterexampleSearch
        supportRefs = snapshot.supportRefs
    }

    /// 规律型记录：从汇总证据与反例证据取数（sampleCount 无则用组成记录数）。
    init(record: HoloMemoryRecord) {
        let aggregate = record.evidenceRefs.first { $0.kind == .aggregateSnapshot }
        windowFrom = aggregate?.validFrom
        windowTo = aggregate?.validTo
        eventCount = aggregate?.sampleCount ?? record.evidenceRefs.filter { $0.kind != .aggregateSnapshot }.count
        coveragePercent = nil
        counterCount = record.counterEvidenceRefs.count
        counterexampleSearch = nil
        supportRefs = record.evidenceRefs.filter { $0.kind != .aggregateSnapshot }
    }
}

struct HoloMemoryEvidenceStatsList: View {
    let data: HoloMemoryEvidenceStatsData?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let data {
                statRow("观察窗口", windowRangeText(data))
                statRow("记录条数", data.eventCount > 0 ? "\(data.eventCount) 条独立记录" : "已记录")
                if let coverage = data.coveragePercent {
                    statRow("覆盖率", "\(Int((coverage * 100).rounded()))%")
                }
                statRow("例外", data.counterCount > 0 ? "\(data.counterCount) 次" : "无")
                if let search = data.counterexampleSearch {
                    statRow("反例检索", counterexampleText(search))
                }
                if !data.supportRefs.isEmpty {
                    statRow("组成记录", "")
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(data.supportRefs.prefix(5)) { ref in
                            Text("· \(HoloMemoryCenterViewModel.domainTitle(ref.sourceDomain))记录 · \(HoloMemorySourceLine.shortDate(ref.observedAt))")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        if data.supportRefs.count > 5 {
                            Text("等 \(data.supportRefs.count) 条")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.holoToolTextSecondary)
                        }
                    }
                    .padding(.leading, 4)
                }
            } else {
                Text("暂无完整数据。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 10))
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.holoToolText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func windowRangeText(_ data: HoloMemoryEvidenceStatsData) -> String {
        switch (data.windowFrom, data.windowTo) {
        case let (from?, to?):
            return "\(HoloMemorySourceLine.shortDate(from)) – \(HoloMemorySourceLine.shortDate(to))"
        case let (from?, nil):
            return "\(HoloMemorySourceLine.shortDate(from)) 起"
        case let (nil, to?):
            return "至 \(HoloMemorySourceLine.shortDate(to))"
        default:
            return "已记录的内容"
        }
    }

    private func counterexampleText(_ status: HoloKnowledgeCounterexampleSearchStatus) -> String {
        switch status {
        case .notSearched: return "未检索"
        case .searchedNoneFound: return "已检索，未见反例"
        case .searchedFound: return "已检索，存在反例"
        }
    }
}

/// 「已记住 · 你确认的理解」行（知识层确认条目：规律确认/发现保存）。
/// 两行式与记录行同宽：一句陈述 + 一句来源灰字；点陈述区展开完整依据。
struct HoloMemoryConfirmedKnowledgeRow: View {
    let knowledge: HoloResolvedKnowledge
    /// 「···」菜单动作（11-05 挑刺 P1#9：已记住条目此前零操作入口，
    /// 撤销横幅一消失错误记忆就无路可修）
    var onCorrect: (() -> Void)? = nil
    var onDisable: (() -> Void)? = nil

    @State private var showsFullEvidence = false
    @State private var showsDisableConfirm = false

    var body: some View {
        Button {
            withAnimation(HoloAnimation.standard) { showsFullEvidence.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolAction.opacity(0.85))
                        .padding(.top, 3)
                    Text(knowledge.displayText)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: showsFullEvidence ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.6))
                        .padding(.top, 3)
                    if onCorrect != nil || onDisable != nil {
                        Menu {
                            if let onCorrect {
                                Button {
                                    onCorrect()
                                } label: {
                                    Label("修改", systemImage: "pencil")
                                }
                            }
                            if onDisable != nil {
                                Button(role: .destructive) {
                                    showsDisableConfirm = true
                                } label: {
                                    Label("停用", systemImage: "pause.circle")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .padding(.top, -2)
                        .accessibilityLabel(Text(String(localized: "更多操作")))
                    }
                    Spacer(minLength: 0)
                }
                Text("\(knowledge.formationLabel) · 相关回答会参考")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                if showsFullEvidence {
                    HoloMemoryEvidenceStatsList(
                        data: knowledge.latestEvidenceSnapshot.map(HoloMemoryEvidenceStatsData.init(snapshot:))
                    )
                    .padding(.top, 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(HoloSpacing.md)
            .holoSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("memoryCenter.confirmedKnowledge.row")
        .alert("停用这条理解？", isPresented: $showsDisableConfirm) {
            Button("停用", role: .destructive) { onDisable?() }
            Button("保留", role: .cancel) {}
        } message: {
            Text("停用后不再用于回答；过去的记忆里可以随时重新启用。")
        }
    }
}

/// 「修改」：用户新陈述成为独立来源的修订（不制造行为次数）。
struct HoloMemoryKnowledgeCorrectionSheet: View {
    let original: String
    @Binding var text: String
    let onSave: () -> Void
    let onCancel: () -> Void

    @State private var showDiscardConfirm = false
    @FocusState private var isEditorFocused: Bool

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        !trimmedText.isEmpty && trimmedText != original.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func requestClose() {
        if hasUnsavedChanges {
            showDiscardConfirm = true
        } else {
            onCancel()
        }
    }

    var body: some View {
        HoloSheetScaffold(
            title: "改一下这条理解",
            onClose: requestClose,
            primaryTitle: "保存",
            primaryAction: onSave,
            primaryDisabled: !hasUnsavedChanges
        ) {
            VStack(alignment: .leading, spacing: HoloSpacing.md) {
                Text("Holo 的理解")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
                Text(original)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("你的说法")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
                TextEditor(text: $text)
                    .focused($isEditorFocused)
                    .frame(minHeight: 120)
                    .padding(HoloSpacing.sm)
                    .holoSurface()
                    .accessibilityIdentifier("memoryCenter.worthConfirming.correctionEditor")
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.vertical, HoloSpacing.md)
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(hasUnsavedChanges)
        .sheetDismissGuard { requestClose() }
        .unsavedChangesAlert(isPresented: $showDiscardConfirm, onConfirmDismiss: onCancel)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                isEditorFocused = true
            }
        }
    }
}
