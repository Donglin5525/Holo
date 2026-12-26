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

    /// 桌面端空日概览所需的月度统计输入
    var monthAnchor: Date? = nil
    var monthExpense: Decimal? = nil
    var monthIncome: Decimal? = nil
    var monthBudget: Decimal? = nil

    let onEdit: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    /// 发记退款（原支出且可退时显示入口）
    var onRecordRefund: (() -> Void)? = nil
    /// 编辑已有退款（原交易退款属性行点击进入，多笔时先选哪笔）
    var onEditRefunds: (() -> Void)? = nil
    /// 从退款记录跳回原消费（2026-12-02：iPad 详情栏同步支持点击跳转）
    var onShowRefundOrigin: ((UUID, Date) -> Void)? = nil
    /// 桌面端空日概览快速记一笔
    var onQuickAdd: (() -> Void)? = nil
    /// 桌面端就地修改保存后的回调
    var onTransactionUpdated: (() -> Void)? = nil

    /// 原交易的累计退款（金额头徽章与「退款」属性行用；nil=未加载或无退款）
    @State private var refundSummary: (count: Int, total: Decimal)? = nil

    /// 当月一级支出分类聚合：无选中时概览的数据源（macOS 取前 4 名列条，iPad 画分类占比环）
    @State private var monthAggregations: [CategoryAggregation] = []
    /// 概览环里选中的分类（点扇区 / 列表项联动；nil = 看全貌）
    @State private var focusedMonthCategory: Category?

    #if os(macOS)
    private struct DesktopCategorySlice: Identifiable {
        let id: UUID
        let name: String
        let amount: Decimal
        let percentage: Double
    }

    @State private var categories: [Category] = []
    @State private var accounts: [Account] = []
    @State private var loadedTransactionId: UUID? = nil
    @State private var draftNote: String = ""
    @State private var draftRemark: String = ""
    @State private var isSavingInline: Bool = false
    @State private var inlineError: String? = nil
    @State private var monthTopCategories: [DesktopCategorySlice] = []
    #endif

    var body: some View {
        Group {
            if let tx = transaction.renderable {
                #if os(macOS)
                macRecordDetail(tx)
                #else
                recordDetail(tx)
                #endif
            } else {
                #if os(macOS)
                macEmptyOverview
                #else
                emptyGuidance
                #endif
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(macOS)
        .background(Color.holoToolBackground)
        #else
        .background(Color.holoBackground)
        #endif
        .task(id: transaction.renderable?.id) {
            await loadRefundSummary()
            #if os(macOS)
            await syncMacEditorContext()
            #endif
        }
        // 无选中时的当月概览数据：进入、翻月、数据变化时重取
        .task(id: monthAnchor) {
            await loadMonthCategories()
        }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
            Task {
                await loadRefundSummary()
                await loadMonthCategories()
                #if os(macOS)
                await syncMacEditorContext()
                #endif
            }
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

    // MARK: - 无选中：纸本无卡本日摘要 + 本月分类占比 + 引导

    private var emptyGuidance: some View {
        ScrollView(showsIndicators: false) {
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

                // 右栏只放两行今日数字太单薄：补一块本月「钱花在哪」的概览，翻账本时一眼有数
                monthCategorySection

                HoloHairlineDivider()

                Text(String(localized: "轻点左侧一笔交易，在这里核对金额、分类与账户。"))
                    .font(.holoEditorialSerif(size: 15))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.top, 18)
            }
            .frame(maxWidth: 460, alignment: .leading)
            .padding(.horizontal, HoloSpacing.xl)
            .padding(.vertical, HoloSpacing.xl)
        }
    }

    /// 本月分类占比：与统计页同一条环形图管线（PieChartView → HoloDonutChart），
    /// 数据取当月一级支出分类；没有支出时收成一句，不画空环
    @ViewBuilder
    private var monthCategorySection: some View {
        Text(String(localized: "本月支出"))
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.6)
            .foregroundColor(.holoToolTextSecondary)
            .padding(.top, 24)
            .padding(.bottom, 12)

        if monthAggregations.allSatisfy({ $0.amount <= 0 }) {
            Text(String(localized: "暂无数据，这就开始记一笔吧！"))
                .font(.holoEditorialSerif(size: 15))
                .foregroundColor(.holoToolTextSecondary)
                .padding(.bottom, 24)
        } else {
            PieChartView(
                aggregations: monthAggregations,
                selectedCategory: focusedMonthCategory,
                colors: monthCategoryColors,
                onSelectCategory: { focusedMonthCategory = $0 }
            )
            monthCategoryFooter
                .padding(.bottom, 24)
        }
    }

    /// 与统计页分类构成图同一套配色：V4 分类色板，「其他」或第 6 类之后退石灰色
    private var monthCategoryColors: [Color] {
        let palette = Color.holoChartCategoryPalette
        return monthAggregations.enumerated().map { index, aggregation in
            if aggregation.category.name == "其他" && monthAggregations.count > 1 {
                return .holoChartStone
            }
            return palette.indices.contains(index) ? palette[index] : .holoChartStone
        }
    }

    /// 环下方一行：选了分类显示它的金额与占比 + 「查看全部」；没选时点出最大项
    @ViewBuilder
    private var monthCategoryFooter: some View {
        let positive = monthAggregations.filter { $0.amount > 0 }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let focused = focusedMonthCategory.flatMap({ selected in
                positive.first(where: { $0.category.id == selected.id })
            }) {
                Text("\(focused.category.name) · \(focused.formattedCompactAmount)（占 \(focused.formattedPercentage)）")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Button {
                    focusedMonthCategory = nil
                } label: {
                    Text("查看全部")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.holoPrimary)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if let top = positive.first {
                Text("最大项：\(top.category.name) 占 \(top.formattedPercentage)")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("点击扇区看占比")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: 18)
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

                // 一期 M3：购物小账明细无侵入附加挂点（仅普通支出可见）
                TransactionLineItemsEntrySection(
                    transactionID: tx.id,
                    isEligibleExpense: tx.transactionType == .expense
                        && !tx.isTransfer
                        && !tx.isRefund
                        && !tx.isReconciliationAdjustment
                )

                // 属性区
                VStack(spacing: 0) {
                    attributeRow(String(localized: "分类"),
                                 value: tx.category?.name ?? String(localized: "未分类"))
                    attributeRow(String(localized: "账户"),
                                 value: tx.account?.name ?? String(localized: "未指定"))
                    attributeRow(String(localized: "日期"), value: fullDateText(tx.date))

                    if tx.isRefund, let originalId = tx.refundOfTransactionId,
                       let original = FinanceRepository.shared.findTransaction(by: originalId) {
                        let summary = "\(original.note?.isEmpty == false ? original.note! : (original.category?.name ?? "")) · \(original.formattedAmount)"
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

    // MARK: - 无选中时的当月概览数据（macOS 列条 / iPad 占比环共用）

    /// 当月一级支出分类聚合：进入、翻月、财务数据变化时重取
    private func loadMonthCategories() async {
        let anchor = monthAnchor ?? Date()
        let calendar = Calendar.current
        guard let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: anchor)),
              let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
            applyMonthAggregations([])
            return
        }
        applyMonthAggregations((try? await FinanceRepository.shared.getTopLevelCategoryAggregations(
            from: monthStart,
            to: monthEnd,
            type: .expense
        )) ?? [])
    }

    private func applyMonthAggregations(_ aggregations: [CategoryAggregation]) {
        monthAggregations = aggregations
        #if os(macOS)
        monthTopCategories = aggregations.prefix(4).map { item in
            DesktopCategorySlice(
                id: item.id,
                name: item.category.name,
                amount: item.amount,
                percentage: item.percentage
            )
        }
        #endif
    }

    #if os(macOS)
    // MARK: - macOS 桌面详情栏（纸本就地编辑 + 空日当月概览）

    private var hasUnsavedTextChanges: Bool {
        guard let tx = transaction, !tx.isInvalidated, !tx.isRefund else { return false }
        return draftNote != (tx.note ?? "") || draftRemark != (tx.remark ?? "")
    }

    private func syncMacEditorContext(forceReset: Bool = false) async {
        guard let tx = transaction, !tx.isInvalidated else {
            loadedTransactionId = nil
            draftNote = ""
            draftRemark = ""
            categories = []
            accounts = []
            inlineError = nil
            return
        }
        let isSameTransaction = loadedTransactionId == tx.id
        if !isSameTransaction || forceReset || !hasUnsavedTextChanges {
            loadedTransactionId = tx.id
            draftNote = tx.note ?? ""
            draftRemark = tx.remark ?? ""
        }
        inlineError = nil

        if !tx.isRefund {
            let loadedCategories = (try? await FinanceRepository.shared.getCategories(by: tx.transactionType)) ?? []
            let loadedAccounts = (try? await FinanceRepository.shared.getAllAccounts()) ?? []
            categories = loadedCategories
            accounts = loadedAccounts
        } else {
            categories = []
            accounts = []
        }
    }

    private func updateCategoryInline(_ category: Category, for tx: Transaction) {
        guard !tx.isInvalidated, !tx.isRefund else { return }
        inlineError = nil
        let pendingNote = hasUnsavedTextChanges ? draftNote.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let pendingRemark = hasUnsavedTextChanges ? draftRemark.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        Task {
            do {
                try await FinanceRepository.shared.updateTransaction(
                    tx,
                    updates: TransactionUpdates(category: category, note: pendingNote, remark: pendingRemark)
                )
                onTransactionUpdated?()
            } catch {
                inlineError = error.localizedDescription
            }
        }
    }

    private func updateAccountInline(_ account: Account, for tx: Transaction) {
        guard !tx.isInvalidated, !tx.isRefund else { return }
        inlineError = nil
        let pendingNote = hasUnsavedTextChanges ? draftNote.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let pendingRemark = hasUnsavedTextChanges ? draftRemark.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        Task {
            do {
                try await FinanceRepository.shared.updateTransaction(
                    tx,
                    updates: TransactionUpdates(account: account, note: pendingNote, remark: pendingRemark)
                )
                onTransactionUpdated?()
            } catch {
                inlineError = error.localizedDescription
            }
        }
    }

    private func commitInlineTextEdits(_ tx: Transaction) {
        guard !tx.isInvalidated, !tx.isRefund, !isSavingInline else { return }
        let trimmedNote = draftNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRemark = draftRemark.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedNote != (tx.note ?? "") || trimmedRemark != (tx.remark ?? "") else { return }

        isSavingInline = true
        inlineError = nil
        Task {
            defer { isSavingInline = false }
            do {
                try await FinanceRepository.shared.updateTransaction(
                    tx,
                    updates: TransactionUpdates(note: trimmedNote, remark: trimmedRemark)
                )
                onTransactionUpdated?()
            } catch {
                inlineError = error.localizedDescription
            }
        }
    }

    private var macEmptyOverview: some View {
        let spent = monthExpense ?? 0
        let income = monthIncome ?? 0
        let budget = monthBudget ?? 0
        let budgetProgress = budget > 0
            ? min(max(Double(truncating: NSDecimalNumber(decimal: spent / budget)), 0), 1.0)
            : 0
        let usedPct = budget > 0
            ? Int((Double(truncating: NSDecimalNumber(decimal: spent / budget)) * 100).rounded())
            : 0

        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text(String(localized: "本日暂无记录 · 本月支出概览"))
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.4)
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.bottom, 12)

                HStack(alignment: .firstTextBaseline) {
                    Text(NumberFormatter.currency.string(from: spent as NSDecimalNumber) ?? "¥0.00")
                        .font(.holoHeroNumber(size: 32))
                        .monospacedDigit()
                        .foregroundColor(.holoToolText)

                    Spacer()

                    if income > 0 {
                        Text(String(localized: "收入 +\(NumberFormatter.currency.string(from: income as NSDecimalNumber) ?? "¥0.00")"))
                            .font(.system(size: 12.5))
                            .monospacedDigit()
                            .foregroundColor(.holoSuccessText)
                    }
                }

                if budget > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.holoToolText.opacity(0.08))
                                    .frame(height: 4)
                                Capsule()
                                    .fill(spent > budget ? Color.holoError : Color.holoToolAction)
                                    .frame(width: geo.size.width * CGFloat(budgetProgress), height: 4)
                            }
                        }
                        .frame(height: 4)

                        HStack {
                            Text(String(localized: "预算 \(NumberFormatter.currency.string(from: budget as NSDecimalNumber) ?? "¥0.00")"))
                            Spacer()
                            Text(String(localized: "已用 \(usedPct)%"))
                        }
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundColor(.holoToolTextSecondary)
                    }
                    .padding(.top, 12)
                }

                HoloHairlineDivider()
                    .padding(.vertical, 18)

                Text(String(localized: "本月主要支出分类"))
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.2)
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.bottom, 12)

                if monthTopCategories.isEmpty {
                    Text(String(localized: "本月还没有支出分类记录。"))
                        .font(.system(size: 13))
                        .foregroundColor(.holoToolTextSecondary)
                } else {
                    VStack(spacing: 12) {
                        ForEach(Array(monthTopCategories.enumerated()), id: \.element.id) { index, item in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(item.name)
                                        .font(.system(size: 13, weight: index == 0 ? .semibold : .regular))
                                        .foregroundColor(.holoToolText)
                                    Text(String(format: "%.0f%%", item.percentage))
                                        .font(.system(size: 11.5))
                                        .monospacedDigit()
                                        .foregroundColor(.holoToolTextSecondary)
                                    Spacer()
                                    Text(NumberFormatter.currency.string(from: item.amount as NSDecimalNumber) ?? "¥0.00")
                                        .font(.system(size: 13, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundColor(.holoToolText)
                                }

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.holoToolText.opacity(0.06))
                                            .frame(height: 3)
                                        Capsule()
                                            .fill(index == 0 ? Color.holoToolAction : Color.holoToolTextSecondary.opacity(0.4))
                                            .frame(
                                                width: max(4, geo.size.width * CGFloat(min(max(item.percentage / 100.0, 0), 1))),
                                                height: 3
                                            )
                                    }
                                }
                                .frame(height: 3)
                            }
                        }
                    }
                }

                HoloHairlineDivider()
                    .padding(.vertical, 20)

                if let onQuickAdd {
                    #if os(macOS)
                    // macOS 左下角边栏已有橙色主按钮「+ 记一笔 ⌘N」，此处收敛为克制的纸本轻按钮，守「一页一橙」
                    HoloMacHeaderActionButton(
                        title: String(localized: "记一笔 (⌘N)"),
                        systemName: "plus",
                        action: onQuickAdd
                    )
                    #else
                    Button(action: onQuickAdd) {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                            Text(String(localized: "记一笔"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("⌘N")
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.holoToolOnAction.opacity(0.18))
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        }
                        .foregroundColor(.holoToolOnAction)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Color.holoToolAction, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .holoHover()
                    #endif
                }
            }
            .frame(maxWidth: 460, alignment: .leading)
            .padding(.horizontal, 36)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func macRecordDetail(_ tx: Transaction) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                // 金额头
                VStack(alignment: .leading, spacing: 6) {
                    Text(tx.isRefund
                         ? String(localized: "退款")
                         : (tx.transactionType == .income
                            ? String(localized: "收入")
                            : String(localized: "支出")))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)

                    Text((tx.transactionType == .income ? "+" : "-") + tx.formattedAmount)
                        .font(.holoHeroNumber(size: 36))
                        .monospacedDigit()
                        .foregroundColor(tx.transactionType == .income ? .holoSuccessText : .holoToolText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)

                    HStack(spacing: 8) {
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
                }
                .padding(.bottom, 18)

                // 票根区（属性区上方；有票才出现）
                TransactionReceiptDetailSection(transaction: tx)

                // 一期 M3：购物小账明细无侵入附加挂点（仅普通支出可见）
                TransactionLineItemsEntrySection(
                    transactionID: tx.id,
                    isEligibleExpense: tx.transactionType == .expense
                        && !tx.isTransfer
                        && !tx.isRefund
                        && !tx.isReconciliationAdjustment
                )

                HoloHairlineDivider()

                // 纸本无卡属性与就地编辑区
                VStack(spacing: 0) {
                    if !tx.isRefund {
                        macEditableRow(title: String(localized: "名称")) {
                            TextField(String(localized: "添加名称…"), text: $draftNote)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13.5))
                                .foregroundColor(.holoToolText)
                                .onSubmit { commitInlineTextEdits(tx) }
                        }
                        HoloHairlineDivider()

                        macEditableRow(title: String(localized: "分类")) {
                            Menu {
                                ForEach(categories.renderable, id: \.id) { category in
                                    Button {
                                        updateCategoryInline(category, for: tx)
                                    } label: {
                                        if tx.category?.id == category.id {
                                            Label(category.name, systemImage: "checkmark")
                                        } else {
                                            Text(category.name)
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(tx.category?.name ?? String(localized: "未分类"))
                                        .font(.system(size: 13.5))
                                        .foregroundColor(.holoToolText)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(.holoToolTextSecondary)
                                }
                            }
                            // 系统 borderlessButton 会自带一枚「⇕」指示符，与自绘的上下箭头叠成两枚
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .menuIndicator(.hidden)
                            .fixedSize()
                        }
                        HoloHairlineDivider()

                        macEditableRow(title: String(localized: "账户")) {
                            Menu {
                                ForEach(accounts.renderable, id: \.id) { account in
                                    Button {
                                        updateAccountInline(account, for: tx)
                                    } label: {
                                        if tx.account?.id == account.id {
                                            Label(account.name, systemImage: "checkmark")
                                        } else {
                                            Text(account.name)
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(tx.account?.name ?? String(localized: "未指定"))
                                        .font(.system(size: 13.5))
                                        .foregroundColor(.holoToolText)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(.holoToolTextSecondary)
                                }
                            }
                            // 系统 borderlessButton 会自带一枚「⇕」指示符，与自绘的上下箭头叠成两枚
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .menuIndicator(.hidden)
                            .fixedSize()
                        }
                        HoloHairlineDivider()
                    } else {
                        macAttributeRow(String(localized: "分类"), value: tx.category?.name ?? String(localized: "未分类"))
                        HoloHairlineDivider()
                        macAttributeRow(String(localized: "账户"), value: tx.account?.name ?? String(localized: "未指定"))
                        HoloHairlineDivider()
                        if let note = tx.note, !note.isEmpty {
                            macAttributeRow(String(localized: "名称"), value: note)
                            HoloHairlineDivider()
                        }
                    }

                    macAttributeRow(String(localized: "日期"), value: fullDateText(tx.date))
                    HoloHairlineDivider()

                    if !tx.isRefund {
                        macEditableRow(title: String(localized: "备注")) {
                            TextField(String(localized: "添加备注…"), text: $draftRemark)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13.5))
                                .foregroundColor(.holoToolText)
                                .onSubmit { commitInlineTextEdits(tx) }
                        }
                        HoloHairlineDivider()
                    } else if let remark = tx.remark, !remark.isEmptyForDisplay {
                        macAttributeRow(String(localized: "备注"), value: remark)
                        HoloHairlineDivider()
                    }

                    if tx.isRefund, let originalId = tx.refundOfTransactionId,
                       let original = FinanceRepository.shared.findTransaction(by: originalId) {
                        let summary = "\(original.note?.isEmpty == false ? original.note! : (original.category?.name ?? "")) · \(original.formattedAmount)"
                        if let onShowRefundOrigin {
                            Button {
                                onShowRefundOrigin(original.id, original.date)
                            } label: {
                                HStack {
                                    macAttributeRow(String(localized: "关联原交易"), value: summary)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.holoToolTextSecondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .holoHover()
                        } else {
                            macAttributeRow(String(localized: "关联原交易"), value: summary)
                        }
                        HoloHairlineDivider()
                    } else if let refundSummary {
                        if let onEditRefunds {
                            Button {
                                onEditRefunds()
                            } label: {
                                HStack {
                                    macAttributeRow(
                                        String(localized: "退款"),
                                        value: String(localized: "\(refundSummary.count) 笔 · 共 ¥\(refundSummary.total.formattedAsCurrency())")
                                    )
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.holoToolTextSecondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .holoHover()
                        } else {
                            macAttributeRow(
                                String(localized: "退款"),
                                value: String(localized: "\(refundSummary.count) 笔 · 共 ¥\(refundSummary.total.formattedAsCurrency())")
                            )
                        }
                        HoloHairlineDivider()
                    }

                    if let tags = tx.tags, !tags.isEmpty {
                        macAttributeRow(String(localized: "标签"), value: tags.joined(separator: " · "))
                        HoloHairlineDivider()
                    }
                    if tx.isAICreated {
                        macAttributeRow(String(localized: "来源"), value: String(localized: "HoloAI 记录"))
                        HoloHairlineDivider()
                    }
                }

                if hasUnsavedTextChanges {
                    HStack {
                        Text(String(localized: "按回车或点击右侧保存名称与备注"))
                            .font(.system(size: 12))
                            .foregroundColor(.holoToolTextSecondary)
                        Spacer()
                        Button {
                            commitInlineTextEdits(tx)
                        } label: {
                            Text(isSavingInline ? String(localized: "保存中…") : String(localized: "保存修改"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.holoToolOnAction)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Color.holoToolAction, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSavingInline)
                    }
                    .padding(.top, 12)
                }

                if let inlineError {
                    Text(inlineError)
                        .font(.system(size: 12))
                        .foregroundColor(.holoError)
                        .padding(.top, 8)
                }

                // 操作入口（纸本极细描边按钮）
                HStack(spacing: 10) {
                    macActionButton(String(localized: "完整编辑"), icon: "pencil") { onEdit() }
                    macActionButton(String(localized: "复制"), icon: "doc.on.doc") { onCopy() }
                    if canRecordRefund, let onRecordRefund {
                        macActionButton(String(localized: "记退款"), icon: "arrow.uturn.backward") {
                            onRecordRefund()
                        }
                    }
                    macActionButton(String(localized: "删除"), icon: "trash", isDestructive: true) { onDelete() }
                }
                .padding(.top, 22)
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func macEditableRow<Control: View>(title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 72, alignment: .leading)
            control()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
    }

    private func macAttributeRow(_ title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.system(size: 13.5))
                .foregroundColor(.holoToolText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
    }

    private func macActionButton(
        _ title: String,
        icon: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: isDestructive ? .destructive : nil, action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundColor(isDestructive ? .holoError : .holoToolText)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                    .fill(Color.holoToolSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                    .strokeBorder(
                        isDestructive ? Color.holoError.opacity(0.35) : Color.holoToolBorder,
                        lineWidth: 0.5
                    )
            )
        }
        .buttonStyle(.plain)
        .holoHover()
    }
    #endif
}

private extension String {
    /// 备注展示判空（避免显示纯空白备注）
    var isEmptyForDisplay: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
