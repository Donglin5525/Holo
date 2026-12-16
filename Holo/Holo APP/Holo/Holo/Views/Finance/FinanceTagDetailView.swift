//
//  FinanceTagDetailView.swift
//  Holo
//
//  财务标签详情页：轻量复盘视图（净支出、笔数、均单、月度趋势、关联流水、历史补标）
//

import SwiftUI

struct FinanceTagDetailView: View {
    let initialTagName: String
    var showsCloseButton: Bool = false

    @Environment(\.dismiss) private var dismiss
    @State private var tagName: String
    @State private var scope: TagDetailScope = .year
    @State private var transactions: [Transaction] = []
    @State private var monthlyPoints: [FinanceTagMonthPoint] = []
    @State private var cachedNetExpense: Decimal = 0
    @State private var cachedNonRefundCount: Int = 0
    @State private var cachedRefundCount: Int = 0
    @State private var cachedAverageAmount: Decimal = 0
    @State private var cachedDayGroups: [(dayKey: Date, dayLabel: String, dayNet: Decimal, items: [Transaction])] = []
    @State private var showBackfillSheet = false
    @State private var showEditSheet = false

    private enum TagDetailScope: String, CaseIterable, Identifiable {
        case month = "本月"
        case year = "今年"
        case all = "全部"
        var id: String { rawValue }
    }

    init(tagName: String, showsCloseButton: Bool = false) {
        self.initialTagName = tagName
        self.showsCloseButton = showsCloseButton
        _tagName = State(initialValue: tagName)
    }

    private var dateRange: ClosedRange<Date>? {
        let cal = Calendar.current
        let now = Date()
        switch scope {
        case .month:
            guard let interval = cal.dateInterval(of: .month, for: now) else { return nil }
            return interval.start...interval.end
        case .year:
            guard let interval = cal.dateInterval(of: .year, for: now) else { return nil }
            return interval.start...interval.end
        case .all:
            return nil
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                scopeBar
                heroSection

                if monthlyPoints.contains(where: { $0.amount > 0 }) {
                    monthlyBars
                }

                listHeader

                if cachedDayGroups.isEmpty {
                    Text("该时段暂无记录")
                        .font(.custom("HoloNoteSerif-Regular", size: 15))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .padding(.vertical, 36)
                } else {
                    ForEach(cachedDayGroups, id: \.dayKey) { section in
                        daySection(dayLabel: section.dayLabel, dayNet: section.dayNet, items: section.items)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .navigationTitle(tagName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        // Mac：从标签管理推入时系统工具栏会盖住财务纸本顶栏，改用统一纸本子页头；
        // 从分析区以弹层打开（showsCloseButton）时是弹层根页，保留原工具栏
        .financeTagDetailMacChrome(isPushed: !showsCloseButton) { pushed in
            pushed.holoMacSubpage(tagName) {
                if FinanceTagRepository.shared.tag(named: tagName) != nil {
                    HoloMacHeaderGhostButton(
                        title: String(localized: "编辑"),
                        foregroundColor: .holoToolText
                    ) {
                        showEditSheet = true
                    }
                }
            }
        } sheetRoot: { root in
            root.toolbar { tagToolbarContent }
        }
        #else
        .toolbar { tagToolbarContent }
        #endif
        .onAppear { reload() }
        .onChange(of: scope) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .financeTagsDidChange)) { _ in reload() }
        .sheet(isPresented: $showBackfillSheet) {
            FinanceTagBackfillSheet(tagName: tagName) {
                reload()
            }
        }
        .sheet(isPresented: $showEditSheet) {
            if let item = FinanceTagRepository.shared.tag(named: tagName) {
                FinanceTagEditorSheet(tag: item) { updatedName in
                    if let updatedName {
                        tagName = updatedName
                    }
                    reload()
                }
            }
        }
    }

    /// 标签详情导航栏动作（iOS；Mac 仅弹层根页使用）
    @ToolbarContentBuilder
    private var tagToolbarContent: some ToolbarContent {
        if showsCloseButton {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            if FinanceTagRepository.shared.tag(named: tagName) != nil {
                Button("编辑") { showEditSheet = true }
                    .foregroundStyle(Color.holoToolText)
            }
        }
    }

    private var scopeBar: some View {
        HStack(spacing: 20) {
            ForEach(TagDetailScope.allCases) { item in
                Button {
                    scope = item
                } label: {
                    VStack(spacing: 6) {
                        Text(item.rawValue)
                            .font(.system(size: 14, weight: scope == item ? .semibold : .regular))
                            .foregroundStyle(scope == item ? Color.holoToolText : Color.holoToolTextSecondary)
                        Rectangle()
                            .fill(scope == item ? Color.holoToolText : Color.clear)
                            .frame(height: 2)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.top, 12)
        .overlay(alignment: .bottom) { HoloHairlineDivider() }
    }

    private var heroSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("净支出")
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
                .padding(.top, 18)

            Text("¥\(cachedNetExpense.formattedAsCurrency())")
                .font(.custom("HoloNoteSerif-Bold", size: 34))
                .monospacedDigit()
                .foregroundStyle(Color.holoToolText)

            HStack(spacing: 14) {
                Text(String(localized: "共 \(cachedNonRefundCount) 笔"))
                if cachedNonRefundCount > 0 {
                    Text(String(localized: "均单 ¥\(cachedAverageAmount.formattedAsCurrency())"))
                }
                if cachedRefundCount > 0 {
                    Text(String(localized: "含 \(cachedRefundCount) 笔退款"))
                }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Color.holoToolTextSecondary)
        }
        .padding(.bottom, 16)
    }

    private var monthlyBars: some View {
        let maxVal = monthlyPoints.map(\.amount).max() ?? 1
        let safeMax = maxVal > 0 ? NSDecimalNumber(decimal: maxVal).doubleValue : 1
        return HStack(alignment: .bottom, spacing: 12) {
            ForEach(monthlyPoints) { pt in
                let ratio = max(0.06, NSDecimalNumber(decimal: pt.amount).doubleValue / safeMax)
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(pt.isCurrent ? Color.holoToolAction : Color.holoToolText.opacity(0.22))
                        .frame(maxWidth: 24)
                        .frame(height: pt.amount > 0 ? CGFloat(ratio) * 64 : 3)
                    Text(pt.label)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 92, alignment: .bottom)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { HoloHairlineDivider() }
    }

    private var listHeader: some View {
        HStack {
            Text("关联账单")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.holoToolTextSecondary)
            Spacer()
            Button {
                showBackfillSheet = true
            } label: {
                HStack(spacing: 3) {
                    Text("从历史补标")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolAction)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 16)
        .padding(.bottom, 4)
    }

    private func daySection(dayLabel: String, dayNet: Decimal, items: [Transaction]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(dayLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                if dayNet > 0 {
                    Text("¥\(dayNet.formattedAsCurrency())")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
            }
            .padding(.top, 14)
            .padding(.bottom, 6)

            ForEach(items.renderable, id: \.id) { tx in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        let hasCustomNote = tx.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                        Text(hasCustomNote ? tx.note! : (tx.category?.name ?? String(localized: "未分类")))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                            .lineLimit(1)

                        let subParts = [
                            hasCustomNote ? tx.category?.name : nil,
                            tx.account?.name,
                            tx.isRefund ? String(localized: "退款") : nil
                        ].compactMap { $0 }
                        if !subParts.isEmpty {
                            Text(subParts.joined(separator: " · "))
                                .font(.system(size: 12))
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer()

                    Text(
                        tx.isRefund
                            ? "+¥\(tx.amountAsDecimal.formattedAsCurrency())"
                            : "-¥\(tx.amountAsDecimal.formattedAsCurrency())"
                    )
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(tx.isRefund ? Color.holoToolSuccess : Color.holoToolText)
                }
                .padding(.vertical, 11)
                .overlay(alignment: .bottom) { HoloHairlineDivider() }
            }
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    private func reload() {
        let repo = FinanceTagRepository.shared
        let fetched = repo.transactions(forTag: tagName, in: dateRange)
        transactions = fetched
        monthlyPoints = repo.monthlySeries(forTag: tagName, months: 6)

        let expenses = fetched.filter { $0.statisticsType == .expense }
        let net = max(0, expenses.reduce(Decimal(0)) { $0 + $1.statisticsAmount })
        let nonRefund = expenses.filter { !$0.isRefund }.count
        let refund = expenses.filter { $0.isRefund }.count
        cachedNetExpense = net
        cachedNonRefundCount = nonRefund
        cachedRefundCount = refund
        cachedAverageAmount = nonRefund > 0 ? net / Decimal(nonRefund) : 0

        let cal = Calendar.current
        var map: [Date: [Transaction]] = [:]
        for tx in fetched.renderable {
            let day = cal.startOfDay(for: tx.date)
            map[day, default: []].append(tx)
        }
        cachedDayGroups = map.keys.sorted(by: >).compactMap { day in
            guard let items = map[day], !items.isEmpty else { return nil }
            let dayNet = items
                .filter { $0.statisticsType == .expense }
                .reduce(Decimal(0)) { $0 + $1.statisticsAmount }
            return (dayKey: day, dayLabel: Self.dayFormatter.string(from: day), dayNet: dayNet, items: items)
        }
    }
}

// MARK: - 历史账单快速补标弹窗

struct FinanceTagBackfillSheet: View {
    let tagName: String
    var onApplied: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var keyword: String
    @State private var candidates: [Transaction] = []
    @State private var selectedIDs: Set<UUID> = []

    init(tagName: String, onApplied: (() -> Void)? = nil) {
        self.tagName = tagName
        self.onApplied = onApplied
        _keyword = State(initialValue: tagName)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("从历史账单补标")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Button("关闭") { dismiss() }
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            HoloHairlineDivider()

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolTextSecondary)
                TextField(String(localized: "输入名称或备注关键词"), text: $keyword)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.holoToolText)
                    .onSubmit { runSearch() }
                Button("搜索") { runSearch() }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.holoToolAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { HoloHairlineDivider() }

            if candidates.isEmpty {
                Spacer()
                Text("未找到匹配的历史账单")
                    .font(.custom("HoloNoteSerif-Regular", size: 15))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(candidates.renderable, id: \.id) { tx in
                            let isSelected = selectedIDs.contains(tx.id)
                            Button {
                                if isSelected { selectedIDs.remove(tx.id) }
                                else { selectedIDs.insert(tx.id) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 18))
                                        .foregroundStyle(isSelected ? Color.holoToolText : Color.holoToolBorder)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(tx.note ?? tx.category?.name ?? "")
                                            .font(.system(size: 14.5, weight: .medium))
                                            .foregroundStyle(Color.holoToolText)
                                            .lineLimit(1)
                                        Text(formatDate(tx.date))
                                            .font(.system(size: 12))
                                            .foregroundStyle(Color.holoToolTextSecondary)
                                    }
                                    Spacer()
                                    Text("¥\(tx.amountAsDecimal.formattedAsCurrency())")
                                        .font(.system(size: 14, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(Color.holoToolText)
                                }
                                .padding(.horizontal, 20)
                                .padding(.vertical, 11)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .overlay(alignment: .bottom) {
                                HoloHairlineDivider().padding(.leading, 20)
                            }
                        }
                    }
                }
            }

            HoloHairlineDivider()

            HStack {
                Button(selectedIDs.count == candidates.count && !candidates.isEmpty ? "取消全选" : "全选") {
                    if selectedIDs.count == candidates.count {
                        selectedIDs.removeAll()
                    } else {
                        selectedIDs = Set(candidates.map(\.id))
                    }
                }
                .font(.system(size: 14))
                .foregroundStyle(Color.holoToolTextSecondary)

                Spacer()

                Button(String(localized: "打上「\(tagName)」（\(selectedIDs.count)）")) {
                    let chosen = candidates.filter { selectedIDs.contains($0.id) }
                    let applied = FinanceTagRepository.shared.batchApplyTag(tagName, to: chosen)
                    if applied > 0 {
                        HoloToastCenter.shared.show(String(localized: "已补标 \(applied) 笔"), type: .success)
                    }
                    onApplied?()
                    dismiss()
                }
                .buttonStyle(.holoPrimary)
                .disabled(selectedIDs.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .onAppear { runSearch() }
    }

    private func runSearch() {
        let repo = FinanceTagRepository.shared
        if keyword.trimmingCharacters(in: .whitespacesAndNewlines) == tagName,
           let item = repo.tag(named: tagName) {
            candidates = repo.findHistoricalTransactions(for: item)
        } else {
            candidates = repo.findHistoricalTransactions(matching: keyword, excludingTag: tagName)
        }
        selectedIDs = Set(candidates.map(\.id))
    }

    private static let fullDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    private func formatDate(_ date: Date) -> String {
        Self.fullDateFormatter.string(from: date)
    }
}

#if os(macOS)
fileprivate extension View {
    /// 标签详情在 Mac 上按呈现方式二选一：被推入走纸本子页头，弹层根页保留原工具栏
    @ViewBuilder
    func financeTagDetailMacChrome<Pushed: View, SheetRoot: View>(
        isPushed: Bool,
        @ViewBuilder pushed: (Self) -> Pushed,
        @ViewBuilder sheetRoot: (Self) -> SheetRoot
    ) -> some View {
        if isPushed {
            pushed(self)
        } else {
            sheetRoot(self)
        }
    }
}
#endif
