//
//  ChatThinkingCapsuleView.swift
//  Holo
//
//  Holo AI 思考与记忆/数据调用胶囊（2026-12-26 东林拍板升级 B 方案：靛灰引文笺）。
//  - 默认收起 1 行（全宽暖纸嵌槽胶囊，不抢正文焦点）；
//  - 思考中展示四点靛灰呼吸矩阵 + 当前步骤文案 + 步骤进度；
//  - 命中高价值隐性推断（记忆/档案/分类习惯/活跃习惯）时，收起态亮出极淡靛灰描边与两段式点题文案，
//    展开态以靛灰左竖线 + 刊物衬线引文呈现「为什么这样判断」，下方挂可点击的记忆/规则/档案依据与纠偏入口；
//  - 常规直白记录保持极简暖灰态，绝不对常识说废话；纯闲聊自动退场。
//

import SwiftUI

struct ChatThinkingCapsuleView: View {
    let trace: ChatThinkingTrace

    @State private var isExpanded: Bool = false
    @State private var loadedMemories: [String: HoloMemoryRecord] = [:]
    @State private var removedMemoryIDs: Set<String> = []
    @State private var selectedMemoryRecord: HoloMemoryRecord?
    @State private var showProfileEditor: Bool = false
    @State private var editingTransaction: Transaction?
    @State private var liveTransactionRevision: Int = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var activeInference: ChatThinkingInference? {
        guard trace.status == .completed else { return nil }
        return trace.inference
    }

    private var hasHighlightInference: Bool {
        activeInference != nil
    }

    var body: some View {
        let cornerRadius: CGFloat = (isExpanded || hasHighlightInference) ? 16 : 18
        let borderColor: Color = hasHighlightInference
            ? Color.holoToolAI.opacity(0.26)
            : Color.holoToolBorder

        VStack(alignment: .leading, spacing: 0) {
            triggerRow

            if isExpanded && trace.hasExpandableDetail {
                Rectangle()
                    .fill(Color.holoToolBorder)
                    .frame(height: 0.5)

                expandedBody
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.holoToolInset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(borderColor, lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .sheet(item: $selectedMemoryRecord) { record in
            NavigationStack {
                HoloMemoryRecordDetailView(record: record, onChange: { change in
                    if case .removed(let id) = change {
                        loadedMemories.removeValue(forKey: id)
                        removedMemoryIDs.insert(id)
                    }
                })
            }
        }
        .sheet(isPresented: $showProfileEditor) {
            NavigationStack {
                HoloProfileEditorView()
            }
        }
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionSheet(editingTransaction: transaction) { _ in
                liveTransactionRevision &+= 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
            guard activeInference?.targetEntityType == "transaction" else { return }
            liveTransactionRevision &+= 1
        }
        .task(id: memoryLoadKey) {
            guard isExpanded else { return }
            await loadMemoryRecordsIfNeeded()
        }
        .onChange(of: isExpanded) { _, expanded in
            if expanded {
                Task { await loadMemoryRecordsIfNeeded() }
            }
        }
    }

    private var memoryLoadKey: String {
        trace.memoryReferences.map(\.id).joined(separator: ",")
    }

    // MARK: - 顶部单行胶囊触发区

    private var triggerRow: some View {
        Button {
            guard trace.hasExpandableDetail else { return }
            HapticManager.selection()
            withAnimation(.easeInOut(duration: 0.22)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                leadingStatusIcon

                if let inference = activeInference {
                    inferenceTriggerHeadline(inference)
                } else {
                    Text(trace.collapsedSummaryText)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(trace.status == .running ? Color.holoToolText : Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .id(trace.collapsedSummaryText)
                        .transition(.opacity)
                }

                Spacer(minLength: 4)

                if let meta = trailingMetaText {
                    Text(meta)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.72))
                }

                if trace.hasExpandableDetail {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.65))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(minHeight: hasHighlightInference ? 38 : 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!trace.hasExpandableDetail)
        .accessibilityLabel(Text(activeInference?.headline ?? trace.collapsedSummaryText))
        .accessibilityHint(
            Text(trace.hasExpandableDetail
                 ? (isExpanded ? "点按收起思考过程与调用依据" : "点按展开查看步骤、调用的记忆与数据")
                 : "")
        )
    }

    private var trailingMetaText: String? {
        if let progress = trace.runningProgressText {
            return progress
        }
        return trace.elapsedText
    }

    @ViewBuilder
    private func inferenceTriggerHeadline(_ inference: ChatThinkingInference) -> some View {
        let _ = liveTransactionRevision
        let displayBadge = effectiveResultBadge(for: inference)
        HStack(spacing: 5) {
            Text(inference.headline)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.holoToolAI)
                .lineLimit(1)

            if let badge = displayBadge, !badge.isEmpty {
                Text("· \(badge)")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    /// 若关联账单已被用户手动修改分类，顶部胶囊同步反映当前最新分类，避免与下方卡片打架
    private func effectiveResultBadge(for inference: ChatThinkingInference) -> String? {
        guard let liveTx = resolvedAdjustmentTransaction(for: inference),
              let liveCat = liveTx.category?.name.trimmingCharacters(in: .whitespacesAndNewlines),
              !liveCat.isEmpty else {
            return inference.resultBadge
        }
        if let badge = inference.resultBadge, !badge.isEmpty {
            if badge == String(localized: "归入\(liveCat)") || badge.hasSuffix("→ \(liveCat)") {
                return badge
            }
            return String(localized: "已改为\(liveCat)")
        }
        return inference.resultBadge
    }

    @ViewBuilder
    private var leadingStatusIcon: some View {
        switch trace.status {
        case .running:
            HoloThinkingDotMatrix(animate: !reduceMotion && scenePhase == .active)
        case .completed:
            if activeInference != nil {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.holoToolAI.opacity(0.12))
                        .frame(width: 16, height: 16)
                    Circle()
                        .fill(Color.holoToolAI)
                        .frame(width: 6, height: 6)
                }
            } else if trace.steps.contains(where: { $0.state == .failed }) {
                statusCircle(bg: Color.holoErrorLight, fg: Color.holoToolError, symbol: "exclamationmark")
            } else if !trace.steps.isEmpty && trace.steps.allSatisfy({ $0.detail == "等待确认" || $0.detail == "已有进行中专注" }) {
                statusCircle(bg: Color.holoToolInset, fg: Color.holoToolTextSecondary, symbol: "ellipsis")
            } else {
                statusCircle(bg: Color.holoSuccessLight, fg: Color.holoToolSuccess, symbol: "checkmark")
            }
        case .stopped, .failed:
            statusCircle(bg: Color.holoErrorLight, fg: Color.holoToolError, symbol: "xmark")
        }
    }

    private func statusCircle(bg: Color, fg: Color, symbol: String) -> some View {
        ZStack {
            Circle()
                .fill(bg)
                .frame(width: 15, height: 15)
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(fg)
        }
    }

    // MARK: - 展开后的同材质纸笺内容区

    private var expandedBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let inference = activeInference {
                inferenceExpandedSection(inference)
            } else {
                if !trace.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(trace.steps) { step in
                            stepRow(step)
                        }
                    }
                }

                if !trace.memoryReferences.isEmpty || trace.usedProfileBrief {
                    if !trace.steps.isEmpty {
                        dashedDivider
                    }
                    memoryAndProfileSection
                }
            }

            if !trace.dataSources.isEmpty {
                if activeInference != nil || !trace.steps.isEmpty || !trace.memoryReferences.isEmpty || trace.usedProfileBrief {
                    dashedDivider
                }
                dataSourcesSection
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 12)
    }

    // MARK: - B 方案：靛灰引文笺展开区

    @ViewBuilder
    private func inferenceExpandedSection(_ inference: ChatThinkingInference) -> some View {
        // 1. 左侧靛灰竖线 + 刊物衬线引文
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color.holoToolAI)
                .frame(width: 2)

            Text(inference.reason)
                .font(.custom("HoloNoteSerif-Regular", fixedSize: 13))
                .foregroundStyle(Color.holoToolText)
                .lineSpacing(3.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)

        // 2. 来源依据标签行（本地规则 / 记忆 / 个人档案）
        let hasSources = (inference.sourceLabel != nil && inference.sourceSummary != nil)
            || !visibleMemoryReferences.isEmpty
            || trace.usedProfileBrief
        if hasSources {
            VStack(alignment: .leading, spacing: 6) {
                if let label = inference.sourceLabel, let summary = inference.sourceSummary,
                   !label.isEmpty, !summary.isEmpty {
                    inferenceSourceChipRow(
                        tag: label,
                        text: summary,
                        interactive: resolvedAdjustmentTransaction(for: inference) != nil
                    ) {
                        if let tx = resolvedAdjustmentTransaction(for: inference) {
                            HapticManager.selection()
                            editingTransaction = tx
                        }
                    }
                }

                ForEach(visibleMemoryReferences) { ref in
                    let record = loadedMemories[ref.id]
                    let text = (record?.displaySummary.isEmpty == false ? record!.displaySummary : (ref.summary.isEmpty ? ref.title : ref.summary))
                    inferenceSourceChipRow(
                        tag: ref.title.isEmpty ? String(localized: "长期记忆") : ref.title,
                        text: text,
                        interactive: record != nil
                    ) {
                        if let record {
                            HapticManager.selection()
                            selectedMemoryRecord = record
                        }
                    }
                }

                if trace.usedProfileBrief {
                    inferenceSourceChipRow(
                        tag: String(localized: "个人档案"),
                        text: String(localized: "已参考你的个人档案"),
                        interactive: true
                    ) {
                        HapticManager.selection()
                        showProfileEditor = true
                    }
                }
            }
        }

        // 3. 底部执行摘要 + 快捷纠偏入口
        HStack(spacing: 8) {
            if let footerText = inferenceFooterSummary {
                Text(footerText)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if canAdjustInference(inference) {
                Button {
                    HapticManager.selection()
                    triggerInferenceAdjustment(inference)
                } label: {
                    Text("推断不对？去调整")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .underline()
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 2)
    }

    private func inferenceSourceChipRow(
        tag: String,
        text: String,
        interactive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(tag)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolAI)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.holoToolAI.opacity(0.11))
                    )

                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if interactive {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.55))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.holoToolSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.holoToolBorder, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .disabled(!interactive)
    }

    private var inferenceFooterSummary: String? {
        guard let step = trace.steps.first else { return nil }
        let title = step.displayTitle(traceStatus: trace.status)
        if let detail = step.detail, !detail.isEmpty {
            return "\(title) · \(detail)"
        }
        return title
    }

    private func displayTitle(for step: ChatThinkingStep) -> String {
        step.displayTitle(traceStatus: trace.status)
    }

    private func resolvedAdjustmentTransaction(for inference: ChatThinkingInference) -> Transaction? {
        guard inference.targetEntityType == "transaction",
              let idStr = inference.targetEntityId,
              let txId = UUID(uuidString: idStr) else {
            return nil
        }
        return FinanceRepository.shared.findTransaction(by: txId)
    }

    private func canAdjustInference(_ inference: ChatThinkingInference) -> Bool {
        if resolvedAdjustmentTransaction(for: inference) != nil {
            return true
        }
        if let firstMem = visibleMemoryReferences.first, loadedMemories[firstMem.id] != nil {
            return true
        }
        return trace.usedProfileBrief
    }

    private func triggerInferenceAdjustment(_ inference: ChatThinkingInference) {
        if let tx = resolvedAdjustmentTransaction(for: inference) {
            editingTransaction = tx
            return
        }
        if let firstMem = visibleMemoryReferences.first, let record = loadedMemories[firstMem.id] {
            selectedMemoryRecord = record
            return
        }
        if trace.usedProfileBrief {
            showProfileEditor = true
        }
    }

    private func stepRow(_ step: ChatThinkingStep) -> some View {
        HStack(alignment: .top, spacing: 9) {
            stepIcon(for: step.state)
                .padding(.top, 2)

            Text(displayTitle(for: step))
                .font(.system(size: 12.5))
                .foregroundStyle(stepTextColor(for: step.state))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let detail = step.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func stepIcon(for state: ChatThinkingStep.StepState) -> some View {
        switch state {
        case .running:
            HoloThinkingDotMatrix(animate: !reduceMotion && scenePhase == .active)
        case .done:
            statusCircle(bg: Color.holoSuccessLight, fg: Color.holoToolSuccess, symbol: "checkmark")
        case .failed:
            statusCircle(bg: Color.holoErrorLight, fg: Color.holoToolError, symbol: "xmark")
        case .pending:
            Circle()
                .stroke(Color.holoToolBorder, lineWidth: 1.4)
                .frame(width: 13, height: 13)
                .padding(.horizontal, 1)
        }
    }

    private func stepTextColor(for state: ChatThinkingStep.StepState) -> Color {
        switch state {
        case .running: return .holoToolText
        case .done: return .holoToolTextSecondary
        case .failed: return .holoToolError
        case .pending: return .holoToolTextSecondary.opacity(0.6)
        }
    }

    // MARK: - 调用的记忆与个人档案区

    private var visibleMemoryReferences: [ChatThinkingMemoryRef] {
        trace.memoryReferences.filter { !removedMemoryIDs.contains($0.id) }
    }

    private var memoryAndProfileSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(memorySectionHeading)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.8))

            if visibleMemoryReferences.isEmpty && !trace.memoryReferences.isEmpty {
                Text("相关记忆已被移除")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.75))
                    .padding(.vertical, 2)
            } else {
                ForEach(visibleMemoryReferences) { ref in
                    memoryReferenceRow(ref)
                }
            }

            if trace.usedProfileBrief {
                Button {
                    HapticManager.selection()
                    showProfileEditor = true
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(Color.holoToolAI.opacity(0.65))
                            .frame(width: 5, height: 5)
                        Text("已参考你的个人档案")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.55))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.holoToolSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(Color.holoToolBorder, lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var memorySectionHeading: String {
        if !visibleMemoryReferences.isEmpty {
            return String(localized: "调用的记忆（\(visibleMemoryReferences.count)）")
        }
        if !trace.memoryReferences.isEmpty {
            return String(localized: "调用的记忆")
        }
        return String(localized: "个人背景参考")
    }

    private func memoryReferenceRow(_ ref: ChatThinkingMemoryRef) -> some View {
        let resolvedRecord = loadedMemories[ref.id]
        let displayText: String = {
            if let summary = resolvedRecord?.displaySummary, !summary.isEmpty {
                return summary
            }
            if !ref.summary.isEmpty {
                return ref.summary
            }
            return ref.title
        }()

        return Button {
            if let record = resolvedRecord {
                HapticManager.selection()
                selectedMemoryRecord = record
            }
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(Color.holoToolAI)
                    .frame(width: 5, height: 5)

                Text(displayText)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if resolvedRecord != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.55))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.holoToolSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.holoToolBorder, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .disabled(resolvedRecord == nil)
    }

    // MARK: - 读取的生活数据芯片区

    private var dataSourcesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("读取的生活数据")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.8))

            HoloThinkingWrapLayout(spacing: 6) {
                ForEach(trace.dataSources) { source in
                    HStack(spacing: 4) {
                        Text(source.domainLabel)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolText)
                        Text("·")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.6))
                        Text(source.summary)
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.holoToolSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(Color.holoToolBorder, lineWidth: 0.5)
                    )
                }
            }
        }
    }

    private var dashedDivider: some View {
        Rectangle()
            .fill(Color.holoToolBorder.opacity(0.75))
            .frame(height: 0.5)
    }

    // MARK: - 按需拉取记忆实体（支持点入详情与编辑/遗忘）

    private func loadMemoryRecordsIfNeeded() async {
        let idsToFetch = trace.memoryReferences
            .map(\.id)
            .filter { !$0.hasPrefix("legacy-") && loadedMemories[$0] == nil }
        guard !idsToFetch.isEmpty else { return }
        guard let repository = try? await HoloMemoryRuntime.shared.repository() else { return }
        for id in idsToFetch.prefix(8) {
            if let record = try? await repository.fetch(id: id) {
                await MainActor.run {
                    loadedMemories[id] = record
                }
            }
        }
    }
}

// MARK: - 四点靛灰呼吸矩阵（致敬反重力节奏，采用 Holo AI 靛灰克制表达）

private struct HoloThinkingDotMatrix: View {
    let animate: Bool
    @State private var phase: Int = 0

    private let order = [0, 1, 3, 2]

    var body: some View {
        VStack(spacing: 2.5) {
            HStack(spacing: 2.5) {
                dot(index: 0)
                dot(index: 1)
            }
            HStack(spacing: 2.5) {
                dot(index: 2)
                dot(index: 3)
            }
        }
        .frame(width: 15, height: 15)
        .task(id: animate) {
            guard animate else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 260_000_000)
                guard !Task.isCancelled else { break }
                withAnimation(.easeInOut(duration: 0.24)) {
                    phase = (phase + 1) % 4
                }
            }
        }
    }

    private func dot(index: Int) -> some View {
        let activeDot = order[phase]
        let isHighlighted = animate ? (index == activeDot) : (index == 0 || index == 3)
        return Circle()
            .fill(Color.holoToolAI)
            .opacity(isHighlighted ? 1.0 : 0.28)
            .scaleEffect(isHighlighted ? 1.05 : 0.85)
            .frame(width: 4.5, height: 4.5)
    }
}

// MARK: - 轻量换行流式布局（用于数据源标签芯片）

private struct HoloThinkingWrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > maxWidth, currentX > 0 {
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : currentX, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > bounds.maxX, currentX > bounds.minX {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
