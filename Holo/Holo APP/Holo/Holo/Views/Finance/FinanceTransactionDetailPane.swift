//
//  FinanceTransactionDetailPane.swift
//  Holo
//
//  iPad 财务工作台右栏（2026-09-16 可用性改造方案 2A）：
//  宽屏双栏下左侧账本保持原位，右侧显示所选记录的完整信息与处理入口；
//  无选中时给出本日摘要与「选择一笔查看」引导，不出空白马赛克。
//

import SwiftUI

struct FinanceTransactionDetailPane: View {

    /// 所选记录（nil = 无选中；删除后从列表找不到会自动回到无选中态）
    let transaction: Transaction?

    /// 无选中时的本日摘要（支出 / 收入 / 笔数）
    let daySummary: DaySummary

    struct DaySummary {
        var expense: Decimal
        var income: Decimal
        var count: Int

        init(expense: Decimal, income: Decimal, count: Int) {
            self.expense = expense
            self.income = income
            self.count = count
        }
    }

    let onEdit: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    /// 发记退款（原支出且可退时显示入口）
    var onRecordRefund: (() -> Void)? = nil
    /// 编辑已有退款（原交易退款属性行点击进入，多笔时先选哪笔）
    var onEditRefunds: (() -> Void)? = nil
    /// 从退款记录跳回原消费（2026-12-02：iPad 详情栏同步支持点击跳转）
    var onShowRefundOrigin: ((UUID, Date) -> Void)? = nil

    /// 原交易的累计退款（金额头徽章与「退款」属性行用；nil=未加载或无退款）
    @State private var refundSummary: (count: Int, total: Decimal)? = nil

    var body: some View {
        Group {
            if let tx = transaction {
                recordDetail(tx)
            } else {
                emptyGuidance
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.holoBackground)
        .task(id: transaction?.id) { await loadRefundSummary() }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
            Task { await loadRefundSummary() }
        }
    }

    /// 原交易的退款汇总（非支出交易不查）
    private func loadRefundSummary() async {
        // 交易被删除后广播仍会触发本刷新：已死对象不得访问属性也不得写 @State（body 读已死属性同样闪退），
        // 直接返回，由父级数据源重取后清空选中态
        guard let tx = transaction, !tx.isInvalidated else { return }
        guard tx.transactionType == .expense,
              !tx.isRefund else {
            refundSummary = nil
            return
        }
        let refunds = (try? await FinanceRepository.shared.getRefunds(for: tx)) ?? []
        refundSummary = refunds.isEmpty
            ? nil
            : (count: refunds.count, total: refunds.reduce(Decimal(0)) { $0 + $1.amountAsDecimal })
    }

    /// 可对当前记录发起退款：普通支出（非分期、非退款笔）
    private var canRecordRefund: Bool {
        guard let tx = transaction else { return false }
        return tx.transactionType == .expense && !tx.isInstallment && !tx.isRefund
    }

    // MARK: - 无选中：纸本无卡本日摘要 + 引导

    private var emptyGuidance: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()

            VStack(alignment: .leading, spacing: 0) {
                Text(String(localized: "本日概况"))
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.6)
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.bottom, 10)

                HoloHairlineDivider()

                summaryRow(
                    title: String(localized: "本日支出"),
                    amount: daySummary.expense,
                    color: .holoToolText
                )

                HoloHairlineDivider()

                summaryRow(
                    title: String(localized: "本日收入"),
                    amount: daySummary.income,
                    color: .holoSuccessText
                )

                HoloHairlineDivider()

                Text(String(localized: "轻点左侧一笔交易，在这里核对金额、分类与账户。"))
                    .font(.holoEditorialSerif(size: 15))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.top, 18)
            }
            .frame(maxWidth: 400, alignment: .leading)
            .padding(.horizontal, HoloSpacing.xl)

            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func summaryRow(title: String, amount: Decimal, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 14))
                .foregroundColor(.holoToolTextSecondary)
            Spacer()
            Text(NumberFormatter.currency.string(from: amount as NSDecimalNumber) ?? "¥0.00")
                .font(.holoHeroNumber(size: 24))
                .monospacedDigit()
                .foregroundColor(color)
        }
        .padding(.vertical, 16)
    }

    // MARK: - 选中：完整信息 + 处理入口

    private func recordDetail(_ tx: Transaction) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: HoloSpacing.lg) {
                // 金额头
                VStack(alignment: .leading, spacing: 6) {
                    Text(tx.isRefund
                         ? String(localized: "退款")
                         : (tx.transactionType == .income
                            ? String(localized: "收入")
                            : String(localized: "支出")))
                        .font(.holoBody)
                        .foregroundColor(.holoTextSecondary)

                    Text((tx.transactionType == .income ? "+" : "-") + tx.formattedAmount)
                        .font(.holoHeroNumber(size: 34))
                        .monospacedDigit()
                        .foregroundColor(tx.transactionType == .income ? .holoSuccess : .holoError)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                    if let label = tx.installmentLabel {
                        CardBadge(text: label, color: .holoPrimary)
                            .fixedSize()
                    }
                    if tx.isRefund {
                        CardBadge(text: String(localized: "退款"), color: .holoSuccessDark)
                            .fixedSize()
                    } else if let refundSummary {
                        CardBadge(
                            text: String(localized: "已退 \(refundSummary.total.formattedAsCurrency())"),
                            color: .holoSuccessDark
                        )
                        .fixedSize()
                    }
                }
                .padding(.top, HoloSpacing.xl)

                // 票根区（属性区上方；有票才出现）
                TransactionReceiptDetailSection(transaction: tx)

                // 属性区
                VStack(spacing: 0) {
                    attributeRow(String(localized: "分类"),
                                 value: tx.category?.name ?? String(localized: "未分类"))
                    attributeRow(String(localized: "账户"),
                                 value: tx.account?.name ?? String(localized: "未指定"))
                    attributeRow(String(localized: "日期"), value: fullDateText(tx.date))

                    if tx.isRefund, let originalId = tx.refundOfTransactionId,
                       let original = FinanceRepository.shared.findTransaction(by: originalId) {
                        let summary = "\(original.note?.isEmpty == false ? original.note! : (original.category?.name ?? "")) · ¥\(original.formattedAmount)"
                        if let onShowRefundOrigin {
                            Button {
                                onShowRefundOrigin(original.id, original.date)
                            } label: {
                                HStack {
                                    attributeRow(String(localized: "关联原交易"), value: summary)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(.holoTextSecondary)
                                        .padding(.trailing, HoloSpacing.lg)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            attributeRow(String(localized: "关联原交易"), value: summary)
                        }
                    } else if let refundSummary {
                        if let onEditRefunds {
                            Button {
                                onEditRefunds()
                            } label: {
                                HStack {
                                    attributeRow(
                                        String(localized: "退款"),
                                        value: String(localized: "\(refundSummary.count) 笔 · 共 ¥\(refundSummary.total.formattedAsCurrency())")
                                    )
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(.holoTextSecondary)
                                        .padding(.trailing, HoloSpacing.lg)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            attributeRow(
                                String(localized: "退款"),
                                value: String(localized: "\(refundSummary.count) 笔 · 共 ¥\(refundSummary.total.formattedAsCurrency())")
                            )
                        }
                    }

                    if let note = tx.note, !note.isEmpty {
                        attributeRow(String(localized: "名称"), value: note)
                    }
                    if let remark = tx.remark, !remark.isEmptyForDisplay {
                        attributeRow(String(localized: "备注"), value: remark)
                    }
                    if let tags = tx.tags, !tags.isEmpty {
                        attributeRow(String(localized: "标签"), value: tags.joined(separator: " · "))
                    }
                    if tx.isAICreated {
                        attributeRow(String(localized: "来源"), value: String(localized: "HoloAI 记录"))
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: HoloRadius.lg)
                        .fill(Color.holoCardBackground)
                )

                // 操作入口
                HStack(spacing: HoloSpacing.md) {
                    paneAction(String(localized: "编辑"), icon: "pencil") { onEdit() }
                    paneAction(String(localized: "复制"), icon: "doc.on.doc") { onCopy() }
                    if canRecordRefund, let onRecordRefund {
                        paneAction(String(localized: "记退款"), icon: "arrow.uturn.backward") {
                            onRecordRefund()
                        }
                    }
                    paneAction(String(localized: "删除"), icon: "trash", role: .destructive) { onDelete() }
                }
            }
            .padding(.horizontal, HoloSpacing.xl)
            .padding(.bottom, HoloSpacing.xl)
        }
    }

    private func attributeRow(_ title: String, value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .font(.holoBody)
                .foregroundColor(.holoTextSecondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(.holoBody)
                .foregroundColor(.holoTextPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.vertical, 12)
    }

    private func paneAction(_ title: String, icon: String,
                            role: ButtonRole? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                Text(title)
                    .font(.holoLabel)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: HoloRadius.lg)
                    .fill(Color.holoCardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HoloRadius.lg)
                    .strokeBorder(role == .destructive ? Color.holoError.opacity(0.35) : Color.holoBorder,
                                  lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .holoHover()
        .foregroundColor(role == .destructive ? .holoError : .holoTextPrimary)
    }

    // MARK: - 格式化

    private func fullDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 EEE HH:mm:ss"
        return formatter.string(from: date)
    }
}

private extension String {
    /// 备注展示判空（避免显示纯空白备注）
    var isEmptyForDisplay: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
