//
//  RecycleBinView.swift
//  Holo
//
//  回收站（「最近删除」）：按删除事件分组展示清空批次
//
//  - 事件卡：时间 / 涉及模块 / 条数 / 剩余天数
//  - 事件详情：模块分节 + 恢复（含冲突预检）+ 立即清除
//  - 恢复预览：疑似与新数据重复的条目默认跳过，可勾选强制恢复
//

import SwiftUI

private let recycleBinDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "yyyy年M月d日 HH:mm"
    return formatter
}()

// MARK: - 回收站主页（事件列表）

struct RecycleBinView: View {

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var recycleBin = RecycleBinService.shared

    @State private var selectedBatch: RecycleBinBatchInfo?
    @State private var showPurgeAllAlert = false
    @StateObject private var purgeAction = HoloAsyncActionState()

    var body: some View {
        NavigationStack {
            VStack(spacing: HoloSpacing.md) {
                if let error = purgeAction.errorMessage {
                    HoloInlineState(kind: .failure,
                                    message: String(localized: "清空失败：\(error)"),
                                    actionTitle: String(localized: "重试")) {
                        showPurgeAllAlert = true
                    }
                    .padding(.horizontal, HoloSpacing.page)
                }
                if purgeAction.isRunning {
                    HoloInlineState(kind: .loading, message: String(localized: "正在清空回收站…"))
                        .padding(.horizontal, HoloSpacing.page)
                }
                if recycleBin.batches.isEmpty {
                    emptyState
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: HoloSpacing.md) {
                            ForEach(recycleBin.batches) { batch in
                                NavigationLink {
                                    RecycleBinBatchDetailView(batch: batch)
                                } label: {
                                    batchCard(batch)
                                }
                                .buttonStyle(PlainButtonStyle())
                                .disabled(purgeAction.isRunning)
                            }
                        }
                        .padding(HoloSpacing.lg)
                    }
                }
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            .navigationTitle("最近删除")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（「完成」只是关闭，由 ✕ / Esc 承担，清空中不响应；右侧次要动作「清空最近删除」）
            .holoMacSheetHeader(String(localized: "最近删除"), onClose: {
                guard !purgeAction.isRunning else { return }
                dismiss()
            }) {
                if !recycleBin.batches.isEmpty {
                    HoloMacHeaderGhostButton(
                        title: String(localized: "清空最近删除"),
                        foregroundColor: .holoToolError
                    ) { showPurgeAllAlert = true }
                    .disabled(purgeAction.isRunning)
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(purgeAction.isRunning)
                }
                ToolbarItem(placement: .destructiveAction) {
                    if !recycleBin.batches.isEmpty {
                        Button("清空最近删除") { showPurgeAllAlert = true }
                            .foregroundColor(.holoToolError)
                            .disabled(purgeAction.isRunning)
                    }
                }
            }
            #endif
        }
        .task {
            await recycleBin.reloadBatches()
        }
        .interactiveDismissDisabled(purgeAction.isRunning)
        .holoBottomConfirm(
            isPresented: $showPurgeAllAlert,
            title: String(localized: "清空最近删除"),
            message: String(localized: "最近删除内的所有数据将被立即彻底删除，无法恢复。"),
            confirmTitle: String(localized: "彻底删除"),
            presentation: .sheet
        ) {
            Task { await purgeAll() }
        }
    }

    // MARK: - 子视图

    private var emptyState: some View {
        VStack(spacing: HoloSpacing.md) {
            Image(systemName: "trash.slash")
                .font(.system(size: 40))
                .foregroundColor(.holoToolTextSecondary)
            Text(String(localized: "最近删除是空的"))
                .font(.holoBody)
                .foregroundColor(.holoToolTextSecondary)
            Text("清空模块数据后，30 天内可在这里恢复")
                .holoText(.metadata)
                .foregroundColor(.holoToolTextSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func batchCard(_ batch: RecycleBinBatchInfo) -> some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 16))
                    .foregroundColor(.holoPrimary)

                Text(recycleBinDateFormatter.string(from: batch.createdAt))
                    .holoText(.metadata)
                    .foregroundColor(.holoToolText)

                Spacer()

                Text("还剩 \(batch.daysRemaining) 天")
                    .holoText(.metadata)
                    .foregroundColor(batch.daysRemaining <= 3 ? .holoToolError : .holoToolTextSecondary)
            }

            Text(batch.summary ?? (batch.isGlobalScope ? String(localized: "清空所有数据") : String(localized: "清空数据")))
                .holoText(.body)
                .foregroundColor(.holoToolText)

            FlowLayout(spacing: HoloSpacing.sm, constrainsSubviewWidth: true) {
                ForEach(batch.modules) { module in
                    moduleChip(module, count: batch.moduleCounts[module] ?? 0)
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .contentShape(Rectangle())
    }

    private func moduleChip(_ module: RecycleBinModule, count: Int) -> some View {
        HStack(spacing: 4) {
            Text(module.displayName)
                .lineLimit(1)
                .truncationMode(.tail)
            Text("·\(count)")
                .foregroundColor(.holoToolTextSecondary)
                .fixedSize()
        }
        .holoText(.metadata)
        .foregroundColor(.holoToolText)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.holoPrimary.opacity(0.08)))
    }

    // MARK: - 逻辑

    private func purgeAll() async {
        await purgeAction.run {
            try await recycleBin.purgeAll()
            HoloToastCenter.shared.show(String(localized: "最近删除已清空"), type: .success)
        }
    }
}

// MARK: - 事件详情

struct RecycleBinBatchDetailView: View {

    let batch: RecycleBinBatchInfo

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var recycleBin = RecycleBinService.shared

    @State private var isPreparingRestore = false
    @State private var showRestoreConfirm = false
    @State private var showPurgeAlert = false
    @State private var restorePreview: RestorePreviewReport?
    @State private var showConflictSheet = false
    @State private var isRestoring = false
    @State private var isPurging = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: HoloSpacing.lg) {
                infoCard

                ForEach(batch.modules) { module in
                    moduleRow(module, count: batch.moduleCounts[module] ?? 0)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .holoText(.metadata)
                        .foregroundColor(.holoToolError)
                }

                VStack(spacing: HoloSpacing.md) {
                    restoreButton
                    purgeButton
                }
            }
            .padding(HoloSpacing.lg)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .navigationTitle("删除事件")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        // Mac：弹层栈内推入的子页，用纸本子页头（返回钮）
        .holoMacSubpage(String(localized: "删除事件"))
        .alert("恢复数据", isPresented: $showRestoreConfirm) {
            Button("取消", role: .cancel) {}
            Button("恢复", role: .none) {
                Task { await performRestore(skipIds: []) }
            }
        } message: {
            let preview = restorePreview
            if let preview, preview.hasConflicts {
                return Text("检测到 \(preview.conflicts.count) 条疑似重复数据将跳过，其余 \(preview.restorableCount) 条将恢复。")
            }
            return Text("将恢复 \(preview?.restorableCount ?? batch.totalRemaining) 条数据到原模块。")
        }
        .alert("立即清除", isPresented: $showPurgeAlert) {
            Button("取消", role: .cancel) {}
            Button("彻底删除", role: .destructive) {
                Task { await performPurge() }
            }
        } message: {
            Text("这批数据将被立即彻底删除，无法恢复。")
        }
        .sheet(isPresented: $showConflictSheet) {
            if let preview = restorePreview, preview.hasConflicts {
                RestoreConflictSheet(batch: batch, preview: preview) { forcedIds in
                    let skip = Set(preview.conflicts.map(\.id)).subtracting(forcedIds)
                    Task {
                        await performRestore(skipIds: skip)
                    }
                }
            }
        }
        .navigationBarBackButtonHidden(isRestoring || isPurging)
        .interactiveDismissDisabled(isRestoring || isPurging)
    }

    // MARK: - 子视图

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack {
                Text(batch.summary ?? String(localized: "清空数据"))
                    .font(.holoBody)
                    .fontWeight(.semibold)
                    .foregroundColor(.holoToolText)
                Spacer()
                Text("还剩 \(batch.daysRemaining) 天")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(batch.daysRemaining <= 3 ? .holoError : .holoToolTextSecondary)
            }
            Text(recycleBinDateFormatter.string(from: batch.createdAt))
                .holoText(.metadata)
                .foregroundColor(.holoToolTextSecondary)
        }
        .padding(HoloSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    private func moduleRow(_ module: RecycleBinModule, count: Int) -> some View {
        HStack {
            Text(module.displayName)
                .font(.holoBody)
                .foregroundColor(.holoToolText)
            Spacer()
            Text("\(count) 条")
                .holoText(.metadata)
                .foregroundColor(.holoToolTextSecondary)
        }
        .padding(HoloSpacing.md)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    private var restoreButton: some View {
        Button {
            Task { await prepareRestore() }
        } label: {
            Group {
                if isPreparingRestore {
                    ProgressView().tint(.holoToolOnAction)
                } else {
                    Text("恢复此批次").font(.holoBody).fontWeight(.semibold)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Color.holoToolAction)
            .foregroundColor(.holoToolOnAction)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(isPreparingRestore || isRestoring || isPurging)
    }

    private var purgeButton: some View {
        Button {
            showPurgeAlert = true
        } label: {
            HStack(spacing: HoloSpacing.sm) {
                if isPurging { ProgressView().tint(.holoToolError) }
                Text("立即清除")
            }
                .font(.holoBody)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Color.holoError.opacity(0.1))
                .foregroundColor(.holoToolError)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(isPreparingRestore || isRestoring || isPurging)
    }

    // MARK: - 逻辑

    private func prepareRestore() async {
        guard !isPreparingRestore, !isRestoring, !isPurging else { return }
        isPreparingRestore = true
        errorMessage = nil
        defer { isPreparingRestore = false }

        do {
            let preview = try await recycleBin.restorePreview(batchId: batch.id)
            restorePreview = preview
            if preview.hasConflicts {
                // 弹冲突明细，由用户决定跳过哪些
                showConflictSheet = true
            } else {
                showRestoreConfirm = true
            }
        } catch {
            errorMessage = String(localized: "检查失败：\(error.localizedDescription)")
        }
    }

    private func performRestore(skipIds: Set<UUID>) async {
        guard !isRestoring, !isPurging else { return }
        isRestoring = true
        errorMessage = nil
        defer { isRestoring = false }

        do {
            let outcome = try await recycleBin.restoreBatch(batchId: batch.id, skipConflictIds: skipIds)
            let message = RecycleBinRestoreNotice.message(
                restored: outcome.restored, linkedRestored: outcome.linkedRestored,
                skippedConflicts: outcome.skippedConflicts,
                conflicts: restorePreview?.conflicts ?? [], skipIds: skipIds)
            // 有条目被跳过时结果要读得懂（为什么跳过、数据还在）：不是纯「成功」口吻，多留一会儿
            let hasSkipped = outcome.skippedConflicts > 0
            HoloToastCenter.shared.show(message, type: outcome.restored > 0 ? .success : .info,
                                        duration: hasSkipped ? 5 : 2.5)
            dismiss()
        } catch {
            errorMessage = String(localized: "恢复失败：\(error.localizedDescription)")
        }
    }

    private func performPurge() async {
        guard !isRestoring, !isPreparingRestore, !isPurging else { return }
        isPurging = true
        errorMessage = nil
        defer { isPurging = false }
        do {
            try await recycleBin.purgeBatch(batch.id)
            HoloToastCenter.shared.show(String(localized: "已彻底删除"), type: .info)
            dismiss()
        } catch {
            errorMessage = String(localized: "删除失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - 恢复冲突明细

/// 疑似重复条目明细：默认全部跳过，勾选后强制恢复
struct RestoreConflictSheet: View {

    let batch: RecycleBinBatchInfo
    let preview: RestorePreviewReport
    /// 返回用户勾选「仍然恢复」的冲突条目 id
    let onForceRestore: (Set<UUID>) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var forcedIds: Set<UUID> = []
    @State private var isRestoring = false

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    Text("检测到 \(preview.conflicts.count) 条数据与清空后新产生的数据疑似重复（同日同额/同名等）。默认跳过这些条目、保留现有数据；被跳过的会继续留在最近删除，到期后自动清除，想找回哪一条就勾选哪一条。")
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    // 点按钮之前就说清结果：还有能恢复的 / 按默认规则一条都不会恢复
                    if preview.restorableCount > 0 {
                        noticeRow(icon: "checkmark.circle", tint: .holoPrimary,
                                  text: String(localized: "\(preview.restorableCount) 条无冲突，将直接恢复"))
                    } else {
                        noticeRow(icon: "exclamationmark.circle", tint: .holoToolTextSecondary,
                                  text: String(localized: "这一批全部与现有数据重复，按默认规则不会恢复任何数据"))
                    }

                    Text("疑似重复（默认跳过）")
                        .font(.holoBody)
                        .fontWeight(.semibold)
                        .foregroundColor(.holoToolText)

                    ForEach(preview.conflicts) { conflict in
                        conflictRow(conflict)
                    }
                }
                .padding(HoloSpacing.lg)
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            .navigationTitle("恢复预览")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（只有 ✕ 关闭；底部按钮按还有没有可恢复的条目显示「跳过重复，恢复其余」或「全部跳过」）
            .holoMacSheetHeader(String(localized: "恢复预览"))
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundColor(.holoToolTextSecondary) }
                            .accessibilityLabel(Text("关闭"))
                }
            }
            #endif
            .safeAreaInset(edge: .bottom) {
                Button {
                    isRestoring = true
                    onForceRestore(forcedIds)
                    dismiss()
                } label: {
                    Group {
                        if isRestoring {
                            ProgressView().tint(.white)
                        } else {
                            // 一条都不会恢复时不能再写「恢复其余」
                            Text(preview.restorableCount > 0 ? String(localized: "跳过重复，恢复其余")
                                                             : String(localized: "全部跳过"))
                                .font(.holoBody)
                                .fontWeight(.semibold)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.holoPrimary)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
                }
                .buttonStyle(PlainButtonStyle())
                .padding(HoloSpacing.lg)
                .background(Color.holoToolBackground)
            }
        }
    }

    /// 结果说明行（还有能恢复的 / 全部重复）：同一张卡，只换图标与文字
    private func noticeRow(icon: String, tint: Color, text: String) -> some View {
        HStack {
            Image(systemName: icon)
                .foregroundColor(tint)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.holoToolText)
        }
        .padding(HoloSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    private func conflictRow(_ conflict: RestoreConflictItem) -> some View {
        let isForced = forcedIds.contains(conflict.id)
        return Button {
            if isForced {
                forcedIds.remove(conflict.id)
            } else {
                forcedIds.insert(conflict.id)
            }
        } label: {
            HStack(spacing: HoloSpacing.md) {
                Image(systemName: isForced ? "checkmark.square.fill" : "square")
                    .font(.system(size: 20))
                    .foregroundColor(isForced ? .holoPrimary : .holoToolTextSecondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(conflict.title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.holoToolText)
                        .lineLimit(1)
                    // 拼一行会折出 1-2 字悬挂尾行，两侧信息各占一行
                    Text(conflict.detail)
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                        .lineLimit(1)
                    // 为什么会被跳过——是用户做决定要看的依据，用可读的次级文字色
                    Text(conflict.existingDetail)
                        .holoText(.metadata)
                        .foregroundColor(.holoToolTextSecondary)
                        .lineLimit(1)
                }

                Spacer()

                Text(isForced ? String(localized: "将恢复") : String(localized: "跳过"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(isForced ? .holoPrimary : .holoToolTextSecondary)
            }
            .padding(HoloSpacing.md)
            .background(Color.holoToolSurface)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
}
