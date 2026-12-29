//
//  TaskQueryChatCard.swift
//  Holo
//
//  通用纸面轻量查询卡（严格对齐 V2 精修原型 & 2026-11-24 反 AI 味纸面规范）：
//  - 编辑部眉部（眉标 + 衬线主标题 + 大号等宽主角数字）
//  - 静止态极致干净，无多余裸露图标；轻点行柔和展开「语音修改 / 查看详情」
//  - 超过 5 条自动折叠；单日查询下方附克制的逾期折叠条；空态暖纸留白
//

import SwiftUI

struct TaskQueryChatCard: View {
    let payload: TaskQueryCardPayload
    /// 是否在卡片顶部展示内置 leadCaption；当对话气泡上方已保留 Holo 的自然语言回复时传 false，避免上下引言重复。
    var showLeadCaption: Bool = true
    var onToggleTask: (UUID) -> Void
    var onOpenTaskDetail: (UUID) -> Void
    var onVoiceEditTask: (UUID) -> Void
    var onVoiceEditGroup: ([UUID], String) -> Void
    var onOpenTasksTab: () -> Void
    /// 财务查询卡：点击某笔账单打开原单；「查看全部 N 笔」打开完整明细（明细 ID 由程序持有）
    var onOpenTransaction: ((UUID) -> Void)? = nil
    var onViewAllTransactions: (([UUID], String) -> Void)? = nil

    @ObservedObject private var todoRepository = TodoRepository.shared
    @State private var expandedRowID: String? = nil
    @State private var isListExpanded: Bool = false
    @State private var isOverdueExpanded: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let collapsedLimit = 5

    var body: some View {
        if payload.isEmpty {
            emptyPaperCard
        } else {
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                if showLeadCaption && !payload.leadCaption.isEmpty {
                    Text(payload.leadCaption)
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 2)
                        .padding(.bottom, 2)
                }
                mainCard
                if !payload.overdueItems.isEmpty {
                    overdueSection
                }
            }
        }
    }

    // MARK: - 主纸面卡

    private var mainCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            editorialHeader

            if let ratio = payload.progressRatio {
                HoloHairlineProgressTrack(
                    progress: ratio,
                    tint: .holoToolAction,
                    height: 2
                )
            }

            sectionsBody

            if showsTaskFooter {
                footerBar
            }
        }
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
        }
    }

    private var editorialHeader: some View {
        HStack(alignment: .bottom, spacing: HoloSpacing.sm) {
            VStack(alignment: .leading, spacing: 4) {
                Text(payload.kicker)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)

                Text(payload.title)
                    .font(.holoEditorialSerifFixed(size: 20, bold: true))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            Spacer(minLength: 8)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(liveHeroValue)
                    .font(.system(size: 26, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(payload.heroAccent ? Color.holoToolAction : Color.holoToolText)
                    .lineLimit(1)

                if !payload.heroUnit.isEmpty {
                    Text(payload.heroUnit)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .background(Color.holoToolInset.opacity(0.36))
        .overlay(alignment: .bottom) {
            HoloHairlineDivider()
        }
    }

    /// 如果卡片是待办计数（纯数字且非百分比），实时反映用户原地勾选后的剩余项数
    private var liveHeroValue: String {
        guard payload.progressRatio == nil,
              Int(payload.heroValue) != nil else {
            return payload.heroValue
        }
        let allItems = payload.sections.flatMap(\.items)
        guard !allItems.isEmpty else { return payload.heroValue }
        let remainCount = allItems.filter { !isItemCompleted($0) }.count
        return "\(remainCount)"
    }

    // MARK: - 列表区块（超过 5 条自动折叠）

    @ViewBuilder
    private var sectionsBody: some View {
        let allFlatCount = payload.sections.reduce(0) { $0 + $1.items.count }
        let shouldCollapse = !isListExpanded && allFlatCount > collapsedLimit && payload.sections.count == 1

        ForEach(payload.sections) { section in
            if let sectionTitle = section.title, !sectionTitle.isEmpty {
                HStack {
                    Text(sectionTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    if let countText = section.countText {
                        Text(countText)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 4)
            }

            let visibleItems = shouldCollapse ? Array(section.items.prefix(collapsedLimit)) : section.items
            ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                itemRow(item, showsDivider: index < visibleItems.count - 1)
            }

            if shouldCollapse {
                let remain = section.items.count - collapsedLimit
                Button {
                    withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                        isListExpanded = true
                    }
                } label: {
                    Text(String(localized: "展开其余 \(remain) 项"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(alignment: .top) {
                    HoloHairlineDivider(leadingInset: 18, trailingInset: 18)
                }
            }
        }

        // 财务查询卡：卡片只放前 12 笔，完整明细走「查看全部」按账本原样打开（2026-12-27 财务可信度专项）
        if let detail = payload.financeDetail, detail.totalCount > 0, let onViewAllTransactions {
            let shown = payload.sections.first?.items.count ?? 0
            let caption = Self.viewAllCaption(detail: detail, shown: shown)
            Button {
                HapticManager.selection()
                onViewAllTransactions(detail.transactionIDs, detail.scopeText)
            } label: {
                Text(caption)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .top) {
                HoloHairlineDivider(leadingInset: 18, trailingInset: 18)
            }
        }
    }

    /// 仅当卡片包含任务条目时展示「在任务页查看 / 语音调整」底栏；目标/习惯/纪念日卡片不误挂任务页入口
    private var showsTaskFooter: Bool {
        let allItems = payload.sections.flatMap(\.items)
        return allItems.contains { $0.kind == .task }
    }

    @ViewBuilder
    private func itemRow(_ item: TaskQueryCardItem, showsDivider: Bool) -> some View {
        if item.kind == .goal {
            goalItemRow(item, showsDivider: showsDivider)
        } else {
            standardItemRow(item, showsDivider: showsDivider)
        }
    }

    /// 目标专属精致行：无任务空心圆圈，展示标题 + 进度百分比 + 极细进度轨 + 不截断的完整数值信息
    @ViewBuilder
    private func goalItemRow(_ item: TaskQueryCardItem, showsDivider: Bool) -> some View {
        let completed = isItemCompleted(item)
        let parsedRatio = Self.parsePercentRatio(from: item.timeText)

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(completed ? Color.holoToolTextSecondary : Color.holoToolText)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        if let statusText = item.reminderText, !statusText.isEmpty {
                            Text(statusText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.holoToolTextSecondary)
                        }
                        if !item.timeText.isEmpty {
                            Text(item.timeText)
                                .font(.system(size: 13, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(completed ? Color.holoToolSuccess : Color.holoToolText)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                if let ratio = parsedRatio {
                    HoloHairlineProgressTrack(
                        progress: ratio,
                        tint: completed ? .holoToolSuccess : .holoToolAction,
                        height: 3
                    )
                }

                if let subtitle = item.subtitleTag, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            if showsDivider {
                HoloHairlineDivider(leadingInset: 18, trailingInset: 18)
            }
        }
    }

    private static func parsePercentRatio(from text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix("%"),
              let number = Double(trimmed.dropLast()) else {
            return nil
        }
        return min(1.0, max(0.0, number / 100.0))
    }

    @ViewBuilder
    private func standardItemRow(_ item: TaskQueryCardItem, showsDivider: Bool) -> some View {
        let completed = isItemCompleted(item)
        let isExpanded = expandedRowID == item.id
        let taskUUID = item.kind == .task ? item.entityID.flatMap(UUID.init(uuidString:)) : nil

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                if item.kind != .anniversary {
                    Button {
                        if let taskUUID {
                            HapticManager.selection()
                            onToggleTask(taskUUID)
                        }
                    } label: {
                        checkIndicator(kind: item.kind, isImportant: item.isImportant, isCompleted: completed)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle().inset(by: -10))
                    }
                    .buttonStyle(.plain)
                    .disabled(taskUUID == nil)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(completed ? Color.holoToolTextSecondary : Color.holoToolText)
                        .strikethrough(completed, color: Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)

                    if item.isImportant || item.reminderText != nil || item.subtitleTag != nil {
                        HStack(spacing: 6) {
                            if item.isImportant {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(Color.holoToolAction)
                                        .frame(width: 5, height: 5)
                                    Text(String(localized: "重要"))
                                        .foregroundStyle(Color.holoToolTextSecondary)
                                }
                            }
                            if let reminder = item.reminderText, !reminder.isEmpty {
                                Text(reminder)
                                    .foregroundStyle(Color.holoToolTextSecondary)
                            }
                            if let tag = item.subtitleTag, !tag.isEmpty {
                                Text(tag)
                                    .foregroundStyle(Color.holoToolTextSecondary)
                            }
                        }
                        .font(.system(size: 12))
                        .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !item.timeText.isEmpty {
                    Text(item.timeText)
                        .font(.system(size: 12, weight: (item.isImportant && !completed) || item.isOverdue ? .medium : .regular))
                        .monospacedDigit()
                        .foregroundStyle(
                            item.isOverdue
                                ? Color.holoToolError
                                : ((item.isImportant && !completed) ? Color.holoToolAction : Color.holoToolTextSecondary)
                        )
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .onTapGesture {
                // 财务行：直接打开原账单（明细必须能回到账本原单）
                if item.kind == .transaction,
                   let transactionID = item.entityID.flatMap(UUID.init(uuidString:)),
                   let onOpenTransaction {
                    HapticManager.selection()
                    onOpenTransaction(transactionID)
                    return
                }
                guard taskUUID != nil else { return }
                HapticManager.selection()
                withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                    expandedRowID = isExpanded ? nil : item.id
                }
            }

            // 轻点行柔和展开的内联操作条（保持静止态极致干净）
            if isExpanded, let taskUUID {
                HStack(spacing: 8) {
                    Button {
                        HapticManager.light()
                        onVoiceEditTask(taskUUID)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "mic")
                                .holoIconSize(.xs, weight: .semibold)
                            Text(String(localized: "语音修改"))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(Color.holoToolAction)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.holoToolAction.opacity(0.09))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        HapticManager.selection()
                        onOpenTaskDetail(taskUUID)
                    } label: {
                        Text(String(localized: "查看详情"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.holoToolBackground)
                            .clipShape(Capsule())
                            .overlay {
                                Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                            }
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
                .padding(.leading, 54)
                .padding(.trailing, 18)
                .padding(.bottom, 12)
                .transition(.opacity)
            }

            if showsDivider {
                HoloHairlineDivider(leadingInset: 18, trailingInset: 18)
            }
        }
    }

    private func checkIndicator(kind: TaskQueryItemKind, isImportant: Bool, isCompleted: Bool) -> some View {
        let isHabit = kind == .habit
        let cornerRadius: CGFloat = isHabit ? 6 : 10
        let borderColor: Color = {
            if isCompleted { return isHabit ? .holoToolSuccess : .holoToolText }
            if isHabit { return .holoToolSuccess }
            if isImportant { return .holoToolAction }
            return .holoToolBorder
        }()

        return ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(isCompleted ? borderColor : Color.clear)
                .frame(width: 19, height: 19)
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1.4)
                }

            if isCompleted {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.holoToolBackground)
            }
        }
    }

    // MARK: - 底栏

    private var footerBar: some View {
        HStack {
            Button {
                HapticManager.selection()
                onOpenTasksTab()
            } label: {
                Text(String(localized: "在任务页查看 →"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                HapticManager.light()
                let groupTaskIDs = payload.sections
                    .flatMap(\.items)
                    .filter { $0.kind == .task }
                    .compactMap { $0.entityID.flatMap(UUID.init(uuidString:)) }
                onVoiceEditGroup(groupTaskIDs, payload.groupVoiceLabel)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "mic")
                        .holoIconSize(.xs, weight: .medium)
                    Text(String(localized: "语音调整"))
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Color.holoToolText)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.holoToolSurface)
                .clipShape(Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color.holoToolInset.opacity(0.32))
        .overlay(alignment: .top) {
            HoloHairlineDivider()
        }
    }

    // MARK: - 逾期折叠附条

    private var overdueSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                HapticManager.selection()
                withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                    isOverdueExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    let firstTitle = payload.overdueItems.first?.title ?? ""
                    let label = payload.overdueItems.count == 1
                        ? String(localized: "另有 1 项已逾期未完成 · \(firstTitle)")
                        : String(localized: "另有 \(payload.overdueItems.count) 项已逾期未完成")
                    Text(label)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoToolError)
                        .lineLimit(1)
                    Spacer()
                    Text(isOverdueExpanded ? String(localized: "收起") : String(localized: "处理"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.holoToolError)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.holoToolError.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.holoToolError.opacity(0.16), lineWidth: 0.5)
                }
            }
            .buttonStyle(.plain)

            if isOverdueExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(payload.overdueItems.enumerated()), id: \.element.id) { idx, item in
                        itemRow(item, showsDivider: idx < payload.overdueItems.count - 1)
                    }
                }
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                }
            }
        }
    }

    // MARK: - 空态暖纸留白卡

    private var emptyPaperCard: some View {
        VStack(spacing: 6) {
            if let kicker = payload.emptyKicker, !kicker.isEmpty {
                Text(kicker)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            Text(payload.emptyTitle ?? String(localized: "暂时没有符合条件的待办"))
                .font(.holoEditorialSerifFixed(size: 17, bold: false))
                .foregroundStyle(Color.holoToolText)
            if let sub = payload.emptySubtitle, !sub.isEmpty {
                Text(sub)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 26)
        .background(Color.holoToolSurface)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
        }
    }

    // MARK: - 实时状态同步

    private func isItemCompleted(_ item: TaskQueryCardItem) -> Bool {
        guard item.kind == .task,
              let idString = item.entityID,
              let uuid = UUID(uuidString: idString),
              let live = todoRepository.activeTasks.first(where: { $0.id == uuid }) else {
            return item.isCompleted
        }
        return live.completed
    }
}

private extension TaskQueryChatCard {
    /// 「查看全部」按钮文案：账单太多时只带最新的一批（上限见 ChatAgentFinanceCardDetail），如实说明
    static func viewAllCaption(detail: ChatAgentFinanceCardDetail, shown: Int) -> String {
        if detail.totalCount > detail.orderedTransactionIDs.count {
            return String(localized: "查看最近 \(detail.orderedTransactionIDs.count) 笔（共 \(detail.totalCount) 笔）")
        }
        if detail.totalCount > shown {
            return String(localized: "已展示 \(shown) 笔 · 查看全部 \(detail.totalCount) 笔")
        }
        return String(localized: "查看全部 \(detail.totalCount) 笔")
    }
}
