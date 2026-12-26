//
//  FinanceView.swift
//  Holo
//
//  记账功能首页 - 包含底部导航栏（账本/统计/固定支出/设置）
//  从首页 fullScreenCover 进入，顶部有返回按钮
//

import SwiftUI
import Combine
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Finance Tab 枚举

/// 财务模块底部 Tab 枚举
/// 顺序：账户 → 账本（默认落地）→ 固定支出 → 统计 → 设置
/// 顺序规则（2026-12-04 东林拍板，全模块统一）：日常功能在左 → 数据分析在右 → 设置最右
/// 纯 UI 枚举（未持久化）：rawValue 用英文标识，中文文案走 displayName
enum FinanceTab: String, CaseIterable {
    case accounts
    case ledger
    case spending
    case analysis
    case settings

    /// Tab 显示名（进词表）
    var displayName: String {
        switch self {
        case .accounts: return String(localized: "账户")
        case .ledger: return String(localized: "账本")
        case .analysis: return String(localized: "统计")
        case .spending: return String(localized: "固定支出")
        case .settings: return String(localized: "设置")
        }
    }

    /// 对应的 SF Symbol 图标名
    var icon: String {
        switch self {
        case .accounts: return "creditcard.fill"
        case .ledger: return "wallet.pass.fill"
        case .analysis: return "chart.pie.fill"
        case .spending: return "repeat"
        case .settings: return "gearshape.fill"
        }
    }
}

// MARK: - FinanceView

/// 记账功能首页视图（容器）
/// 管理五个子 Tab：账户、账本、统计分析、固定支出、设置
/// 支持从左边缘向右滑动返回首页
struct FinanceView: View {

    // MARK: - Properties

    @Environment(\.dismiss) var dismiss
    /// ZStack 平级常驻模式下的关闭动作（由 HomeView 注入）。
    /// 未注入时（旧 sheet/cover 场景）fallback 到 @Environment(\.dismiss)。
    @Environment(\.holoDismiss) private var holoDismiss
    /// 当前窗口宽度（v2 断点判断用）
    @Environment(\.holoContentWidth) private var holoContentWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// expanded 宽度（≥1024pt）：内部 Tab 上移顶部，底部导航栏退役
    private var isExpandedWidth: Bool {
        HoloAdaptiveLayout.isExpandedWidth(holoContentWidth)
    }
    /// 统一关闭入口：优先 holoDismiss，否则 dismiss。
    private var close: () -> Void { holoDismiss ?? { dismiss() } }
    @State private var selectedTab: FinanceTab
    /// 顶部切换条选中胶囊的滑动命名空间
    @Namespace private var financeTabNamespace
    @State private var showAddTransaction: Bool = false
    @State private var showAddAccount: Bool = false
    /// Cmd+F 触发计数：切到账本 Tab 并转发给 FinanceLedgerView 打开搜索
    @State private var searchTrigger: Int = 0
    @State private var deepLinkedTransaction: Transaction?
    /// 结转回执通知 Deep Link → 预算详情页
    @State private var showBudgetDetail = false
    /// 信用卡还款提醒 Deep Link 落点：该卡详情页（sheet 弹出）
    @State private var deepLinkedAccount: Account?
    @State private var analysisDeepLink: FinanceAnalysisDeepLink?
    @State private var evidenceReviewDeepLink: FinanceEvidenceReviewDeepLink?
    /// HomeView ZStack 常驻下的活性标记（2026-11-10）：隐藏时不消费全局深链，
    /// 由 HomeView 统一路由；旧调用缺省 true 保持行为兼容
    private let isScreenActive: Bool
    @ObservedObject private var deepLinkState = DeepLinkState.shared

    /// 日历状态提升到此层级，避免切换 Tab 时被销毁
    @StateObject private var calendarState = CalendarState()
    /// 统计状态由模块根视图持有，切换 Tab 或跨模块返回时保留时间范围与下钻现场。
    @StateObject private var analysisState = FinanceAnalysisState()
    @State private var selectedAnalysisTab: AnalysisTab = .overview

    init(
        initialAnalysisDeepLink: FinanceAnalysisDeepLink? = nil,
        initialEvidenceReviewDeepLink: FinanceEvidenceReviewDeepLink? = nil,
        isScreenActive: Bool = true
    ) {
        _selectedTab = State(initialValue: initialAnalysisDeepLink == nil ? .ledger : .analysis)
        _analysisDeepLink = State(initialValue: initialAnalysisDeepLink)
        _evidenceReviewDeepLink = State(initialValue: initialEvidenceReviewDeepLink)
        self.isScreenActive = isScreenActive
    }

    // MARK: - Body

    @ViewBuilder
    private var financeTabBody: some View {
        switch selectedTab {
        case .accounts:
            AccountListView(
                onBack: { close() },
                externalAddRequest: $showAddAccount
            )
        case .analysis:
            FinanceAnalysisView(
                state: analysisState,
                selectedTab: $selectedAnalysisTab,
                onBack: { close() },
                externalDeepLink: $analysisDeepLink
            )
            // 统计页的推入页（分类明细 / 分类下钻 / 标签明细）各自带右滑返回：
            // 推入页在场时模块级手势整层让位，否则左缘触摸被外层截留，
            // 右滑会越过推入页直接关掉整个财务模块
            .swipeBackToDismiss(isEnabled: !analysisState.hasPushedPage, isResidentScreenRoot: true) { close() }
        case .ledger:
            FinanceLedgerView(
                calendarState: calendarState,
                onBack: { close() },
                showAddTransaction: $showAddTransaction,
                searchTrigger: searchTrigger
            )
            .swipeBackToDismiss(isResidentScreenRoot: true) { close() }
        case .spending:
            SpendingProjectsView(onBack: { close() })
        case .settings:
            FinanceSettingsView(onBack: { close() })
        }
    }

    var body: some View {
        ZStack {
            Color.holoToolBackground.ignoresSafeArea()

            // 内容锁宽：子页滚动内容的理想宽度（图表图例 fixedSize 长行等）会经
            // ScrollView 上泄参与 ZStack 取最大，把整个模块撑到比屏幕宽
            // （2026-09-08 实测统计分析页 429pt，右缘金额与底部 tab 全被裁），
            // 必须锁到实际列宽——与长廊双 tab 的撑宽同一病灶同款修法。
            GeometryReader { geo in
                Group {
                    if let evidenceReviewDeepLink {
                        FinanceEvidenceReviewView(
                            link: evidenceReviewDeepLink,
                            onBack: { close() },
                            onBackToAI: {
                                // ZStack 常驻：navigate 触发 HomeView 切换 activeScreen 到 .ai，
                                // FinanceView 自动隐藏。但复核页状态必须一并退出（2026-11-10
                                // 东林实报循环卡死：只切屏不清状态，下次进财务又弹数据依据，
                                // 「回到AI→进财务」死循环）——「回到AI」语义=用完离开。
                                self.evidenceReviewDeepLink = nil
                                DeepLinkState.shared.navigate(to: .ai(voiceInput: false))
                            },
                            onOpenAnalysis: { link in
                                selectedTab = .analysis
                                analysisDeepLink = link
                                self.evidenceReviewDeepLink = nil
                            }
                        )
                        .swipeBackToDismiss(isResidentScreenRoot: true) { close() }
                    } else {
                        #if os(macOS)
                        HoloMacWorkspaceHeaderContainer(
                            leading: {
                                HoloMacHeaderUnderlineTabs(
                                    items: FinanceTab.allCases.map { ($0, $0.displayName) },
                                    selection: $selectedTab,
                                    accessibilityIdPrefix: "finance.viewPicker"
                                )
                            },
                            fallbackTrailing: { EmptyView() }
                        ) {
                            financeTabBody
                        }
                        #else
                        // 宽屏：顶部页签条是布局里的一块，而不是盖在内容上的 safeAreaInset。
                        // 页签条做 inset 时，自带导航栈的页签（账户 / 固定支出 / 设置）根页面拿不到这条
                        // 顶部避让，页头被压到页签条底下（2026-12-22 iPad 11 寸横屏实测，页头行落在
                        // 32–84pt、页签条占 32–67pt）：标题与返回钮被盖住，右上「添加」只露出半个。
                        VStack(spacing: 0) {
                            if isExpandedWidth, evidenceReviewDeepLink == nil {
                                financeTopTabBar
                            }
                            financeTabBody
                        }
                        #endif
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .task {
            FinanceRepository.shared.setup()
        }
        // Cmd+F：切到账本 Tab（FinanceLedgerView 是 switch 销毁式，须先建活）再转发触发；
        // macOS 下同步消费 Cmd+N / 侧边栏「记一笔」
        .onReceive(HoloShortcutBus.shared.$lastEvent.dropFirst()) { event in
            guard let event else { return }
            switch event.action {
            case .searchInCurrentModule:
                selectedTab = .ledger
                searchTrigger += 1
            #if os(macOS)
            case .newItemAtCurrentModule:
                showAddTransaction = true
            #endif
            default:
                break
            }
        }
        // v2：expanded 宽度 Tab 上移顶部（胶囊切换条），iPhone/窄屏保持吸底导航栏
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isExpandedWidth, evidenceReviewDeepLink == nil {
                financeTabBarOnly
                    // 底部导航最多到 xxxLarge（系统 TabBar 同口径），否则「固定支出」被截成「固…」
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // 「记一笔」只在账本/账户两个页有语义；统计/固定支出/设置页
            // 各有自己的新增入口，且设置页内容会延伸到 FAB 区域造成遮挡。
            // macOS：记一笔走侧边栏底部按钮与 ⌘N，添加账户走账户页自己的入口，
            // 不在内容区再悬一个加号
            #if !os(macOS)
            if evidenceReviewDeepLink == nil,
               selectedTab == .ledger || selectedTab == .accounts {
                addTransactionFAB
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.86).combined(with: .opacity))
            }
            #endif
        }
        .animation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion), value: selectedTab)
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        #else
        .sheet(isPresented: $showAddTransaction) {
            // 账本页正在看哪天就预填哪天（选中昨天即记昨天）；
            // 账户页无日期语境，保持默认今天，避免把残留选中日带进新账
            AddTransactionSheet(
                editingTransaction: nil,
                presetDate: selectedTab == .ledger ? calendarState.selectedDate : nil
            ) { _ in
                NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
            }
            // 通宵冲刺 D8 起点：高频表单弹层宽度政策（iPad 定宽 560 居中；iPhone 全宽不变）
            .holoSheetWidth(.form)
        }
        .sheet(item: $deepLinkedTransaction) { transaction in
            // 退款笔深链走退款编辑层（类型/分类不属于退款语义，不进通用表单）
            if transaction.isRefund,
               let originalId = transaction.refundOfTransactionId,
               let original = FinanceRepository.shared.findTransaction(by: originalId) {
                RefundEntrySheet(original: original, editingRefund: transaction)
            } else if transaction.isRefund {
                // 原交易已删（悬空）：给一个原交易=自身的占位编辑层，至少能改金额日期
                RefundEntrySheet(original: transaction, editingRefund: transaction)
            } else {
                AddTransactionSheet(editingTransaction: transaction) { _ in
                    NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                }
                .holoSheetWidth(.form)
            }
        }
        // 结转回执通知 Deep Link 落点：预算详情页（额度构成主舞台）
        .sheet(isPresented: $showBudgetDetail) {
            BudgetDetailView(anchoredAccountId: nil)
        }
        // 信用卡还款提醒 Deep Link 落点：该卡详情页
        .sheet(item: $deepLinkedAccount) { account in
            NavigationStack {
                AccountDetailView(account: account)
            }
        }
        #endif
        .onAppear {
            handleDeepLink(deepLinkState.pendingTarget)
        }
        .onChange(of: deepLinkState.pendingTarget) { _, target in
            handleDeepLink(target)
        }
    }

    #if os(macOS)
    private enum MacFinanceRootSheet: Identifiable {
        case addTransaction
        case deepLinkedTransaction(Transaction)
        case budgetDetail
        case deepLinkedAccount(Account)

        var id: String {
            switch self {
            case .addTransaction: return "addTransaction"
            case .deepLinkedTransaction(let tx): return "tx-\(tx.id.uuidString)"
            case .budgetDetail: return "budgetDetail"
            case .deepLinkedAccount(let acc): return "acc-\(acc.id.uuidString)"
            }
        }
    }

    private var macUnifiedSheetBinding: Binding<MacFinanceRootSheet?> {
        Binding(
            get: {
                if showAddTransaction { return .addTransaction }
                if let tx = deepLinkedTransaction { return .deepLinkedTransaction(tx) }
                if showBudgetDetail { return .budgetDetail }
                if let acc = deepLinkedAccount { return .deepLinkedAccount(acc) }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showAddTransaction { showAddTransaction = false; return }
                if deepLinkedTransaction != nil { deepLinkedTransaction = nil; return }
                if showBudgetDetail { showBudgetDetail = false; return }
                if deepLinkedAccount != nil { deepLinkedAccount = nil; return }
            }
        )
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacFinanceRootSheet) -> some View {
        switch sheet {
        case .addTransaction:
            AddTransactionSheet(
                editingTransaction: nil,
                presetDate: selectedTab == .ledger ? calendarState.selectedDate : nil
            ) { _ in
                NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
            }
            .holoMacSheetContainer(minWidth: 500, idealWidth: 560, minHeight: 540, idealHeight: 640)
        case .deepLinkedTransaction(let transaction):
            Group {
                if transaction.isRefund,
                   let originalId = transaction.refundOfTransactionId,
                   let original = FinanceRepository.shared.findTransaction(by: originalId) {
                    RefundEntrySheet(original: original, editingRefund: transaction)
                } else if transaction.isRefund {
                    RefundEntrySheet(original: transaction, editingRefund: transaction)
                } else {
                    AddTransactionSheet(editingTransaction: transaction) { _ in
                        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                    }
                }
            }
            .holoMacSheetContainer(minWidth: 500, idealWidth: 560, minHeight: 540, idealHeight: 640)
        case .budgetDetail:
            BudgetDetailView(anchoredAccountId: nil)
                .holoMacSheetContainer(minWidth: 540, idealWidth: 620, minHeight: 520, idealHeight: 620)
        case .deepLinkedAccount(let account):
            NavigationStack {
                AccountDetailView(account: account)
            }
            .holoMacSheetContainer(minWidth: 580, idealWidth: 660, minHeight: 540, idealHeight: 640)
        }
    }
    #endif

    private func handleDeepLink(_ target: DeepLinkTarget?) {
        // 竞态根治（2026-11-10 东林实报「点核对点不进去、进财务即弹数据依据循环」）：
        // 财务页在 HomeView 的 ZStack 里常驻——隐藏时也收得到 pendingTarget 变更，
        // 会抢先消费「点按核对」类跳转（只存状态不切屏），用户看到「没反应」，
        // 状态却已埋下，之后每次进财务都先弹复核页。隐藏时一律不消费，
        // 交给 HomeView 统一路由（切屏 + 经 initial 参数传入）。
        guard isScreenActive else { return }
        switch target {
        case .budgetDetail:
            selectedTab = .ledger
            showBudgetDetail = true
            deepLinkState.pendingTarget = nil
        case .accountDetail(let accountId):
            // 还款提醒点开：账户可能已被删除，不存在时明确提示不开空页
            selectedTab = .ledger
            if let account = FinanceRepository.shared.findAccount(by: accountId) {
                deepLinkedAccount = account
            } else {
                HoloToastCenter.shared.show(String(localized: "该账户已被删除"), type: .info)
            }
            deepLinkState.pendingTarget = nil
        case .transactionDetail(let transactionId):
            selectedTab = .ledger
            if let transaction = FinanceRepository.shared.findTransaction(by: transactionId) {
                deepLinkedTransaction = transaction
            } else {
                HoloToastCenter.shared.show(String(localized: "该交易已被清除"), type: .info)
            }
            deepLinkState.pendingTarget = nil
        case .financeAnalysis(let link):
            evidenceReviewDeepLink = nil
            selectedTab = .analysis
            analysisDeepLink = link
            deepLinkState.pendingTarget = nil
        case .financeEvidenceReview(let link):
            evidenceReviewDeepLink = link
            deepLinkState.pendingTarget = nil
        default:
            return
        }
    }
    
    // MARK: - 底部 Tab 栏（fixed bottom-0 left-0 w-full，无浮动圆角）

    /// 底部导航栏：吸底全宽，5 个平等 Tab（账户/账本/统计/固定支出/设置）
    /// 骨架层（ContentView）已限宽 720：iPad 上整条栏跟随内容列宽，iPhone 撑满
    private var financeTabBarOnly: some View {
        HoloModuleTabBar(
            items: FinanceTab.allCases.map {
                HoloModuleTabItem(id: $0, icon: $0.icon, title: $0.displayName,
                                  accessibilityId: "finance.bottomTab.\($0.rawValue)")
            },
            selection: $selectedTab,
            reduceMotion: reduceMotion
        )
    }

    /// 悬浮新增按钮：账本页=记一笔；账户页=添加账户（此前账户页的 FAB 也弹记一笔，
    /// 「添加账户」却藏在导航栏小「+」里，2026-10-21 拍板按页签分语义）
    private var addTransactionFAB: some View {
        HoloModuleFAB(
            accessibilityId: selectedTab == .accounts ? "finance.fab.addAccount" : "finance.fab.addTransaction",
            accessibilityLabel: selectedTab == .accounts ? "添加账户" : "记一笔"
        ) {
            if selectedTab == .accounts {
                showAddAccount = true
            } else {
                showAddTransaction = true
            }
        }
        .padding(.trailing, 20)
        // 吸底 Tab 栏在位时抬高避开（88pt）；顶部切换条形态（v2 expanded）贴底即可
        .padding(.bottom, isExpandedWidth ? 24 : 104)
    }

    /// v3 纸本顶部下划线切换条（一页一橙：暖墨选中下划线 + 底部发丝线 + 竖屏抽屉态左侧安全避让）
    @Environment(\.holoWindowWidth) private var financeWindowWidth

    private var financeTopTabBar: some View {
        let needsDrawerInset = !HoloLayoutPolicy.prefersPersistentSidebar(windowWidth: financeWindowWidth ?? 1194)
        return VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 20) {
                    ForEach(FinanceTab.allCases, id: \.self) { tab in
                        let isSelected = selectedTab == tab
                        Button {
                            withAnimation(HoloAnimation.resolved(HoloAnimation.snappy, reduceMotion: reduceMotion)) {
                                selectedTab = tab
                            }
                        } label: {
                            VStack(spacing: 6) {
                                HStack(spacing: 5) {
                                    Image(systemName: tab.icon)
                                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                    Text(tab.displayName)
                                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)

                                ZStack {
                                    Color.clear.frame(height: 2)
                                    if isSelected {
                                        Capsule()
                                            .fill(Color.holoToolText)
                                            .frame(height: 2)
                                            .matchedGeometryEffect(id: "financeTopTabUnderline", in: financeTabNamespace)
                                    }
                                }
                            }
                            .padding(.top, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(HoloPressStyle())
                        .holoHover()
                    }
                }
                .padding(.leading, needsDrawerInset ? 60 : HoloSpacing.lg)
                .padding(.trailing, HoloSpacing.lg)
            }
            HoloHairlineDivider()
        }
        .background(Color.holoToolBackground)
    }
}

// MARK: - 圆角辅助（仅指定部分角）
