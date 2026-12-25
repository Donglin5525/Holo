//
//  ChatRecordQuickSheet.swift
//  Holo
//
//  聊天态 → 详情态轻浮层（2026-12-20 东林拍板：弹浮层 + 允许跳完整详情页）：
//  - ChatTransactionQuickSheet：已入账交易轻详情（含明细入口、打开完整账单、底锚定删除）
//  - ChatTaskQuickSheet：已创建任务轻详情（含补充条目、前往任务详情）
//  - ChatPendingTaskAdjustSheet：待确认任务卡 4 行设置表单收纳浮层（日期/提醒/清单/内容）
//

import SwiftUI

// MARK: - 1. 已确认记账轻详情浮层

struct ChatTransactionQuickSheet: View {
    let transactionID: UUID
    let messageID: UUID
    let cardData: TransactionCardData
    let onOpenFullDetail: (Transaction) -> Void
    let onDelete: (UUID, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showLineItemsSheet = false
    @State private var showDeleteConfirm = false

    private var liveTransaction: Transaction? {
        FinanceRepository.shared.findTransaction(by: transactionID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Capsule()
                .fill(Color.holoToolBorder)
                .frame(width: 34, height: 4)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(headerMetaText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)

                    Text(cardData.displayTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                Text((cardData.isExpense ? "-¥" : "+¥") + cardData.amount)
                    .font(.holoHeroNumber(size: 26))
                    .monospacedDigit()
                    .foregroundStyle(cardData.isExpense ? Color.holoToolText : Color.holoToolSuccess)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            HoloHairlineDivider()

            VStack(spacing: 0) {
                infoRow(label: String(localized: "分类"), value: cardData.categoryPath ?? String(localized: "未分类"))
                if let account = cardData.accountName, !account.isEmpty {
                    HoloHairlineDivider()
                    infoRow(label: String(localized: "账户"), value: account)
                }
                if let installmentText = effectiveInstallmentDetailText {
                    HoloHairlineDivider()
                    infoRow(label: String(localized: "分期计划"), value: installmentText, valueColor: .holoToolInfo)
                }
                if isRefundEffective {
                    HoloHairlineDivider()
                    infoRow(label: String(localized: "入账口径"), value: refundDetailText, valueColor: .holoToolSuccess)
                }
                if let projectName = effectiveProjectName {
                    HoloHairlineDivider()
                    infoRow(label: String(localized: "财务项目"), value: projectName, valueColor: .holoToolInfo)
                }
                if let note = cardData.note, !note.isEmpty, note != cardData.displayTitle {
                    HoloHairlineDivider()
                    infoRow(label: String(localized: "备注"), value: note)
                }
            }

            if cardData.receiptItemCount >= 2 {
                Button {
                    showLineItemsSheet = true
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "含 \(cardData.receiptItemCount) 件商品明细"))
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Color.holoToolText)
                            if let summary = cardData.receiptCategorySummary, !summary.isEmpty {
                                Text(summary)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(cardData.receiptNeedsReviewCount > 0 ? Color.holoToolWarning : Color.holoToolTextSecondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Text(String(localized: "查看明细 ›"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.holoToolAction)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 4)

            VStack(spacing: 9) {
                if let tx = liveTransaction {
                    Button {
                        HapticManager.selection()
                        dismiss()
                        onOpenFullDetail(tx)
                    } label: {
                        Text(String(localized: "打开完整账单详情 ›"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.holoToolText)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                            }
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showDeleteConfirm = true
                } label: {
                    Text(String(localized: "删除这笔记录"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.holoToolError)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.holoToolError.opacity(0.65), lineWidth: 0.75)
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 18)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationDetents(preferredDetents)
        .presentationDragIndicator(.hidden)
        .chatReceiptLineItemsSheet(
            isPresented: $showLineItemsSheet,
            messageID: messageID,
            transactionID: transactionID,
            merchantTitle: cardData.note ?? cardData.displayTitle,
            amountText: cardData.amount,
            parentCategoryName: cardData.categoryPath,
            dateText: cardData.date
        )
        .holoBottomConfirm(
            isPresented: $showDeleteConfirm,
            title: String(localized: "删除这笔记录"),
            message: String(localized: "确定删除「\(cardData.displayTitle)」¥\(cardData.amount) 吗？此操作不可在对话内撤回。"),
            confirmTitle: String(localized: "确认删除"),
            presentation: .sheet
        ) {
            dismiss()
            onDelete(transactionID, "\(cardData.displayTitle) ¥\(cardData.amount)")
        }
    }

    private var headerMetaText: String {
        var parts = [String(localized: "已入账")]
        if let account = cardData.accountName, !account.isEmpty {
            parts.append(account)
        }
        if let date = cardData.date, !date.isEmpty {
            let pureDate = Self.pureDateText(from: date)
            if !pureDate.isEmpty {
                parts.append(pureDate)
            }
        }
        return parts.joined(separator: " · ")
    }

    /// 遵循已拍板口径：轻详情浮层只显示纯日期，不带时分秒
    private static func pureDateText(from raw: String) -> String {
        guard let parsed = NLDateParser.parse(raw) else {
            return raw.components(separatedBy: " ").first ?? raw
        }
        let calendar = Calendar.current
        if calendar.isDateInToday(parsed) { return String(localized: "今天") }
        if calendar.isDateInYesterday(parsed) { return String(localized: "昨天") }
        return displayDateFormatter.string(from: parsed)
    }

    private static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    private var preferredDetents: Set<PresentationDetent> {
        let hasExtraRows = effectiveInstallmentDetailText != nil || isRefundEffective || effectiveProjectName != nil
        if cardData.receiptItemCount >= 2 || hasExtraRows {
            return [.medium, .large]
        }
        return [.height(310), .large]
    }

    private var isRefundEffective: Bool {
        cardData.isRefundCandidate || (liveTransaction?.isRefund == true)
    }

    private var refundDetailText: String {
        if let title = cardData.refundCandidateTitle, !title.isEmpty {
            return String(localized: "冲减「\(title)」")
        }
        return String(localized: "冲减原支出 · 不计入普通收入")
    }

    private var effectiveInstallmentDetailText: String? {
        if cardData.isInstallment {
            if let periods = cardData.installmentPeriods, periods > 0,
               let totalStr = cardData.installmentTotalAmount,
               let total = Decimal(string: totalStr) {
                let perPeriod = total / Decimal(periods)
                let feePart: String
                if let fee = cardData.installmentFeePerPeriod, fee != "0" {
                    feePart = String(localized: " · 手续费 ¥\(fee)/期")
                } else {
                    feePart = String(localized: " · 免息")
                }
                return String(localized: "每期 ¥\(NSDecimalNumber(decimal: perPeriod).stringValue) × \(periods) 期") + feePart
            }
            if let summary = cardData.installmentSummary, !summary.isEmpty {
                return summary
            }
            return cardData.installmentPeriods.map { String(localized: "共 \($0) 期") } ?? String(localized: "分期支出")
        }
        if let liveLabel = liveTransaction?.installmentLabel, !liveLabel.isEmpty {
            return liveLabel
        }
        return nil
    }

    private var effectiveProjectName: String? {
        if let name = cardData.financeProjectName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let projectId = liveTransaction?.financeProjectId,
           let tag = FinanceProjectTagCache.lookup(projectId) {
            return tag.name
        }
        return nil
    }

    private func infoRow(label: String, value: String, valueColor: Color = .holoToolText) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(valueColor)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 10)
    }
}

// MARK: - 2. 已创建任务轻详情浮层（支持补充条目 + 前往任务详情）

struct ChatTaskQuickSheet: View {
    let taskID: UUID
    let cardData: TaskCardData
    let onFollowUp: () -> Void
    let onOpenFullDetail: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var strongStore = StrongReminderStore.shared
    @ObservedObject private var strongScheduler = StrongReminderScheduler.shared

    private var liveTask: TodoTask? {
        TodoRepository.shared.findTask(by: taskID)
    }

    private var isStrongReminderActive: Bool {
        strongStore.isTaskEnabled(taskID) || cardData.strongReminderEnabled
    }

    private var isStrongAuthorized: Bool {
        strongScheduler.authorizationStatus == .authorized
    }

    private var effectiveRepeatText: String? {
        if let desc = liveTask?.repeatRule?.displayDescription, !desc.isEmpty {
            return desc
        }
        if cardData.repeatEnabled, let rep = cardData.repeatSummary, !rep.isEmpty {
            return rep
        }
        return nil
    }

    private var effectivePlannedRangeText: String? {
        if let task = liveTask,
           let start = task.plannedStart,
           let end = task.plannedEnd,
           TodoTask.isValidPlannedRange(start, end) {
            return HoloStatusSignalFormatter.plannedRangeText(start: start, end: end)
        }
        return cardData.plannedTimeRangeText
    }

    private var effectiveTitle: String {
        liveTask?.title ?? cardData.title
    }

    private var effectiveDueText: String {
        if let raw = cardData.dueDate, let display = TaskPendingDefaults.displayDueDate(raw) {
            return display
        }
        return String(localized: "未设置")
    }

    private var effectiveListText: String {
        liveTask?.list?.name ?? cardData.listName ?? String(localized: "收件箱")
    }

    private var effectiveReminderText: String {
        if !cardData.reminderDates.isEmpty {
            return cardData.reminderDates.joined(separator: "、")
        }
        return String(localized: "未设置")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Capsule()
                .fill(Color.holoToolBorder)
                .frame(width: 34, height: 4)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)

            VStack(alignment: .leading, spacing: 3) {
                Text(String(localized: "已创建 · \(effectiveListText)"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolSuccess)

                Text(effectiveTitle)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HoloHairlineDivider()

            if isStrongReminderActive && StrongReminderScheduler.isPlatformSupported {
                strongReminderStatusBanner
            }

            VStack(spacing: 0) {
                infoRow(label: String(localized: "截止时间"), value: effectiveDueText)
                if isStrongReminderActive && StrongReminderScheduler.isPlatformSupported {
                    HoloHairlineDivider()
                    infoRow(
                        label: String(localized: "强提醒"),
                        value: isStrongAuthorized
                            ? String(localized: "已生效 · 闹钟级响铃")
                            : String(localized: "未生效 · 缺闹钟权限"),
                        valueColor: isStrongAuthorized ? .holoToolSuccess : .holoToolWarning
                    )
                }
                if let repeatText = effectiveRepeatText {
                    HoloHairlineDivider()
                    infoRow(label: String(localized: "重复规则"), value: repeatText, valueColor: .holoToolInfo)
                }
                if let plannedRange = effectivePlannedRangeText, !plannedRange.isEmpty {
                    HoloHairlineDivider()
                    infoRow(label: String(localized: "计划时段"), value: plannedRange, valueColor: .holoToolInfo)
                }
                HoloHairlineDivider()
                infoRow(label: String(localized: "提醒"), value: effectiveReminderText)
                HoloHairlineDivider()
                infoRow(label: String(localized: "所属清单"), value: effectiveListText)
            }

            if !cardData.subtasks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "子任务（\(cardData.subtasks.count) 项）"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoToolTextSecondary)

                    ForEach(Array(cardData.subtasks.prefix(5).enumerated()), id: \.offset) { _, sub in
                        HStack(spacing: 8) {
                            Circle()
                                .stroke(Color.holoToolTextSecondary.opacity(0.6), lineWidth: 1.2)
                                .frame(width: 12, height: 12)
                            Text(sub)
                                .font(.system(size: 13.5))
                                .foregroundStyle(Color.holoToolText)
                                .lineLimit(2)
                        }
                    }
                }
                .padding(.top, 2)
            }

            Spacer(minLength: 4)

            HStack(spacing: 9) {
                Button {
                    HapticManager.selection()
                    dismiss()
                    onFollowUp()
                } label: {
                    Text(String(localized: "补充条目"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                        }
                }
                .buttonStyle(.plain)

                Button {
                    HapticManager.selection()
                    dismiss()
                    onOpenFullDetail(taskID)
                } label: {
                    Text(String(localized: "前往任务详情 ›"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolOnAction)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Color.holoToolAction, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 18)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationDetents(taskPreferredDetents)
        .presentationDragIndicator(.hidden)
    }

    private var taskPreferredDetents: Set<PresentationDetent> {
        if !cardData.subtasks.isEmpty || isStrongReminderActive || effectiveRepeatText != nil || effectivePlannedRangeText != nil {
            return [.medium, .large]
        }
        return [.height(330), .large]
    }

    @ViewBuilder
    private var strongReminderStatusBanner: some View {
        if isStrongAuthorized {
            Text(String(localized: "强提醒已就绪：将以「\(strongStore.ringtone.displayName)」进行闹钟级响铃。"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.holoToolSuccess)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.holoSuccessLight, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            HStack(spacing: 10) {
                Text(String(localized: "系统闹钟权限未开启，当前强提醒暂不会响铃。"))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolWarning)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    HapticManager.selection()
                    Task { @MainActor in
                        let ok = await strongScheduler.requestAuthorization()
                        if ok {
                            await strongScheduler.rescheduleAllActiveAlarms()
                        } else {
                            #if canImport(UIKit)
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                await UIApplication.shared.open(url)
                            }
                            #endif
                        }
                    }
                } label: {
                    Text(String(localized: "立即授权"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.holoToolOnAction)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Color.holoToolAction, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.holoToolWarning.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.holoToolWarning.opacity(0.45), lineWidth: 0.75)
            }
        }
    }

    private func infoRow(label: String, value: String, valueColor: Color = .holoToolText) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(valueColor)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 10)
    }
}

// MARK: - 2.5 已创建纪念日轻详情浮层（2026-12-20 补齐对话轻详情闭环）

struct ChatAnniversaryQuickSheet: View {
    let anniversaryID: UUID
    let cardData: AnniversaryChatCardData
    let onOpenFullDetail: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    private var liveItem: Anniversary? {
        AnniversaryRepository.shared.anniversary(by: anniversaryID)
    }

    private var effectiveTitle: String {
        liveItem?.title ?? cardData.title
    }

    private var isLunar: Bool {
        liveItem?.isLunar ?? cardData.isLunar
    }

    private var repeatYearly: Bool {
        liveItem?.repeatYearly ?? cardData.repeatYearly ?? cardData.type.defaultRepeatYearly
    }

    private var reminderEnabled: Bool {
        liveItem?.reminderEnabled ?? cardData.reminderEnabled
    }

    private var reminderDaysBefore: Int {
        Int(liveItem?.reminderDaysBefore ?? Int16(cardData.reminderDaysBefore ?? 0))
    }

    private var generateTask: Bool {
        liveItem?.generateTask ?? cardData.generateTask
    }

    private var calendarDateValue: String {
        let baseDate = cardData.displayDate ?? String(localized: "未设置")
        if repeatYearly {
            return String(localized: "\(baseDate)（每年重复）")
        }
        return baseDate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Capsule()
                .fill(Color.holoToolBorder)
                .frame(width: 34, height: 4)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)

            VStack(alignment: .leading, spacing: 3) {
                Text(String(localized: "纪念日 · 已创建"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolSuccess)

                Text(effectiveTitle)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HoloHairlineDivider()

            VStack(spacing: 0) {
                infoRow(label: String(localized: "历法日期"), value: calendarDateValue, valueColor: isLunar ? .holoToolInfo : .holoToolText)
                HoloHairlineDivider()
                infoRow(
                    label: String(localized: "提醒"),
                    value: reminderEnabled
                        ? (reminderDaysBefore == 0 ? String(localized: "当天提醒") : String(localized: "提前 \(reminderDaysBefore) 天"))
                        : String(localized: "未开启"),
                    valueColor: reminderEnabled ? .holoToolInfo : .holoToolTextSecondary
                )
                HoloHairlineDivider()
                infoRow(
                    label: String(localized: "自动联动"),
                    value: generateTask ? String(localized: "到期前自动生成待办") : String(localized: "未开启"),
                    valueColor: generateTask ? .holoToolSuccess : .holoToolTextSecondary
                )
            }

            Spacer(minLength: 4)

            Button {
                HapticManager.selection()
                dismiss()
                onOpenFullDetail(anniversaryID)
            } label: {
                Text(String(localized: "前往纪念日详情 ›"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoToolOnAction)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color.holoToolAction, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 18)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationDetents([.height(330), .large])
        .presentationDragIndicator(.hidden)
    }

    private func infoRow(label: String, value: String, valueColor: Color = .holoToolText) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(valueColor)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 10)
    }
}

// MARK: - 3. 待确认任务 4 行设置收纳浮层（从聊天流搬至此）

struct ChatPendingTaskAdjustSheet: View {
    let data: TaskCardData
    var onEditDueDate: (() -> Void)?
    var onEditReminders: (() -> Void)?
    var onEditList: (() -> Void)?
    var onEditContent: (() -> Void)?
    var onConfirm: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    private var dueDateValueText: String {
        TaskPendingDefaults.displayDueDate(data.dueDate) ?? String(localized: "未设置")
    }

    private var reminderValueText: String {
        if data.reminderDates.isEmpty { return String(localized: "未设置") }
        if data.reminderDates.count > 2 {
            return data.reminderDates.prefix(2).joined(separator: "、") + String(localized: " 等\(data.reminderDates.count)个")
        }
        return data.reminderDates.joined(separator: "、")
    }

    private var listValueText: String {
        guard let name = data.listName else { return String(localized: "收件箱") }
        return TodoRepository.shared.matchList(named: name) == nil ? String(localized: "新建「\(name)」") : name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Capsule()
                .fill(Color.holoToolBorder)
                .frame(width: 34, height: 4)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)

            VStack(alignment: .leading, spacing: 3) {
                Text(String(localized: "任务设置 · 确认前就地调整"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolInfo)

                Text(data.title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HoloHairlineDivider()

            VStack(spacing: 0) {
                settingRow(label: String(localized: "截止日期"), value: dueDateValueText) {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { onEditDueDate?() }
                }
                HoloHairlineDivider()
                settingRow(label: String(localized: "提醒"), value: reminderValueText) {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { onEditReminders?() }
                }
                HoloHairlineDivider()
                settingRow(label: String(localized: "清单"), value: listValueText) {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { onEditList?() }
                }
                HoloHairlineDivider()
                settingRow(label: String(localized: "调整内容"), value: String(localized: "标题、子条目、优先级")) {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { onEditContent?() }
                }
            }

            if !data.subtasks.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(String(localized: "子任务（\(data.subtasks.count) 项）"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    ForEach(Array(data.subtasks.prefix(4).enumerated()), id: \.offset) { _, sub in
                        Text("• \(sub)")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            if let onConfirm {
                Button {
                    HapticManager.selection()
                    dismiss()
                    onConfirm()
                } label: {
                    Text(String(localized: "确认创建"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoToolOnAction)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Color.holoToolAction, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 18)
        .background(Color.holoToolBackground.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
    }

    private func settingRow(label: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(label)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                Spacer(minLength: 10)
                Text(value)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.6))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
