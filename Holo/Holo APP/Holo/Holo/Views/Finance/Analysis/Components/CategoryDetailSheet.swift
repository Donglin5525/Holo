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

    @Environment(\.dismiss) private var dismiss
    @State private var editingTransaction: Transaction?

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: HoloSpacing.lg) {
                    headerCard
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
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionSheet(editingTransaction: transaction) { _ in }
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
                        Text("\(transactions.count) 笔")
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
            if transactions.isEmpty {
                emptyState
            } else {
                groupedTransactionView
            }
        }
    }

    private var groupedTransactionView: some View {
        let grouped = Dictionary(grouping: transactions) { tx in
            Calendar.current.startOfDay(for: tx.date)
        }

        return VStack(spacing: HoloSpacing.lg) {
            ForEach(
                grouped.keys.sorted(by: >),
                id: \.self
            ) { date in
                VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    // 日期标题 + 日汇总
                    dateHeader(date: date, transactions: grouped[date] ?? [])

                    // 交易列表
                    VStack(spacing: 0) {
                        ForEach(grouped[date] ?? []) { tx in
                            TransactionRowView(transaction: tx) {
                                editingTransaction = tx
                            }
                            if tx.id != grouped[date]?.last?.id {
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

    private func dateHeader(date: Date, transactions dayTxns: [Transaction]) -> some View {
        let df = DateFormatter()
        df.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        let dateString = df.string(from: date)
        let expense = dayTxns
            .filter { $0.statisticsType == .expense }
            .reduce(Decimal(0)) { $0 + $1.statisticsAmount }
        let income = dayTxns
            .filter { $0.statisticsType == .income }
            .reduce(Decimal(0)) { $0 + $1.statisticsAmount }

        return HStack {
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
        let total = transactions.reduce(Decimal(0)) { $0 + $1.amount.decimalValue }
        return NumberFormatter.compactCurrency(total)
    }
}
