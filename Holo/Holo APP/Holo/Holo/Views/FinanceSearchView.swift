//
//  FinanceSearchView.swift
//  Holo
//
//  全局搜索交易记录 — 全屏搜索页
//

import SwiftUI

/// 交易搜索结果行操作（2026-12-02）：账本页承接——跳当日切日历并高亮，记退款直接开退款录入。
/// 只传纯值（ID + 日期）：搜索页关闭动画期间不跨页传托管对象，账本页按 ID 重取。
enum FinanceSearchResultAction: Equatable {
    case edit(transactionID: UUID)
    case jumpToDay(transactionID: UUID, date: Date)
    case recordRefund(transactionID: UUID)
}

/// 交易搜索全屏视图
struct FinanceSearchView: View {

    // MARK: - Properties

    @Environment(\.dismiss) var dismiss

    private let repository = FinanceRepository.shared
    private let initialSearchText: String?
    private let exactTransactionIDs: [UUID]?
    /// 结果行动作回调；nil = 旧调用方（只编辑，无跳当日/记退款）
    var onAction: ((FinanceSearchResultAction) -> Void)? = nil

    // MARK: - State

    /// 搜索关键词
    @State private var searchText: String = ""

    /// 搜索结果
    @State private var searchResults: [Transaction] = []

    /// 是否正在搜索
    @State private var isSearching: Bool = false

    /// 搜索框自动聚焦
    @State private var isSearchFocused: Bool = false

    /// 最近搜索词（持久化存储，最多 5 条）
    @AppStorage("recentSearchKeywords") private var recentSearchData: String = ""

    /// 当前搜索任务（用于防抖取消）
    @State private var searchTask: Task<Void, Never>?

    /// 正在编辑的交易
    @State private var editingTransaction: Transaction?

    init(
        initialSearchText: String? = nil,
        exactTransactionIDs: [UUID]? = nil,
        onAction: ((FinanceSearchResultAction) -> Void)? = nil
    ) {
        self.initialSearchText = initialSearchText
        self.exactTransactionIDs = exactTransactionIDs
        self.onAction = onAction
    }

    // MARK: - Computed

    /// 解析最近搜索词
    private var recentSearchKeywords: [String] {
        guard !recentSearchData.isEmpty else { return [] }
        return recentSearchData.components(separatedBy: "|||")
    }

    private var isExactResultMode: Bool {
        exactTransactionIDs != nil
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(title: String(localized: "搜索"), style: .compact, onBack: { dismiss() })

            // 搜索栏
            searchBar

            // 内容区域
            ScrollView {
                if searchText.isEmpty {
                    recentSearchSection
                } else if isSearching {
                    searchingIndicator
                } else if searchResults.isEmpty {
                    emptyResultView
                } else {
                    searchResultList
                }
            }
            .frame(maxHeight: .infinity)
        }
        .background(Color.holoBackground)
        // 全屏页统一边缘右滑返回（fullScreenCover 体系）。
        // 旧 swipeBackToDismiss 的 NavigationStack 让位逻辑会递归扫整个窗口，
        // 首页常驻模块有推送内容时手势被误杀导致右滑失灵（2026-09-01 深度分析数据依据跳入此页复现）。
        .holoEdgeSwipeBack { dismiss() }
        .onAppear {
            if let exactTransactionIDs {
                searchText = initialSearchText ?? String(localized: "本次查询结果")
                isSearchFocused = false
                loadExactResults(transactionIDs: exactTransactionIDs)
            } else if let initialSearchText,
               searchText.isEmpty,
               !initialSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchText = initialSearchText
                isSearchFocused = false
                performSearch(keyword: initialSearchText)
            } else {
                isSearchFocused = true
            }
        }
        .onChange(of: searchText) { _, newValue in
            if !isExactResultMode {
                performDebouncedSearch(keyword: newValue)
            }
        }
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionSheet(editingTransaction: transaction) { _ in
                if let exactTransactionIDs {
                    loadExactResults(transactionIDs: exactTransactionIDs)
                } else {
                    // 编辑后重新搜索
                    performSearch(keyword: searchText)
                }
            }
        }
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        HStack(spacing: HoloSpacing.sm) {
            // 搜索输入框（精确结果模式=只读结果视图：灰化+锁定图标，明示不可编辑）
            HStack(spacing: 8) {
                Image(systemName: isExactResultMode ? "lock" : "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.holoTextSecondary)

                HoloIMESafeTextField(
                    placeholder: String(localized: "搜索名称、金额或分类..."),
                    text: $searchText,
                    isFocused: $isSearchFocused,
                    fontSize: 16,
                    textColor: .holoTextPrimary,
                    isDisabled: isExactResultMode,
                    returnKeyType: .search
                )

                HoloFieldClearButton(
                    isVisible: !searchText.isEmpty && !isExactResultMode,
                    iconSize: 16,
                    color: .holoTextSecondary
                ) {
                    searchText = ""
                    searchResults = []
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.holoToolInset)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
            .opacity(isExactResultMode ? 0.6 : 1)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.vertical, HoloSpacing.sm)
    }

    // MARK: - Recent Search

    private var recentSearchSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            if !recentSearchKeywords.isEmpty {
                HStack {
                    Text("最近搜索")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)

                    Spacer()

                    Button {
                        recentSearchData = ""
                    } label: {
                        Text("清除")
                            .font(.holoCaption)
                            .foregroundColor(.holoTextSecondary)
                    }
                }

                ForEach(recentSearchKeywords, id: \.self) { keyword in
                    Button {
                        searchText = keyword
                    } label: {
                        HStack(spacing: HoloSpacing.sm) {
                            Image(systemName: "clock")
                                .font(.system(size: 14))
                                .foregroundColor(.holoTextSecondary)

                            Text(keyword)
                                .font(.holoBody)
                                .foregroundColor(.holoTextPrimary)

                            Spacer()
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            } else {
                Text("按名称、金额或分类搜索交易")
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 72)
            }
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.top, HoloSpacing.lg)
    }

    // MARK: - Searching Indicator

    private var searchingIndicator: some View {
        VStack(spacing: HoloSpacing.md) {
            ProgressView()
                .tint(.holoPrimary)
            Text("搜索中...")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    // MARK: - Empty Result

    private var emptyResultView: some View {
        VStack(spacing: HoloSpacing.xs) {
            Text("未找到相关交易")
                .font(.holoBody)
                .foregroundColor(.holoTextSecondary)

            Text("试试名称、金额或分类关键词")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary.opacity(0.75))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 72)
    }

    // MARK: - Search Result List

    private var searchResultList: some View {
        let renderableResults = searchResults.renderable
        return VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("找到 \(renderableResults.count) 条结果")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.top, HoloSpacing.md)

            LazyVStack(spacing: 0) {
                ForEach(Array(renderableResults.enumerated()), id: \.element) { index, tx in
                    TransactionRowView(transaction: tx, showsDate: true, ledgerStyle: true) {
                        if onAction != nil {
                            perform(.jumpToDay(transactionID: tx.id, date: tx.date))
                        } else {
                            perform(.edit(transactionID: tx.id), editing: tx)
                        }
                    }
                    .contextMenu {
                        if let refundOrigin = FinanceRefundOriginState.resolve(for: tx) {
                            switch refundOrigin {
                            case .linked(let summary):
                                Section(header: Text("关联原消费 · \(FinanceRefundOriginSummary.dateText(summary.date))")) {
                                    if onAction != nil {
                                        Button {
                                            perform(.jumpToDay(transactionID: summary.transactionID, date: summary.date))
                                        } label: {
                                            Label("查看原消费（\(summary.name) · ¥\(summary.amount.formattedAsCurrency())）", systemImage: "arrow.right.circle")
                                        }
                                    } else {
                                        Button {} label: {
                                            Label("\(summary.name) · ¥\(summary.amount.formattedAsCurrency())", systemImage: "arrow.right.circle")
                                        }
                                        .disabled(true)
                                    }
                                }
                            case .deleted:
                                Section {
                                    Button {} label: {
                                        Label("原消费已删除", systemImage: "exclamationmark.circle")
                                    }
                                    .disabled(true)
                                }
                            }
                        }
                        Button {
                            perform(.edit(transactionID: tx.id), editing: tx)
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                        // 普通支出才可记退款（与账本长按菜单同口径）
                        if tx.transactionType == .expense && !tx.isInstallment && !tx.isRefund && !tx.isTransfer {
                            Button {
                                perform(.recordRefund(transactionID: tx.id))
                            } label: {
                                Label("记退款", systemImage: "arrow.uturn.backward")
                            }
                        }
                    }

                    if index < renderableResults.count - 1 {
                        HoloHairlineDivider()
                            .padding(.leading, 56)
                    }
                }
            }
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.bottom, HoloSpacing.lg)
        }
    }

    /// 结果行动作：从账本进入时轻点结果行直接跳当日并高亮；长按可原地编辑或记退款。
    /// 普通交易的编辑留在本页弹表单；跳当日、记退款、退款笔及转账编辑交由账本页承接。
    /// 只有需要账本页承接的动作才 dismiss——连续切换两个模态会丢第二个。
    private func perform(_ action: FinanceSearchResultAction, editing transaction: Transaction? = nil) {
        isSearchFocused = false
        if case .edit = action, let transaction,
           onAction == nil || (!transaction.isRefund && !transaction.isTransfer) {
            editingTransaction = transaction
            return
        }
        dismiss()
        onAction?(action)
    }

    // MARK: - Search Logic

    /// 防抖搜索：延迟 0.3 秒后执行
    private func performDebouncedSearch(keyword: String) {
        searchTask?.cancel()

        guard !keyword.trimmingCharacters(in: .whitespaces).isEmpty else {
            searchResults = []
            isSearching = false
            return
        }

        isSearching = true

        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000) // 0.3 秒

            guard !Task.isCancelled else { return }

            performSearch(keyword: keyword)
        }
    }

    /// 执行搜索
    private func performSearch(keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        Task {
            do {
                let results = try await repository.searchTransactions(keyword: trimmed)
                searchResults = results
                isSearching = false

                // 保存到最近搜索
                saveRecentKeyword(trimmed)
            } catch {
                searchResults = []
                isSearching = false
            }
        }
    }

    private func loadExactResults(transactionIDs: [UUID]) {
        searchTask?.cancel()
        isSearching = false
        searchResults = repository.findTransactions(by: transactionIDs)
    }

    /// 保存最近搜索词（最多 5 条，去重）
    private func saveRecentKeyword(_ keyword: String) {
        var keywords = recentSearchKeywords.filter { $0 != keyword }
        keywords.insert(keyword, at: 0)
        if keywords.count > 5 {
            keywords = Array(keywords.prefix(5))
        }
        recentSearchData = keywords.joined(separator: "|||")
    }
}

// MARK: - Preview

#Preview {
    FinanceSearchView()
}
