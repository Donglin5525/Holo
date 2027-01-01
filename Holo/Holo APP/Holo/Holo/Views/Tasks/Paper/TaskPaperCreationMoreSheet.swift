//
//  TaskPaperCreationMoreSheet.swift
//  Holo
//
//  新建任务的「更多设置」面板（原型 09 屏）：
//  归属清单、放入象限（保留完整高精度高级项）、重复（指向同一份草稿）、
//  子任务、照片附件、备注。未设置象限保持 .unknown，不替用户打默认等级。
//

import SwiftUI
import PhotosUI

struct TaskPaperCreationMoreSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var repository: TodoRepository
    @ObservedObject var draft: TaskCreationDraft

    @Binding var hasRepeat: Bool
    @Binding var repeatType: RepeatType
    @Binding var pendingSubtasks: [String]
    @Binding var pendingImages: [UIImage]
    let onOpenRepeatEditor: () -> Void

    @State private var newSubtaskTitle: String = ""
    @State private var showPhotoPicker = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var showQuadrantPicker = false
    @State private var showAdvancedClassification = false
    @State private var showSubtaskSection = false
    @State private var showRepeatNeedsDateHint = false

    private var currentListName: String {
        guard let listID = draft.listID else { return String(localized: "收件箱") }
        return repository.findList(by: listID)?.name ?? String(localized: "收件箱")
    }

    private var quadrantSummary: String {
        if draft.importance == .unknown && draft.urgencyMode == .unknown {
            return String(localized: "未设置")
        }
        let q = draft.previewQuadrant
        if q != .unclassified {
            return q.displayTitle
        }
        return String(localized: "已部分设置")
    }

    private var repeatSummary: String {
        hasRepeat ? repeatType.displayTitle : String(localized: "不重复")
    }

    private var subtaskSummary: String {
        pendingSubtasks.isEmpty
            ? String(localized: "添加一步")
            : String(localized: "\(pendingSubtasks.count) 步")
    }

    private var attachmentSummary: String {
        pendingImages.isEmpty
            ? String(localized: "可选")
            : String(localized: "\(pendingImages.count) 张图片")
    }

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "补充内容"),
            onClose: {
                commitPendingSubtaskIfNeeded()
                dismiss()
            },
            primaryTitle: String(localized: "完成"),
            primaryAction: {
                commitPendingSubtaskIfNeeded()
                dismiss()
            },
            primaryDisabled: false,
            primaryActionColor: .holoToolAction,
            footerBackground: .holoToolBackground,
            footerShowsDivider: false
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    quadrantRow
                    if showQuadrantPicker {
                        quadrantPickerArea
                    }
                    HoloHairlineDivider()
                    repeatRow
                    if showRepeatNeedsDateHint {
                        Text(String(localized: "设置重复需要先选一个开始日期，将在时间面板中一并设置。"))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoInkSoft)
                            .padding(.bottom, 10)
                    }
                    HoloHairlineDivider()
                    subtaskRow
                    if showSubtaskSection || !pendingSubtasks.isEmpty {
                        subtaskEditorArea
                    }
                    HoloHairlineDivider()
                    attachmentRow
                    if !pendingImages.isEmpty {
                        attachmentPreviewStrip
                    }
                    HoloHairlineDivider()
                    noteSection
                }
                .padding(.horizontal, 22)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $selectedPhotos,
            maxSelectionCount: max(0, 9 - pendingImages.count),
            matching: .images,
            photoLibrary: .shared()
        )
        .onChange(of: selectedPhotos) { _, items in
            loadPhotos(items)
        }
        .presentationDetents([.height(540), .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - 1. 所属清单

    private var listRow: some View {
        let lists = repository.allActiveLists().renderable
        return HStack(spacing: 10) {
            Image(systemName: "list.bullet")
                .font(.system(size: 14))
                .foregroundStyle(Color.holoInkSoft)
                .frame(width: 20)
            Text(String(localized: "所属清单"))
                .font(.system(size: 15))
                .foregroundStyle(Color.holoInkDeep)
            Spacer()
            Picker(String(localized: "所属清单"), selection: Binding(
                get: { draft.listID },
                set: { draft.listID = $0; draft.markEdited() }
            )) {
                Text(String(localized: "收件箱")).tag(UUID?.none)
                ForEach(lists, id: \.id) { list in
                    Text(list.name).tag(Optional(list.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(Color.holoToolTextSecondary)
        }
        .frame(minHeight: 50)
    }

    // MARK: - 2. 放入象限（不强迫选，保留完整高精度设置）

    private var quadrantRow: some View {
        Button {
            HapticManager.selection()
            withAnimation(HoloAnimation.quick) {
                showQuadrantPicker.toggle()
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoInkSoft)
                    .frame(width: 20)
                Text(String(localized: "放入象限"))
                    .font(.system(size: 15))
                    .foregroundStyle(Color.holoInkDeep)
                Spacer()
                Text(quadrantSummary)
                    .font(.system(size: 14))
                    .foregroundStyle(
                        (draft.importance == .unknown && draft.urgencyMode == .unknown)
                            ? Color.holoInkSoft
                            : Color.holoInkDeep
                    )
                Image(systemName: showQuadrantPicker ? "chevron.up" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.holoInkFaint)
            }
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var quadrantPickerArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                quadrantChip(title: String(localized: "重要且紧急"), imp: .p1, urg: .p1)
                quadrantChip(title: String(localized: "重要不紧急"), imp: .p1, urg: .p3)
                quadrantChip(title: String(localized: "不重要但紧急"), imp: .p3, urg: .p1)
                quadrantChip(title: String(localized: "不重要不紧急"), imp: .p3, urg: .p3)
            }

            HStack {
                Button {
                    HapticManager.selection()
                    draft.importance = .unknown
                    draft.urgencyMode = .unknown
                    draft.markEdited()
                } label: {
                    Text(String(localized: "清除象限（保持未设置）"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoInkSoft)
                        .frame(minHeight: 36)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    HapticManager.selection()
                    withAnimation(HoloAnimation.quick) {
                        showAdvancedClassification.toggle()
                    }
                } label: {
                    Text(showAdvancedClassification ? String(localized: "收起高级等级") : String(localized: "高级等级…"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoToolAction)
                        .frame(minHeight: 36)
                }
                .buttonStyle(.plain)
            }

            if showAdvancedClassification {
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(localized: "重要性"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkSoft)
                    HStack(spacing: 6) {
                        ForEach([TaskImportance.unknown, .p1, .p2, .p3], id: \.self) { level in
                            advancedPill(title: level.displayTitle, selected: draft.importance == level) {
                                draft.importance = level
                                draft.markEdited()
                            }
                        }
                    }

                    Text(String(localized: "紧急性"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkSoft)
                        .padding(.top, 4)
                    HStack(spacing: 6) {
                        ForEach([TaskUrgencyMode.unknown, .auto, .p1, .p2, .p3], id: \.self) { mode in
                            advancedPill(title: mode.displayTitle, selected: draft.urgencyMode == mode) {
                                draft.urgencyMode = mode
                                draft.markEdited()
                            }
                        }
                    }
                }
                .padding(.bottom, 4)
            }
        }
        .padding(.bottom, 12)
    }

    private func quadrantChip(title: String, imp: TaskImportance, urg: TaskUrgencyMode) -> some View {
        let isSelected = draft.importance == imp && draft.urgencyMode == urg
        return Button {
            HapticManager.selection()
            if isSelected {
                draft.importance = .unknown
                draft.urgencyMode = .unknown
            } else {
                draft.importance = imp
                draft.urgencyMode = urg
            }
            draft.markEdited()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoToolBackground : Color.holoInkDeep)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color.holoInkDeep : Color.holoToolInset)
                )
        }
        .buttonStyle(.plain)
    }

    private func advancedPill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            HapticManager.selection()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.holoToolBackground : Color.holoToolTextSecondary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(minHeight: 30)
                .background(Capsule().fill(selected ? Color.holoInkDeep : Color.holoToolInset))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. 重复（指向同一份草稿，统一由时间与提醒面板编辑）

    private var repeatRow: some View {
        Button {
            HapticManager.selection()
            if !draft.hasDueDate {
                showRepeatNeedsDateHint = true
            }
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                onOpenRepeatEditor()
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "repeat")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoInkSoft)
                    .frame(width: 20)
                Text(String(localized: "重复"))
                    .font(.system(size: 15))
                    .foregroundStyle(Color.holoInkDeep)
                Spacer()
                Text(repeatSummary)
                    .font(.system(size: 14))
                    .foregroundStyle(hasRepeat ? Color.holoInkDeep : Color.holoInkSoft)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.holoInkFaint)
            }
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4. 子任务

    private var subtaskRow: some View {
        Button {
            HapticManager.selection()
            withAnimation(HoloAnimation.quick) {
                showSubtaskSection.toggle()
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checklist")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoInkSoft)
                    .frame(width: 20)
                Text(String(localized: "子任务"))
                    .font(.system(size: 15))
                    .foregroundStyle(Color.holoInkDeep)
                Spacer()
                Text(subtaskSummary)
                    .font(.system(size: 14))
                    .monospacedDigit()
                    .foregroundStyle(pendingSubtasks.isEmpty ? Color.holoInkSoft : Color.holoInkDeep)
                Image(systemName: (showSubtaskSection || !pendingSubtasks.isEmpty) ? "chevron.up" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.holoInkFaint)
            }
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var subtaskEditorArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(pendingSubtasks.enumerated()), id: \.offset) { idx, item in
                HStack(spacing: 10) {
                    Circle()
                        .strokeBorder(Color.holoToolBorder, lineWidth: 1.25)
                        .frame(width: 16, height: 16)
                    Text(item)
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        pendingSubtasks.remove(at: idx)
                        draft.markEdited()
                    } label: {
                        Text(String(localized: "移除"))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoInkSoft)
                            .frame(minHeight: 32)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                TextField(String(localized: "输入一步并回车…"), text: $newSubtaskTitle)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoToolText)
                    .tint(Color.holoToolAction)
                    .submitLabel(.done)
                    .onSubmit { commitPendingSubtaskIfNeeded() }
                Button(String(localized: "添加")) {
                    commitPendingSubtaskIfNeeded()
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.holoToolAction)
                .disabled(newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.bottom, 10)
        }
        .padding(.leading, 30)
    }

    private func commitPendingSubtaskIfNeeded() {
        let trimmed = newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingSubtasks.append(trimmed)
        newSubtaskTitle = ""
        draft.markEdited()
    }

    // MARK: - 5. 照片附件

    private var attachmentRow: some View {
        Button {
            HapticManager.selection()
            showPhotoPicker = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "photo")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoInkSoft)
                    .frame(width: 20)
                Text(String(localized: "照片附件"))
                    .font(.system(size: 15))
                    .foregroundStyle(Color.holoInkDeep)
                Spacer()
                Text(attachmentSummary)
                    .font(.system(size: 14))
                    .monospacedDigit()
                    .foregroundStyle(pendingImages.isEmpty ? Color.holoInkSoft : Color.holoInkDeep)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.holoInkFaint)
            }
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var attachmentPreviewStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(pendingImages.enumerated()), id: \.offset) { index, image in
                    ZStack(alignment: .topTrailing) {
                        #if canImport(UIKit)
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        #else
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        #endif
                        Button {
                            pendingImages.remove(at: index)
                            draft.markEdited()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.black.opacity(0.65)))
                        }
                        .buttonStyle(.plain)
                        .padding(3)
                    }
                }
            }
            .padding(.bottom, 12)
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task { @MainActor in
            selectedPhotos = []
            for item in items {
                let outcome = await PhotoLibraryImageLoader.loadImageData(from: item)
                if case .data(let data) = outcome, let img = UIImage(data: data) {
                    if pendingImages.count < 9 {
                        pendingImages.append(img)
                        draft.markEdited()
                    }
                }
            }
        }
    }

    // MARK: - 6. 备注

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "备注"))
                .font(.system(size: 13))
                .foregroundStyle(Color.holoInkSoft)
                .padding(.top, 14)

            TextField(
                String(localized: "补充一点内容…"),
                text: Binding(
                    get: { draft.note },
                    set: { draft.note = $0; draft.markEdited() }
                ),
                axis: .vertical
            )
            .font(.system(size: 15))
            .foregroundStyle(Color.holoInkDeep)
            .tint(Color.holoToolAction)
            .lineLimit(2...5)
            .padding(.bottom, 10)
        }
    }
}
