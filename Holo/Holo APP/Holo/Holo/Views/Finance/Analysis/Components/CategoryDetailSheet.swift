//
//  CategoryDetailSheet.swift
//  Holo
//
//  分类交易明细弹窗：展示某分类下的具体交易列表
//  按日期分组，复用 TransactionRowView
//

import SwiftUI

// MARK: - CategoryDetailSheet

/// 分类交易明细弹窗
struct CategoryDetailSheet: View {
    let category: Category
    let transactions: [Transaction]
    var lineItemContributions: [LineItemCategoryContribution] = []

    @Environment(\.dismiss) private var dismiss
    @State private var editingTransaction: Transaction?
    @State private var detailLineItemTxID: UUID? = nil
    @State private var cachedDayGroups: [(date: Date, label: String, expense: Decimal, income: Decimal, items: [Transaction])] = []
    @State private var cachedRefundTotals: [UUID: Decimal] = [:]
    @State private var cachedTransferRecords: [UUID: FinanceRepository.TransferRecord] = [:]

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: HoloSpacing.lg) {
                    headerCard
                    if !lineItemContributions.isEmpty {
                        lineItemContributionSection
                    }
                    transactionList
                }
                .padding(HoloSpacing.lg)
                // 弹层高度跟内容走：分类下交易多时不再卡在半屏
                .holoContentFittedSheet(navigationBar: true)
            }
            .background(Color.holoBackground)
            .navigationTitle(category.name)
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（只读查看层，只有 ✕ 关闭）
            .holoMacSheetHeader(category.name)
            #else
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.topBarLeading) {
                    // 只读查看层：关闭钮统一左上 X（§8.8），「完成」暗示有未完成的编辑
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color.holoToolSurface))
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text(String(localized: "关闭")))
                }
            }
            #endif
        }
        .presentationDragIndicator(.visible)
        .onAppear { rebuildCache() }
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionSheet(editingTransaction: transaction) { _ in }
        }
        .sheet(item: Binding(
            get: { detailLineItemTxID.map(LineItemDetailTarget.init) },
            set: { detailLineItemTxID = $0?.id }
        )) { target in
            TransactionLineItemsDetailSheet(transactionID: target.id)
        }
    }

    // MARK: - Header

    private var headerCard: some View {
        HStack(spacing: HoloSpacing.md) {
            transactionCategoryIcon(category, size: 48)

            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Text(category.name)
                    .font(.holoHeading)
                    .foregroundColor(.holoTextPrimary)

                HStack(spacing: HoloSpacing.md) {
                    Label {
                        Text(totalFormattedAmount)
                            .font(.holoCaption)
                            .foregroundColor(.holoTextSecondary)
                    } icon: {
                        Image(systemName: "yensign.circle")
                            .font(.system(size: 12))
                            .foregroundColor(.holoTextSecondary)
                    }

                    Label {
                        Text("\(transactions.count + lineItemContributions.count) 笔")
                            .font(.holoCaption)
                            .foregroundColor(.holoTextSecondary)
                    } icon: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 12))
                            .foregroundColor(.holoTextSecondary)
                    }
                }
            }

            Spacer()
        }
        .padding(HoloSpacing.md)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    // MARK: - Transaction List

    private var transactionList: some View {
        Group {
            if transactions.isEmpty && lineItemContributions.isEmpty {
                emptyState
            } else if !transactions.isEmpty {
                groupedTransactionView
            }
        }
    }

    private struct LineItemDetailTarget: Identifiable {
        let id: UUID
    }

    private var lineItemContributionSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "来自购物明细拆分"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
                .padding(.bottom, 8)
            HoloHairlineDivider()
            ForEach(lineItemContributions) { entry in
                Button {
                    detailLineItemTxID = entry.transactionId
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.merchantName)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(Color.holoToolText)
                                .lineLimit(1)
                            Text(String(localized: "\(entry.date.formatted(.dateTime.month().day())) · \(entry.itemCount) 件商品"))
                                .font(.system(size: 12))
                                .foregroundStyle(Color.holoToolTextSecondary)
                        }
                        Spacer(minLength: 8)
                        Text("-¥\(entry.allocatedAmount.formattedAsCurrency())")
                            .font(.system(size: 14.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoToolText)
                    }
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                HoloHairlineDivider()
            }
        }
    }

    private static let dayHeaderFormatter: DateFormatter = {
        let df = DateFormatter()
        df.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        return df
    }()

    private func rebuildCache() {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: transactions.renderable) { tx in
            cal.startOfDay(for: tx.date)
        }
        cachedDayGroups = grouped.keys.sorted(by: >).compactMap { date in
            guard let dayTxns = grouped[date], !dayTxns.isEmpty else { return nil }
            let totals = dayTxns.statisticsTotals()
            return (date: date, label: Self.dayHeaderFormatter.string(from: date), expense: totals.expense, income: totals.income, items: dayTxns)
        }
        let expenseIDs = transactions.compactMap { ($0.transactionType == .expense && !$0.isRefund && !$0.isTransfer) ? $0.id : nil }
        cachedRefundTotals = FinanceRepository.shared.fetchRefundTotalsByOriginalID(expenseIDs)
        let transferGroupIDs = transactions.compactMap(\.transferGroupId)
        cachedTransferRecords = FinanceRepository.shared.fetchTransferRecordsByGroupId(transferGroupIDs)
    }

    private var groupedTransactionView: some View {
        LazyVStack(spacing: HoloSpacing.lg) {
            ForEach(cachedDayGroups, id: \.date) { group in
                VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    // 日期标题 + 日汇总
                    dateHeader(dateString: group.label, expense: group.expense, income: group.income)

                    // 交易列表
                    VStack(spacing: 0) {
                        ForEach(group.items.renderable) { tx in
                            TransactionRowView(
                                transaction: tx,
                                preloadedRefundTotal: .some(cachedRefundTotals[tx.id]),
                                preloadedTransferRecord: .some(tx.transferGroupId.flatMap { cachedTransferRecords[$0] })
                            ) {
                                editingTransaction = tx
                            }
                            if tx.id != group.items.last?.id {
                                Divider().padding(.leading, 72)
                            }
                        }
                    }
                    .background(Color.holoCardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
                }
            }
        }
    }

    private func dateHeader(dateString: String, expense: Decimal, income: Decimal) -> some View {
        HStack {
            Text(dateString)
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)

            Spacer(minLength: 4)

            if expense > 0 {
                Text("-\(NumberFormatter.compactCurrency(expense))")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundColor(.holoToolError)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else if expense < 0 {
                Text(String(localized: "退 \(NumberFormatter.compactCurrency(-expense))"))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundColor(.holoSuccess)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            if income > 0 {
                Text("+\(NumberFormatter.compactCurrency(income))")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundColor(.holoSuccess)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, HoloSpacing.xs)
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: HoloSpacing.sm) {
            Image(systemName: "tray")
                .font(.system(size: 28, weight: .light))
                .foregroundColor(.holoTextSecondary.opacity(0.5))
            Text("暂无交易记录")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, HoloSpacing.xl)
    }

    // MARK: - Computed

    private var totalFormattedAmount: String {
        let regularTotal = transactions.categoryStatisticsTotal()
        let splitTotal = lineItemContributions.reduce(Decimal(0)) { $0 + $1.allocatedAmount }
        return NumberFormatter.compactCurrency(regularTotal + splitTotal)
    }
}
