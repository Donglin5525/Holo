//
//  ScreenshotCaptureReviewView.swift
//  Holo
//
//  全能截图捕捉 · 统一待复核列表与确认详情页（1:1 对齐原型板块 03）
//  - 默认无卡（HoloHairlineDivider + 纸底），一页一橙（主按钮 .holoPrimaryFullWidth）
//  - 复合图支持账单 + 日程同屏勾选一次写入；单类支持待办 ↔ 想法原地纠偏
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

struct ScreenshotCaptureReviewListView: View {
    var initialDraftID: UUID? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.holoTopSheetClose) private var closeTopSheet
    @State private var drafts: [ScreenshotCaptureReviewSnapshot] = []
    @State private var path = NavigationPath()
    @State private var didRouteInitial = false

    var body: some View {
        NavigationStack(path: $path) {
            content
        }
        .holoSheetShell()
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .screenshotCaptureDidUpdate)) { _ in
            refresh()
        }
    }

    private var content: some View {
        Group {
            if drafts.isEmpty {
                emptyState
            } else {
                List {
                    Section {
                        ForEach(drafts) { draft in
                            NavigationLink(value: draft) {
                                row(for: draft)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    Task {
                                        await ScreenshotCaptureCoordinator.shared.discardReviewDraft(draftID: draft.draftID)
                                        refresh()
                                    }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    } footer: {
                        Text("未确认的内容不会落库，超过 7 天会自动清理。")
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                    .listRowBackground(Color.holoToolSurface)
                }
                .holoFormSurface()
            }
        }
        .navigationTitle(Text("待复核捕捉"))
        .toolbar {
            ToolbarItem(placement: HoloToolbarPlacement.topBarLeading) {
                Button {
                    if let closeTopSheet {
                        closeTopSheet()
                    } else {
                        dismiss()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .holoIconSize(.sm, weight: .medium)
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .accessibilityLabel(Text("关闭"))
            }
        }
        .navigationDestination(for: ScreenshotCaptureReviewSnapshot.self) { draft in
            ScreenshotCaptureReviewDetailView(draft: draft) {
                refresh()
            }
        }
        .onAppear {
            if !didRouteInitial,
               let initialDraftID,
               let match = drafts.first(where: { $0.draftID == initialDraftID }) {
                didRouteInitial = true
                path.append(match)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: HoloSpacing.md) {
            Spacer()
            HoloHairlineDivider()
                .frame(width: 44)
            Text("没有待确认的内容")
                .font(.holoEditorialSerif(size: 19, bold: true))
                .foregroundStyle(Color.holoToolText)
            Text("清晰的账单、待办与灵感都会直接静默保存；只有存在歧义或复合多落时，才会留在这里等你过目。")
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, HoloSpacing.xl)
            HoloHairlineDivider()
                .frame(width: 44)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.holoToolBackground)
    }

    private func row(for draft: ScreenshotCaptureReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(kindLabel(for: draft))
                    .holoText(.metadata)
                    .fontWeight(.semibold)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(kindTint(for: draft).opacity(0.14)))
                    .foregroundStyle(kindTint(for: draft))

                Text(primaryTitle(for: draft))
                    .holoText(.body)
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(2)
            }

            HStack {
                Text(draft.reasons.first?.userMessage ?? String(localized: "需要你确认后保存"))
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolWarning)
                Spacer()
                Text(DateFormatter.localizedString(from: draft.createdAt, dateStyle: .short, timeStyle: .short))
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func kindLabel(for draft: ScreenshotCaptureReviewSnapshot) -> String {
        switch draft.captureIntent {
        case "mixed": return String(localized: "复合内容")
        case "bill": return String(localized: "记账")
        case "task": return String(localized: "待办")
        case "thought": return String(localized: "想法")
        default: return String(localized: "捕捉")
        }
    }

    private func kindTint(for draft: ScreenshotCaptureReviewSnapshot) -> Color {
        switch draft.captureIntent {
        case "mixed": return .holoToolAction
        case "bill": return .holoError
        case "task": return .holoToolInfo
        case "thought": return .holoToolAI
        default: return .holoToolTextSecondary
        }
    }

    private func primaryTitle(for draft: ScreenshotCaptureReviewSnapshot) -> String {
        if draft.captureIntent == "mixed" {
            let left = draft.billAmountText ?? String(localized: "账单")
            let right = draft.tasks.first?.title ?? String(localized: "日程")
            return "\(left) · \(right)"
        }
        if let task = draft.tasks.first { return task.title }
        if let thought = draft.thought { return thought.title ?? thought.content }
        return draft.billMerchant ?? draft.billAmountText ?? String(localized: "截图捕捉")
    }

    private func refresh() {
        drafts = ScreenshotCaptureResultStore.shared.loadDraftsSync()
    }
}

// MARK: - 统一复核确认详情页

struct ScreenshotCaptureReviewDetailView: View {
    let draft: ScreenshotCaptureReviewSnapshot
    var onFinished: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var includeBill: Bool
    @State private var selectedTaskIndices: Set<Int>
    @State private var attachOriginalImage: Bool
    @State private var convertedToThoughtMode: Bool
    @State private var thoughtTitle: String
    @State private var thoughtContent: String
    @State private var evidenceImage: UIImage?
    @State private var showEvidenceSheet = false
    @State private var isSaving = false

    init(draft: ScreenshotCaptureReviewSnapshot, onFinished: @escaping () -> Void) {
        self.draft = draft
        self.onFinished = onFinished
        let hasBill = draft.billReceiptDraftID != nil
        _includeBill = State(initialValue: hasBill)
        _selectedTaskIndices = State(initialValue: Set(draft.tasks.indices))
        _attachOriginalImage = State(initialValue: draft.attachOriginalImage)
        let isPureThought = draft.captureIntent == "thought" && !hasBill && draft.tasks.isEmpty
        _convertedToThoughtMode = State(initialValue: isPureThought)
        _thoughtTitle = State(initialValue: draft.thought?.title ?? "")
        let fallbackContent = draft.tasks.map { item in
            item.subtasks.isEmpty ? item.title : "\(item.title)\n" + item.subtasks.joined(separator: "；")
        }.joined(separator: "\n")
        _thoughtContent = State(initialValue: draft.thought?.content ?? fallbackContent)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HoloSpacing.md) {
                evidenceHeader

                if convertedToThoughtMode {
                    thoughtEditorSection
                } else {
                    if draft.billReceiptDraftID != nil {
                        billSection
                    }
                    if !draft.tasks.isEmpty {
                        if draft.billReceiptDraftID != nil {
                            HoloHairlineDivider()
                                .padding(.vertical, 4)
                        }
                        tasksSection
                    }
                }

                if !convertedToThoughtMode && (!draft.tasks.isEmpty || draft.thought != nil) {
                    attachmentToggleRow
                }

                primaryActionButton

                if draft.billReceiptDraftID == nil && !draft.tasks.isEmpty {
                    Button(convertedToThoughtMode
                           ? String(localized: "← 切回待办候选")
                           : String(localized: "不是待办？改存为一条想法 →")) {
                        withAnimation(HoloAnimation.quick) {
                            convertedToThoughtMode.toggle()
                        }
                    }
                    .buttonStyle(.holoGhostInk)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.top, HoloSpacing.md)
            .padding(.bottom, HoloSpacing.xl)
        }
        .background(Color.holoToolBackground)
        .navigationTitle(Text("确认捕捉内容"))
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                Button("删除", role: .destructive) {
                    Task {
                        await ScreenshotCaptureCoordinator.shared.discardReviewDraft(draftID: draft.draftID)
                        onFinished()
                        dismiss()
                    }
                }
                .foregroundStyle(Color.holoToolError)
            }
        }
        .sheet(isPresented: $showEvidenceSheet) {
            ReceiptReviewEvidenceSheet(image: evidenceImage)
        }
        .onAppear(perform: loadEvidence)
    }

    private var evidenceHeader: some View {
        HStack(spacing: 12) {
            Button {
                showEvidenceSheet = true
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let evidenceImage {
                            platformImage(evidenceImage)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.holoToolInset
                                .overlay {
                                    Image(systemName: "photo")
                                        .holoIconSize(.sm)
                                        .foregroundStyle(Color.holoToolTextSecondary)
                                }
                        }
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Color.holoToolOnAction)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color.holoToolAction))
                        .overlay(Circle().stroke(Color.holoToolBackground, lineWidth: 1.5))
                        .offset(x: 4, y: 4)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("查看原图核对"))

            VStack(alignment: .leading, spacing: 3) {
                Text(headerSummary)
                    .holoText(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.holoToolText)
                Text("点击左侧缩略图可放大核对原图")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            Spacer()
        }
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { HoloHairlineDivider() }
    }

    private var billSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 8) {
                    Text("1. 记一笔")
                        .holoText(.supporting)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.holoToolText)
                    Text("支出")
                        .holoText(.metadata)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.holoToolAction.opacity(0.14)))
                        .foregroundStyle(Color.holoToolAction)
                }
                Spacer()
                Toggle("入账", isOn: $includeBill)
                    .labelsHidden()
                    .tint(Color.holoToolAction)
            }

            HStack(alignment: .firstTextBaseline) {
                Text(draft.billMerchant ?? String(localized: "消费账单"))
                    .holoText(.body)
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                if let amount = draft.billAmountText {
                    Text(amount)
                        .font(.holoHeroNumber(size: 26))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)
                }
            }
            .opacity(includeBill ? 1 : 0.4)
            .animation(HoloAnimation.quick, value: includeBill)
        }
    }

    private var tasksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(draft.billReceiptDraftID != nil ? "2. 建日程任务" : "待办候选")
                    .holoText(.supporting)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.holoToolText)
                Text("收件箱")
                    .holoText(.metadata)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.holoToolInfo.opacity(0.14)))
                    .foregroundStyle(Color.holoToolInfo)
                Spacer()
            }

            ForEach(Array(draft.tasks.enumerated()), id: \.offset) { index, task in
                let isSelected = selectedTaskIndices.contains(index)
                Button {
                    if isSelected {
                        selectedTaskIndices.remove(index)
                    } else {
                        selectedTaskIndices.insert(index)
                    }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .holoIconSize(.md)
                            .foregroundStyle(isSelected ? Color.holoToolAction : Color.holoToolTextSecondary)
                            .contentTransition(.symbolEffect(.replace))
                            .animation(HoloAnimation.quick, value: isSelected)
                            .padding(.top, 2)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.title)
                                .holoText(.body)
                                .foregroundStyle(Color.holoToolText)
                                .multilineTextAlignment(.leading)

                            if !task.subtasks.isEmpty {
                                ForEach(task.subtasks, id: \.self) { sub in
                                    Text("○ \(sub)")
                                        .holoText(.metadata)
                                        .foregroundStyle(Color.holoToolTextSecondary)
                                }
                            }

                            HStack(spacing: 6) {
                                if let due = task.dueDateText {
                                    Text(due)
                                        .holoText(.metadata)
                                        .monospacedDigit()
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.holoToolInset))
                                        .foregroundStyle(Color.holoToolTextSecondary)
                                }
                                if let start = task.plannedStartText {
                                    Text(start.suffix(5))
                                        .holoText(.metadata)
                                        .monospacedDigit()
                                        .foregroundStyle(Color.holoToolInfo)
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if index < draft.tasks.count - 1 {
                    HoloHairlineDivider()
                }
            }
        }
    }

    private var thoughtEditorSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("标题（可选）")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)

                TextField("留空也可以，保存后会自动整理摘要", text: $thoughtTitle)
                    .holoText(.body)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.holoToolInset))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("想法正文")
                    .holoText(.metadata)
                    .foregroundStyle(Color.holoToolTextSecondary)

                TextEditor(text: $thoughtContent)
                    .holoText(.body)
                    .frame(minHeight: 132)
                    .padding(8)
                    .scrollContentBackground(.hidden)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.holoToolInset))
            }

            attachmentToggleRow
        }
    }

    private var attachmentToggleRow: some View {
        VStack(spacing: 0) {
            HoloHairlineDivider()
            Toggle(isOn: $attachOriginalImage) {
                Text("保存时附带截图原图")
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
            }
            .tint(Color.holoToolAction)
            .padding(.vertical, 10)
            HoloHairlineDivider()
        }
    }

    private var primaryActionButton: some View {
        Button {
            saveAction()
        } label: {
            Text(saveButtonTitle)
        }
        .buttonStyle(.holoPrimaryFullWidth)
        .disabled(!canSave || isSaving)
        .padding(.top, 6)
    }

    private var headerSummary: String {
        if convertedToThoughtMode {
            return String(localized: "存为一条想法（保存后自动整理）")
        }
        if draft.billReceiptDraftID != nil && !draft.tasks.isEmpty {
            return String(localized: "识别到 1 笔账单 + \(draft.tasks.count) 条日程")
        }
        if !draft.tasks.isEmpty {
            return String(localized: "识别到 \(draft.tasks.count) 条待办候选")
        }
        return String(localized: "需要你确认捕捉内容")
    }

    private var selectedActionCount: Int {
        if convertedToThoughtMode {
            return thoughtContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1
        }
        return (includeBill && draft.billReceiptDraftID != nil ? 1 : 0) + selectedTaskIndices.count
    }

    private var canSave: Bool {
        selectedActionCount > 0
    }

    private var saveButtonTitle: String {
        if convertedToThoughtMode {
            return attachOriginalImage
                ? String(localized: "保存为想法（附原图）")
                : String(localized: "保存为想法")
        }
        if draft.billReceiptDraftID != nil {
            return selectedActionCount == 0
                ? String(localized: "请至少保留一项")
                : String(localized: "保存已选 \(selectedActionCount) 项")
        }
        return String(localized: "存入收件箱（\(selectedTaskIndices.count) 条）")
    }

    private func saveAction() {
        isSaving = true
        Task {
            let receipt = await ScreenshotCaptureCoordinator.shared.commitReviewDraft(
                draftID: draft.draftID,
                includeBill: includeBill,
                selectedTaskIndices: selectedTaskIndices,
                attachOriginalImage: attachOriginalImage,
                overrideThoughtTitle: convertedToThoughtMode ? thoughtTitle : nil,
                overrideThoughtContent: convertedToThoughtMode ? thoughtContent : nil
            )
            isSaving = false
            if let receipt {
                ScreenshotCaptureResultSurfacer.acknowledge(resultID: receipt.resultID)
                HoloToastCenter.shared.show(receipt.summaryText, type: .success, duration: 3)
                onFinished()
                dismiss()
            } else {
                HoloToastCenter.shared.show(String(localized: "保存没有成功，请重试"), type: .error)
            }
        }
    }

    private func loadEvidence() {
        guard let data = ScreenshotCaptureResultStore.shared.loadEvidenceImageDataSync(draftID: draft.draftID) else {
            return
        }
        evidenceImage = UIImage(data: data)
    }

    private func platformImage(_ image: UIImage) -> Image {
        #if canImport(UIKit)
        Image(uiImage: image)
        #else
        Image(nsImage: image)
        #endif
    }
}
