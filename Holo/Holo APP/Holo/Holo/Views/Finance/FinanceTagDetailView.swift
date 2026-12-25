//
//  FinanceTagDetailView.swift
//  Holo
//
//  财务标签详情页：轻量复盘视图（净支出、笔数、均单、月度趋势、关联流水、历史补标）
//  从统计页「标签」页签推入（2026-12-19 原型 ⑤）：时间范围与筛选范围跟着统计页走，
//  自绘顶栏（返回 + 编辑）；「没有标对象 / 没有带标签」的明细只列账单，不出净支出与月度柱图
//  （「标签与对象」管理页点行直接进编辑页，不再进本页看统计）
//

import SwiftUI

struct FinanceTagDetailView: View {
    let initialTagName: String
    /// 本页展示的目标：某个对象 / 标签的账，或「没有标」的那批账
    private let target: FinanceTagDetailTarget
    /// 跟随统计页的时间范围与筛选范围
    private let statistics: StatisticsContext

    /// 从统计页推入时跟随的上下文
    struct StatisticsContext {
        /// 统计页当前时间范围（上界排他，与 FinanceAnalysisState.currentDateRange 一致）
        let dateRange: ClosedRange<Date>
        /// 统计页顶栏时间胶囊的文案：明细页原样显示，表明范围跟着统计页走
        let rangeLabel: String
        let scope: StatisticsScope
        let onBack: () -> Void
    }

    @State private var tagName: String
    @State private var transactions: [Transaction] = []
    @State private var monthlyPoints: [FinanceTagMonthPoint] = []
    @State private var cachedNetExpense: Decimal = 0
    @State private var cachedNonRefundCount: Int = 0
    @State private var cachedRefundCount: Int = 0
    @State private var cachedAverageAmount: Decimal = 0
    @State private var cachedDayGroups: [(dayKey: Date, dayLabel: String, dayNet: Decimal, items: [Transaction])] = []
    @State private var showBackfillSheet = false
    @State private var showEditSheet = false
    /// 取数闸门：时间范围 / 筛选连续变化时只允许最后一次选择落页
    @State private var loadGate = FinanceAnalysisLoadGate()
    @Environment(\.holoContentWidth) private var holoContentWidth

    /// 窄屏 iPhone 上财务模块的底部页签栏浮在导航栈之上，会盖住推入页的底部，
    /// 滚到底时最后一行要能完整露出；宽屏时页签栏上移到顶部、Mac 并入顶栏，不用让
    private var bottomBarInset: CGFloat {
        #if os(macOS)
        return 0
        #else
        return HoloAdaptiveLayout.isExpandedWidth(holoContentWidth) ? 0 : HoloModuleTabBarMetrics.height
        #endif
    }

    /// 统计页「标签」页签推入
    init(target: FinanceTagDetailTarget, statistics: StatisticsContext) {
        self.initialTagName = target.title
        self.target = target
        self.statistics = statistics
        _tagName = State(initialValue: target.title)
    }

    /// 当前目标：标签在明细里被改名后跟着新名字走
    private var currentTarget: FinanceTagDetailTarget {
        target.isUntagged ? target : .tag(tagName)
    }

    private var isUntagged: Bool { target.isUntagged }

    var body: some View {
        VStack(spacing: 0) {
            pushedHeader(onBack: statistics.onBack)
            rangePill(label: statistics.rangeLabel)
            content
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .onAppear { reload() }
        .onChange(of: statistics.dateRange) { _, _ in reload() }
        .onChange(of: statistics.scope) { _, _ in reload() }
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

    /// 滚动内容；「没有标」的明细用一句提示顶替净支出与月度柱图
    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isUntagged {
                    untaggedTip
                } else {
                    heroSection

                    if monthlyPoints.contains(where: { $0.amount > 0 }) {
                        monthlyBars
                    }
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
            .padding(.bottom, 32 + bottomBarInset)
        }
    }

    /// 统计页模式的顶栏：‹ 返回 + 居中标题 + 右上「编辑」。
    /// 「没有标」的明细没有可编辑的标签，右侧留空占位保持标题居中
    private func pushedHeader(onBack: @escaping () -> Void) -> some View {
        let showsEdit = !isUntagged && FinanceTagRepository.shared.tag(named: tagName) != nil
        return ZStack {
            Text(tagName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.holoToolText)
                .lineLimit(1)
                .padding(.horizontal, 72)
            HStack {
                Button(action: onBack) {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .medium))
                        Text("返回")
                            .font(.system(size: 14))
                    }
                    .foregroundStyle(Color.holoToolAction)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("analysis.tagDetail.back")

                Spacer()

                if showsEdit {
                    Button {
                        showEditSheet = true
                    } label: {
                        Text("编辑")
                            .font(.system(size: 15))
                            .foregroundStyle(Color.holoToolText)
                            .padding(.horizontal, 4)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("analysis.tagDetail.edit")
                } else {
                    Color.clear.frame(width: 30, height: 30)
                }
            }
            .frame(height: 40)
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    /// 范围胶囊：只读，与统计页顶栏的时间胶囊同一文案
    private func rangePill(label: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.holoToolText)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(Color.holoToolSurface)
                .overlay(Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.5))
        )
        .padding(.top, 6)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
    }

    /// 「没有标」明细的顶部提示：粗体点明这批账缺什么，后半句告诉用户怎么补
    private var untaggedTip: some View {
        let key: LocalizedStringKey = target == .noObject
            ? "这些账**没有标对象**。打开任意一笔，在标签里选一下，这里就会相应减少。"
            : "这些账**没有带任何标签**。打开任意一笔，在标签里选一下，这里就会相应减少。"
        return Text(key)
            .font(.system(size: 13))
            .lineSpacing(5)
            .foregroundStyle(Color.holoToolTextSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.holoToolInset)
            )
            .padding(.top, 12)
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

    /// 列表标题：「没有标」的明细只叫「账单」，也没有「从历史补标」可点
    private var listHeader: some View {
        HStack {
            Text(isUntagged ? String(localized: "账单") : String(localized: "关联账单"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.holoToolTextSecondary)
            Spacer()
            if !isUntagged {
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

    /// 按统计口径取数，跟随统计页的时间范围与筛选范围
    private func reload() {
        let generation = loadGate.begin()
        let (start, end) = (statistics.dateRange.lowerBound, statistics.dateRange.upperBound)
        let scope = statistics.scope
        let target = currentTarget
        Task {
            let repository = FinanceTagRepository.shared
            let fetched = await repository.statisticsDetailTransactions(for: target, from: start, to: end, scope: scope)
            let points = target.isUntagged
                ? []
                : await repository.statisticsMonthlySeries(
                    forTag: tagName, anchor: Self.barAnchor(for: statistics.dateRange), scope: scope
                )
            // 范围 / 筛选可能在等待期间又变了；只允许最后一次取数落页
            guard loadGate.accepts(generation) else { return }
            transactions = fetched
            monthlyPoints = points
            applyDerived(from: fetched)
        }
    }

    /// 月度柱图的「当前月」：范围含今天取今天；历史周期取范围里的最后一个月，未来周期取第一个月
    static func barAnchor(for range: ClosedRange<Date>) -> Date {
        min(max(Date(), range.lowerBound), range.upperBound.addingTimeInterval(-1))
    }

    /// 由取回的交易刷新净支出 / 笔数 / 均单与按日分组
    private func applyDerived(from fetched: [Transaction]) {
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
