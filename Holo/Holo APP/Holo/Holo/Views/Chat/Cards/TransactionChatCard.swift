//
//  TransactionChatCard.swift
//  Holo
//
//  记账卡片视图（支出/收入）—— 2026-12-20 A+C 融合三态自动伸缩：
//  - 待确认 / 确认中 / 失败：ChatFocusCardShell（~156pt 焦点纸笺，内嵌商品明细微胶囊）
//  - 已确认（未删）：ChatSlimReceiptRow（54pt 无卡发丝线回执，含件数微角标）
//  - 已取消：ChatFoldedStatusRow（34pt 无框灰字，可重新打开草稿）
//  - 已删除：ChatFoldedStatusRow（34pt 无框灰字，无假恢复按钮）
//

import SwiftUI

struct TransactionChatCard: View {

    let data: TransactionCardData
    var messageID: UUID? = nil
    var isDeleted: Bool = false
    var showsTopDivider: Bool = true
    var onTap: (() -> Void)?
    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?
    var onModifyCategory: (() -> Void)?
    var onReopen: (() -> Void)? = nil

    @State private var showLineItemsSheet = false
    @State private var localItemCount: Int? = nil
    @State private var localNeedsReviewCount: Int? = nil

    private var effectiveItemCount: Int { localItemCount ?? data.receiptItemCount }
    private var effectiveNeedsReviewCount: Int { localNeedsReviewCount ?? data.receiptNeedsReviewCount }

    private var isLineItemsLoading: Bool {
        data.receiptLineItemsStatus == "loading" && effectiveItemCount < 2
    }

    var body: some View {
        Group {
            if isDeleted {
                ChatFoldedStatusRow(
                    text: String(localized: "已删除 · \(data.displayTitle) ¥\(data.amount)")
                )
            } else if data.isCancelled {
                ChatFoldedStatusRow(
                    text: String(localized: "已取消 · \(data.displayTitle) ¥\(data.amount)"),
                    onReopen: onReopen
                )
            } else if data.requiresConfirmation || data.isFailed {
                focusPendingCard
            } else {
                confirmedReceiptRow
            }
        }
        .accessibilityLabel(accessibilityText)
        .chatReceiptLineItemsSheet(
            isPresented: $showLineItemsSheet,
            messageID: messageID,
            transactionID: data.entityID.flatMap(UUID.init(uuidString:)),
            merchantTitle: data.note ?? data.displayTitle,
            amountText: data.amount,
            parentCategoryName: data.categoryPath,
            dateText: data.date,
            onChanged: refreshDraftSnapshot
        )
    }

    // MARK: - 1. 待确认 / 失败态（方向 C 焦点纸笺）

    private var focusPendingCard: some View {
        ChatFocusCardShell(
            headerTitle: focusHeaderTitle,
            headerTint: focusHeaderTint,
            borderColor: data.isFailed ? .holoToolError.opacity(0.65) : .holoToolBorder,
            headerBackground: data.isFailed ? .holoErrorLight : .holoToolInset,
            headerTrailing: {
                ChatFocusMetaLabel(
                    text: focusHeaderTrailing,
                    color: data.isFailed ? .holoToolError : .holoToolTextSecondary
                )
            }
        ) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(data.displayTitle)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 6) {
                        Text(data.categoryPath ?? String(localized: "未分类"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)

                        inlineLineItemsPill
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(formattedAmount)
                    .font(.holoHeroNumber(size: 24))
                    .monospacedDigit()
                    .foregroundStyle(data.isRefundCandidate ? Color.holoToolSuccess : Color.holoToolText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if data.isRefundCandidate {
                refundCompactRow
            } else if data.isInstallment {
                installmentCompactRow
            }

            if data.isFailed, let error = data.confirmationError, !error.isEmpty {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolError)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if data.isFailed {
                ChatFocusActionBar(
                    cancelTitle: nil,
                    adjustTitle: data.isInstallment ? nil : String(localized: "改分类"),
                    confirmTitle: String(localized: "重试"),
                    isDisabled: data.isConfirming,
                    onAdjust: onModifyCategory,
                    onConfirm: { onConfirm?() }
                )
            } else {
                ChatFocusActionBar(
                    cancelTitle: String(localized: "取消"),
                    adjustTitle: data.isInstallment ? nil : String(localized: "调整"),
                    confirmTitle: confirmButtonTitle,
                    isDisabled: data.isConfirming,
                    onCancel: onCancel,
                    onAdjust: onModifyCategory,
                    onConfirm: { onConfirm?() }
                )
            }
        }
    }

    // MARK: - 内嵌购物明细微胶囊（避免卡外叠加 62pt 独立条）

    @ViewBuilder
    private var inlineLineItemsPill: some View {
        if isLineItemsLoading {
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                Text(String(localized: "拆解明细中…"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.holoToolInset, in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
            }
        } else if effectiveItemCount >= 2 {
            let warn = effectiveNeedsReviewCount > 0 || data.receiptWarningReason == "partial_receipt_residual"
            Button {
                HapticManager.selection()
                showLineItemsSheet = true
            } label: {
                Text(lineItemsPillText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(warn ? Color.holoToolWarning : Color.holoToolInfo)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.holoToolInset, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                    }
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
        }
    }

    private var lineItemsPillText: String {
        if data.receiptWarningReason == "partial_receipt_residual" {
            return String(localized: "\(effectiveItemCount)件明细 · 待核 ›")
        }
        if effectiveNeedsReviewCount > 0 {
            return String(localized: "\(effectiveItemCount)件明细 · \(effectiveNeedsReviewCount)待核 ›")
        }
        return String(localized: "\(effectiveItemCount)件明细 ›")
    }

    // MARK: - 退款 / 分期单行紧凑槽位

    private var refundCompactRow: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 10, weight: .semibold))
            Text(refundSummaryText)
                .font(.system(size: 11.5))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color.holoToolSuccess)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.holoSuccessLight, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var refundSummaryText: String {
        var parts = [String(localized: "关联")]
        if let date = data.refundCandidateDate, !date.isEmpty { parts.append(date) }
        if let title = data.refundCandidateTitle, !title.isEmpty { parts.append(title) }
        if let amount = data.refundCandidateAmount, !amount.isEmpty { parts.append("¥\(amount)") }
        return parts.joined(separator: " ")
    }

    private var installmentCompactRow: some View {
        HStack(spacing: 5) {
            Text(installmentSummaryText)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color.holoToolAction)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.holoToolAction.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var installmentSummaryText: String {
        if let periods = data.installmentPeriods, periods > 0,
           let totalStr = data.installmentTotalAmount,
           let total = Decimal(string: totalStr) {
            let perPeriod = total / Decimal(periods)
            let feePart: String
            if let fee = data.installmentFeePerPeriod, fee != "0" {
                feePart = String(localized: " · 手续费 ¥\(fee)/期")
            } else {
                feePart = String(localized: " · 免手续费")
            }
            return String(localized: "每期 ¥\(NSDecimalNumber(decimal: perPeriod).stringValue) × \(periods) 期") + feePart
        }
        return data.installmentSummary ?? String(localized: "按月分期")
    }

    // MARK: - 2. 已确认态（2026-12-31 iOS 精修实体票根：柔和科目微徽章 + 双层纸面 + 精准半圆咬口虚线，零中点）

    private var confirmedReceiptRow: some View {
        let glyph = Self.resolveTicketGlyph(for: data)
        let title = metadataTitle
        let rawCat = data.singleCategoryName
        // 方案 A（单笔/多笔 100% 统一）：
        // - 上半部：标题右侧放科目轻字（若科目与标题同名如「宵夜」，省略不重复，绝不硬塞「支出/收入」）；
        // - 底栏：左侧统一放账户名（快照缺失时实时兜底查库，不再丢失账户）+ 状态胶囊，右侧放相对日期。
        let categoryBesideTitle = (rawCat != nil && rawCat != title) ? rawCat : nil
        let resolvedAccount = Self.resolveAccountName(for: data)

        return ChatSlimReceiptRow(
            dotColor: glyph.tint,
            iconName: glyph.icon,
            iconTint: glyph.tint,
            title: title,
            badgeText: categoryBesideTitle,
            footerLeadingText: resolvedAccount,
            footerLeadingMuted: false,
            footerTrailingText: relativeDateText,
            footerTrailingSecondary: nil,
            signals: confirmedSignals,
            trailingText: formattedAmount,
            trailingColor: data.isExpense ? .holoToolText : .holoToolSuccess,
            trailingIsMonospaced: true,
            amountDisplay: (amount: data.formattedTicketAmount, isIncome: !data.isExpense),
            showsCheckmark: false,
            showsTopDivider: showsTopDivider,
            showsBottomDivider: true,
            onTap: onTap
        )
    }

    /// 供单笔与多笔合票共用的账户名解析（优先快照，缺失时实时查真实交易账户，防旧消息或快通道漏账户）
    static func resolveAccountName(for data: TransactionCardData) -> String? {
        if let name = data.accountName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let liveTx = data.entityID.flatMap(UUID.init(uuidString:)).flatMap({ FinanceRepository.shared.findTransaction(by: $0) }) {
            let liveName = liveTx.account?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !liveName.isEmpty { return liveName }
        }
        return nil
    }

    /// 供单笔与多笔合票共用的科目图标与柔和纸本色解析（优先真实 Category，回退标准映射）
    static func resolveTicketGlyph(for data: TransactionCardData) -> (icon: String, tint: Color) {
        if data.isRefundCandidate {
            return ("arrow.uturn.backward", .holoToolSuccess)
        }
        let liveTx = data.entityID.flatMap(UUID.init(uuidString:)).flatMap { FinanceRepository.shared.findTransaction(by: $0) }
        if let cat = liveTx?.category {
            let icon = cat.icon.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedIcon = !icon.isEmpty ? icon : data.categoryIcon
            let tint = paperTint(forPrimary: data.primaryCategory, sub: data.singleCategoryName, isExpense: data.isExpense)
            return (resolvedIcon, tint)
        }
        let tint = paperTint(forPrimary: data.primaryCategory, sub: data.singleCategoryName, isExpense: data.isExpense)
        return (data.categoryIcon, tint)
    }

    /// 纸本低饱和语义色板（严格贴合 Holo 纸感色系，避免高饱和荧光色）
    private static func paperTint(forPrimary primary: String?, sub: String?, isExpense: Bool) -> Color {
        if !isExpense { return .holoToolSuccess }
        let key = (sub ?? primary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryKey = (primary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if ["人情", "红包礼金", "送礼", "请客", "医疗", "健康"].contains(where: { key.contains($0) || primaryKey.contains($0) }) {
            return .holoToolError
        }
        if ["话费", "通讯", "交通", "出行", "数码", "办公", "学习", "房租", "住房"].contains(where: { key.contains($0) || primaryKey.contains($0) }) {
            return .holoToolInfo
        }
        if ["餐饮", "食品", "烟酒", "零食", "咖啡", "饮品", "购物", "服饰", "日用"].contains(where: { key.contains($0) || primaryKey.contains($0) }) {
            return .holoToolWarning
        }
        if ["娱乐", "运动", "宠物", "旅行", "订阅"].contains(where: { key.contains($0) || primaryKey.contains($0) }) {
            return .holoToolAction
        }
        return .holoToolTextSecondary
    }

    private var confirmedSignals: [HoloStatusSignal] {
        var list: [HoloStatusSignal] = []
        let liveTx = data.entityID.flatMap(UUID.init(uuidString:)).flatMap { FinanceRepository.shared.findTransaction(by: $0) }
        let hasWarning = effectiveItemCount >= 2 && (effectiveNeedsReviewCount > 0 || data.receiptWarningReason == "partial_receipt_residual")

        if hasWarning {
            let warnText: String
            if effectiveNeedsReviewCount > 0 {
                warnText = String(localized: "\(effectiveItemCount)件·\(effectiveNeedsReviewCount)待核")
            } else {
                warnText = String(localized: "\(effectiveItemCount)件·待核")
            }
            list.append(
                HoloStatusSignal(
                    id: "receiptReview",
                    priority: .p0Exception,
                    tone: .warning,
                    iconName: "exclamationmark.triangle",
                    text: warnText
                )
            )
        }

        if data.isInstallment || (liveTx?.isInstallment == true) {
            let label: String
            if let periods = data.installmentPeriods, periods > 0 {
                label = String(localized: "分\(periods)期")
            } else if let liveLabel = liveTx?.installmentLabel, !liveLabel.isEmpty {
                label = liveLabel
            } else {
                label = String(localized: "分期")
            }
            list.append(
                HoloStatusSignal(
                    id: "installment",
                    priority: .p1Active,
                    tone: .info,
                    text: label
                )
            )
        }

        if data.isRefundCandidate || (liveTx?.isRefund == true) {
            list.append(
                HoloStatusSignal(
                    id: "refund",
                    priority: .p1Active,
                    tone: .success,
                    iconName: "arrow.uturn.backward",
                    text: String(localized: "退款冲抵")
                )
            )
        }

        let projectName: String? = {
            if let name = data.financeProjectName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
            if let projectId = liveTx?.financeProjectId, let tag = FinanceProjectTagCache.lookup(projectId) {
                return tag.name
            }
            return nil
        }()
        if let projectName, !projectName.isEmpty {
            list.append(
                HoloStatusSignal(
                    id: "financeProject",
                    priority: .p1Active,
                    tone: .neutral,
                    iconName: "folder",
                    text: projectName,
                    maxWidth: 88
                )
            )
        }

        if effectiveItemCount >= 2 && !hasWarning {
            list.append(
                HoloStatusSignal(
                    id: "receiptCount",
                    priority: .p1Active,
                    tone: .info,
                    iconName: "list.bullet",
                    text: String(localized: "\(effectiveItemCount)件明细")
                )
            )
        }

        return list
    }

    private var metadataTitle: String {
        if let note = data.note, !note.isEmpty, note != data.displayTitle {
            return note
        }
        return data.displayTitle
    }

    // MARK: - 文案与辅助

    private var focusHeaderTitle: String {
        if data.isFailed { return String(localized: "入账失败") }
        if data.isRefundCandidate { return String(localized: "退款待确认 · 冲减原支出") }
        let prefix = data.isInstallment
            ? String(localized: "分期支出")
            : (data.isExpense ? String(localized: "支出待确认") : String(localized: "收入待确认"))
        if let account = data.accountName, !account.isEmpty {
            return "\(prefix) · \(account)"
        }
        return prefix
    }

    private var focusHeaderTint: Color {
        if data.isFailed { return .holoToolError }
        if data.isRefundCandidate { return .holoToolSuccess }
        return .holoToolAction
    }

    private var focusHeaderTrailing: String {
        if data.isFailed { return String(localized: "需处理") }
        if data.isRefundCandidate { return String(localized: "不计入收入") }
        if data.isInstallment, let periods = data.installmentPeriods, periods > 0 {
            return String(localized: "共 \(periods) 期")
        }
        return relativeDateText ?? String(localized: "刚刚")
    }

    private var confirmButtonTitle: String {
        if data.isConfirming { return String(localized: "正在记录…") }
        if data.isRefundCandidate { return String(localized: "确认冲减") }
        if data.isInstallment { return String(localized: "确认分期") }
        return String(localized: "确认入账")
    }

    private var formattedAmount: String {
        data.isExpense ? "-¥\(data.amount)" : "+¥\(data.amount)"
    }

    private var accessibilityText: String {
        let category = data.categoryPath ?? String(localized: "未分类")
        let kind = data.isExpense ? String(localized: "支出") : String(localized: "收入")
        return String(localized: "记账：\(data.displayTitle)，\(kind)\(data.amount)元，分类\(category)")
    }

    private var relativeDateText: String? {
        guard let raw = data.date?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let parsed = NLDateParser.parse(raw) else { return nil }
        let calendar = Calendar.current
        if calendar.isDateInToday(parsed) { return nil }
        if calendar.isDateInYesterday(parsed) { return String(localized: "昨天") }
        if let dayBefore = calendar.date(byAdding: .day, value: -2, to: Date()),
           calendar.isDate(parsed, inSameDayAs: dayBefore) { return String(localized: "前天") }
        return Self.dateFormatter.string(from: parsed)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    private func refreshDraftSnapshot() {
        guard data.entityID == nil,
              let msgID = messageID,
              let draft = ReceiptLineItemDraftStore.shared.load(forMessageID: msgID) else {
            return
        }
        localItemCount = draft.items.count
        localNeedsReviewCount = draft.items.filter(\.needsReview).count
    }
}
