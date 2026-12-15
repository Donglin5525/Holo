//
//  HoloMemoryRecordDetailView.swift
//  Holo
//
//  单条记忆的用户说明、来源与反馈入口。
//

import SwiftUI

enum HoloMemoryRecordDetailChange {
    case updated(HoloMemoryRecord)
    case removed(String)
}

struct HoloMemoryRecordDetailView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var record: HoloMemoryRecord
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var showCorrection = false
    @State private var correctionText = ""
    @State private var showForgetConfirmation = false
    @State private var selectedEvidence: HoloMemoryEvidenceRef?
    @State private var liveEvidenceText: String?

    let onChange: (HoloMemoryRecordDetailChange) -> Void

    init(
        record: HoloMemoryRecord,
        onChange: @escaping (HoloMemoryRecordDetailChange) -> Void
    ) {
        _record = State(initialValue: record)
        self.onChange = onChange
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: HoloSpacing.lg) {
                summaryCard
                sourceSection
                feedbackSection

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle")
                        .font(.holoCaption)
                        .foregroundColor(.holoToolError)
                }
            }
            .padding(HoloSpacing.lg)
            // iPad 限宽：containerRelativeFrame 按容器全宽定宽会通铺，改背景通铺+内容限宽
            .holoContentColumn(paintsBackground: false)
        }
        .background(Color.holoBackground.ignoresSafeArea())
        .navigationTitle("这条记忆")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        // Mac：纸本弹层头（各调用方都把本页包在弹层 NavigationStack 根上；「完成」只是关闭，由 ✕ / Esc 承担）
        .holoMacSheetHeader(String(localized: "这条记忆"))
        #else
        .toolbar {
            ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
        #endif
        .sheet(isPresented: $showCorrection) {
            correctionSheet
        }
        .sheet(item: $selectedEvidence) { evidence in
            evidencePreviewSheet(evidence)
        }
        .holoBottomConfirm(
            isPresented: $showForgetConfirmation,
            title: String(localized: "不再使用这条记忆？"),
            message: String(localized: "只会删除当前这条记忆。如果之后出现新的证据，Holo 仍可能重新形成相似记忆。你原本的记录不会被删除。"),
            confirmTitle: String(localized: "不再使用")
        ) {
            Task { await apply(.noLongerUse) }
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HStack(spacing: HoloSpacing.xs) {
                Image(systemName: HoloMemoryDisplayGroup.group(for: record)?.icon ?? "brain")
                    .foregroundColor(.holoPrimary)
                Text(HoloMemoryDisplayGroup.group(for: record)?.title ?? "记忆")
                    .font(.holoLabel)
                    .foregroundColor(.holoTextSecondary)
                Spacer()
                if let badge = HoloMemoryFeedbackBadge(decision: record.userDecision) {
                    HoloMemoryFeedbackBadgeView(badge: badge)
                }
            }

            Text(record.displaySummary)
                .font(.holoBody)
                .foregroundColor(.holoTextPrimary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .firstTextBaseline) {
                Label(
                    HoloMemoryUserPresentation.durationTitle(for: record),
                    systemImage: HoloMemoryUserPresentation.durationIcon(for: record)
                )
                .font(.holoCaption)
                .foregroundColor(.holoPrimary)

                Spacer()

                Text(HoloMemoryUserPresentation.timeRange(for: record))
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextPlaceholder)
            }

            Text(HoloMemoryUserPresentation.durationExplanation(for: record))
                .font(.holoTinyLabel)
                .foregroundColor(.holoTextSecondary)
            if let status = HoloMemoryUserPresentation.degradedStatus(for: record) {
                Label(status, systemImage: "exclamationmark.circle")
                    .font(.holoCaption)
                    .foregroundColor(.orange)
            }
        }
        .padding(HoloSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.md)
                .stroke(Color.holoBorder.opacity(0.45), lineWidth: 1)
        )
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("查看来源")
                .font(.holoBody)
                .foregroundColor(.holoTextPrimary)

            Text(HoloMemoryUserPresentation.sourceSummary(for: record))
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)

            if record.evidenceRefs.isEmpty {
                Text("来源暂不可用，这条记忆不会用于 Holo 的回答。")
                    .font(.holoCaption)
                    .foregroundColor(.orange)
            } else {
                ForEach(record.evidenceRefs) { evidence in
                    evidenceRow(evidence)
                }
            }
        }
    }

    @ViewBuilder
    private func evidenceRow(_ evidence: HoloMemoryEvidenceRef) -> some View {
        // 汇总类证据没有单一出处，保持纯展示；其余可点：有详情页的直达，否则弹出处预览。
        if evidence.kind == .aggregateSnapshot {
            evidenceRowContent(evidence)
        } else {
            Button {
                handleEvidenceTap(evidence)
            } label: {
                HStack(alignment: .center, spacing: HoloSpacing.xs) {
                    evidenceRowContent(evidence)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.holoTextPlaceholder)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func evidenceRowContent(_ evidence: HoloMemoryEvidenceRef) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: HoloSpacing.xs) {
                Image(systemName: evidenceIcon(evidence.kind))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.holoPrimary)
                Text("\(evidence.sourceDomain.userFacingName) · \(evidenceTitle(evidence.kind))")
                    .font(.holoCaption)
                    .foregroundColor(.holoTextPrimary)
                Spacer()
                Text(evidence.observedAt.formatted(.dateTime.month().day()))
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextPlaceholder)
            }

            if let summary = evidence.summary,
               !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(summary)
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextSecondary)
                    .lineLimit(3)
            }
        }
        .padding(HoloSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
    }

    private func handleEvidenceTap(_ evidence: HoloMemoryEvidenceRef) {
        if let target = HoloMemoryEvidenceRouter.deepLinkTarget(for: evidence) {
            // 跳转前校验原始记录仍存活（不存在或已进回收站都视为已清除，让用户有感知）
            guard HoloMemoryEvidenceRouter.isSourceAlive(for: evidence) else {
                HoloToastCenter.shared.show("这条依据的原文已被删除", type: .info)
                return
            }
            dismiss()
            DeepLinkState.shared.navigate(to: target)
        } else {
            selectedEvidence = evidence
        }
    }

    private func evidencePreviewSheet(_ evidence: HoloMemoryEvidenceRef) -> some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    Label(
                        "\(evidence.sourceDomain.userFacingName) · \(evidenceTitle(evidence.kind))",
                        systemImage: evidenceIcon(evidence.kind)
                    )
                    .font(.holoLabel)
                    .foregroundColor(.holoPrimary)

                    Text(previewBody(for: evidence))
                        .font(.holoBody)
                        .foregroundColor(.holoTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("观察时间：\(evidence.observedAt.formatted(.dateTime.year().month().day()))")
                        .font(.holoTinyLabel)
                        .foregroundColor(.holoTextPlaceholder)

                    Text(evidence.kind == .explicitUserStatement
                         ? "这是你在对话里明确表达过的内容，Holo 据此形成了这条记忆。"
                         : "这是 Holo 形成这条记忆时依据的原始记录。")
                        .font(.holoTinyLabel)
                        .foregroundColor(.holoTextSecondary)
                }
                .padding(HoloSpacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
                // 弹层高度跟出处原文长短走，避免长段原文在半屏档被截断
                .holoContentFittedSheet(navigationBar: true)
            }
            .background(Color.holoBackground.ignoresSafeArea())
            .navigationTitle("记忆出处")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（「完成」只是收起，由 ✕ / Esc 承担）
            .holoMacSheetHeader(String(localized: "记忆出处"), onClose: { selectedEvidence = nil })
            #else
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                    Button("完成") { selectedEvidence = nil }
                }
            }
            #endif
            .task(id: evidence.id) {
                liveEvidenceText = nil
                liveEvidenceText = await HoloMemoryEvidenceSourceLookup.liveText(for: evidence)
            }
        }
    }

    /// 存量证据未保存摘要时按 sourceID 回查原文；查不到（已删除/不存在）才落占位文案。
    private func previewBody(for evidence: HoloMemoryEvidenceRef) -> String {
        if let summary = evidence.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            return summary
        }
        if let liveEvidenceText, !liveEvidenceText.isEmpty {
            return liveEvidenceText
        }
        return "原始记录已删除，无法显示当时的原文。"
    }

    private var feedbackSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("这条记忆对吗？")
                .font(.holoBody)
                .foregroundColor(.holoTextPrimary)

            HStack(spacing: HoloSpacing.sm) {
                feedbackButton("准确", icon: "checkmark", color: .holoSuccess) {
                    Task { await apply(.accurate) }
                }
                feedbackButton("不准确", icon: "xmark", color: .orange) {
                    Task { await apply(.inaccurate) }
                }
            }

            // 次级动作降权为轻量文字按钮：纠正/删除是低频操作，不该与主判断抢视觉权重。
            HStack(spacing: HoloSpacing.lg) {
                Button {
                    correctionText = record.displaySummary
                    showCorrection = true
                } label: {
                    Label("纠正", systemImage: "pencil")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                }
                .buttonStyle(.plain)

                Button {
                    showForgetConfirmation = true
                } label: {
                    Label("不再使用", systemImage: "eye.slash")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                }
                .buttonStyle(.plain)

                Spacer()
            }
        }
        .disabled(isWorking)
        .opacity(isWorking ? 0.6 : 1)
    }

    private func feedbackButton(
        _ title: String,
        icon: String,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.holoCaption)
                .foregroundColor(color)
                .frame(maxWidth: .infinity)
                .padding(.vertical, HoloSpacing.sm)
                .background(color.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm))
        }
        .buttonStyle(.plain)
    }

    private var correctionSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: HoloSpacing.md) {
                Text("写下更准确的说法")
                    .font(.holoBody)
                    .foregroundColor(.holoTextPrimary)

                TextEditor(text: $correctionText)
                    .font(.holoCaption)
                    .padding(HoloSpacing.sm)
                    .frame(minHeight: 150)
                    .scrollContentBackground(.hidden)
                    .background(Color.holoCardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))

                Text("纠正后，Holo 会优先使用你确认过的版本。")
                    .font(.holoTinyLabel)
                    .foregroundColor(.holoTextSecondary)

                Spacer()
            }
            .padding(HoloSpacing.lg)
            .background(Color.holoBackground.ignoresSafeArea())
            .navigationTitle("纠正记忆")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（✕ 与原「取消」一致，只收起纠正弹层）
            .holoMacSheetHeader(String(localized: "纠正记忆"), onClose: { showCorrection = false }) {
                HoloMacSheetPrimaryButton(
                    title: String(localized: "保存"),
                    isEnabled: !correctionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ) {
                    Task { await saveCorrection() }
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showCorrection = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await saveCorrection() } }
                        .disabled(correctionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            #endif
        }
        .presentationDetents([.medium, .large])
    }

    @MainActor
    private func apply(_ action: HoloMemoryFeedbackAction) async {
        isWorking = true
        errorMessage = nil
        do {
            let repository = try await HoloMemoryRuntime.shared.repository()
            let service = HoloMemoryFeedbackService(store: repository)
            guard try await service.apply(action, to: record.id) else {
                throw HoloMemoryFeedbackError.recordNotFound
            }
            switch action {
            case .accurate, .inaccurate:
                if let persisted = try await repository.fetch(id: record.id) {
                    record = persisted
                } else {
                    switch action {
                    case .accurate:
                        record.userDecision = .confirmed
                        record.state = .active
                    case .inaccurate:
                        record.userDecision = .rejected
                        record.state = .suppressed
                    case .noLongerUse:
                        break
                    }
                }
                onChange(.updated(record))
            case .noLongerUse:
                onChange(.removed(record.id))
                dismiss()
            }
        } catch {
            errorMessage = "这次操作没有保存成功，请稍后重试。"
        }
        isWorking = false
    }

    @MainActor
    private func saveCorrection() async {
        isWorking = true
        errorMessage = nil
        do {
            let repository = try await HoloMemoryRuntime.shared.repository()
            let service = HoloMemoryFeedbackService(store: repository)
            record = try await service.correct(id: record.id, summary: correctionText)
            onChange(.updated(record))
            showCorrection = false
        } catch HoloMemoryFeedbackError.emptyCorrection {
            errorMessage = "请先写下更准确的内容。"
        } catch {
            errorMessage = "纠正没有保存成功，请稍后重试。"
        }
        isWorking = false
    }

    private func evidenceTitle(_ kind: HoloMemoryEvidenceKind) -> String {
        switch kind {
        case .entityRef: return "具体记录"
        case .aggregateSnapshot: return "一段时间的汇总"
        case .explicitUserStatement: return "你明确说过的内容"
        }
    }

    private func evidenceIcon(_ kind: HoloMemoryEvidenceKind) -> String {
        switch kind {
        case .entityRef: return "doc.text"
        case .aggregateSnapshot: return "chart.bar"
        case .explicitUserStatement: return "person.crop.circle.badge.checkmark"
        }
    }
}
