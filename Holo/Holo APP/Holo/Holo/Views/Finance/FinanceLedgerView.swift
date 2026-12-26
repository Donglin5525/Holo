//
//  FinanceLedgerView.swift
//  Holo
//
//  财务账本视图
//

import SwiftUI
import Combine
import os.log

struct FinanceLedgerView: View {
    @Environment(\.holoMotionSurfaceIsActive) private var parentMotionSurfaceActive

    private let logger = Logger(subsystem: "com.holo.app", category: "FinanceLedgerView")

    // MARK: - Properties

    /// 日历状态（由父视图持有，切换 Tab 时不丢失）
    @ObservedObject var calendarState: CalendarState

    let onBack: () -> Void
    @Binding var showAddTransaction: Bool
    /// Cmd+F 触发计数（FinanceView 转发）：变化即打开账本搜索
    var searchTrigger: Int = 0
    
    /// 正在编辑的交易
    @State private var editingTransaction: Transaction? = nil
    /// 查看中的转账详情目标
    @State private var viewingTransferTarget: AccountTransferDetailTarget? = nil
    /// 原地语音改写锁定的交易 ID
    @State private var voiceActionTransactionID: UUID? = nil

    private struct IdentifiableTransactionID: Identifiable {
        let id: UUID
    }
    
    /// 待删除的交易（滑动删除确认用）
    @State private var transactionToDelete: Transaction? = nil

    /// 是否显示普通交易删除确认卡
    @State private var showDeleteTransactionConfirm: Bool = false

    /// 是否显示分期删除选项
    @State private var showInstallmentDeleteOptions: Bool = false

    /// 正在复制的交易（nil 表示未在复制）
    @State private var copyingTransaction: Transaction? = nil

    /// 复制目标日期
    @State private var copyTargetDate: Date = Date()

    /// 记退款的目标原交易（长按菜单 / iPad 详情面板发起）
    @State private var refundTarget: Transaction? = nil

    /// 正在编辑的退款笔（点退款行直接进退款编辑层）
    @State private var refundEditing: Transaction? = nil

    /// 详情面板退款属性行点击：先列名下退款笔，选一笔去编辑
    @State private var refundListTarget: Transaction? = nil

    /// 长按日期快速记账：弹出 Sheet 时使用的预设日期
    @State private var quickAddDate: Date? = nil

    /// 是否显示搜索页
    @State private var showSearch: Bool = false
    /// 预算总览卡点击 → 预算详情页（2026-09-27 方案一期入口）
    @State private var showBudgetDetail: Bool = false

    // --- 图片自动记账（顶栏直达，2026-10-06 东林反馈「放出来」） ---
    /// 有待复核直达复核列表
    @State private var showReceiptReviewList: Bool = false
    /// 无待复核进图片记账页（最近结果 / 快捷指令设置）
    @State private var showReceiptBookingEntry: Bool = false
    /// 待复核数量：顶栏按钮角标，不进设置页也能看见「有账等你确认」
    @State private var receiptDraftCount: Int = 0
    /// 一期 M3：当日各交易预取的购物小账件数（普通单笔不在字典内，零显示）
    @State private var dayLineItemCounts: [UUID: Int] = [:]
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// iPad 双栏（方案 2A）：宽屏左账本 + 右详情面板；记录在右栏核对与处理，
    /// 账本侧的日期、筛选、滚动位置在切换记录时保持不动。
    @Environment(\.holoContentWidth) private var ledgerContentWidth
    private var isWideLayout: Bool {
        HoloLayoutPolicy.isSplitReady(contentWidth: ledgerContentWidth)
    }
    @State private var selectedTransactionId: UUID? = nil
    #if os(macOS)
    @FocusState private var isLedgerListFocused: Bool
    #endif

    /// 首屏内容是否已就绪（预算 + 日历数据全部加载完成后，内容区一次性淡入，
    /// 避免入场转场期间各区域随 @Published 逐次更新而分批弹入）
    @State private var isInitialContentReady = false

    /// 预算数据（首页卡片）
    @State private var globalBudgetSummary: GlobalBudgetSummary?
    @State private var categoryWarnings: [CategoryBudgetWarning] = []

    init(
        calendarState: CalendarState,
        onBack: @escaping () -> Void,
        showAddTransaction: Binding<Bool>,
        searchTrigger: Int = 0
    ) {
        self.calendarState = calendarState
        self.onBack = onBack
        self._showAddTransaction = showAddTransaction
        self.searchTrigger = searchTrigger
        // 预算与日历数据统一在 .task 中备齐后随 isInitialContentReady 原子揭示，
        // 避免在 init() 阶段同步执行两次 Core Data 预算聚合阻塞首帧进场动画。
    }

    /// 操作完成提示
    @State private var operationMessage: OperationMessage?

    // --- 日期滑动切换：状态在 DaySwipeContainer 内（隔离每帧重算） ---
    /// 实时手势状态（引用类型）：账单行点击回调执行时同步读取，
    /// 不依赖 SwiftUI 重渲染——快速轻扫时 allowsHitTesting 的重绘滞后一帧
    @State private var daySwipeState = DaySwipeGestureState()

    // --- 月历展开：连续高度控制 ---

    /// 已展开高度（0 = 收起，maxCalendarHeight = 完全展开）
    @State private var calendarRevealHeight: CGFloat = 0

    /// 拖拽过程中的增量位移
    @State private var dragTranslation: CGFloat = 0

    /// 下拉月历金额放法（与 ExpandedCalendarView 同一 key；「全部」模式行高更大）

    /// 月历完全展开高度：按当月网格行数 + 当前模式行高动态算（含月历头一行）。
    /// 写死会把 6 行月的最后一两行永久裁掉且无处可滚（11-05 挑刺专项A「只露一周」的根因）。
    private var maxCalendarHeight: CGFloat {
        let rows = CalendarGridGenerator.generateGrid(for: calendarState.currentMonth).count / 7
        return LedgerCalendarLayout.contentHeight(rows: rows)
    }
    
    /// 实时生效高度 = 已锁定 + 拖拽增量，限制在 [0, max]，取整避免亚像素抖动
    private var effectiveCalendarHeight: CGFloat {
        let h = min(max(calendarRevealHeight + dragTranslation, 0), maxCalendarHeight)
        return round(h)
    }

    /// 展开比例 0~1
    private var revealProgress: CGFloat {
        effectiveCalendarHeight / maxCalendarHeight
    }

    /// 周条固定高度：上距 4 + 星期行 13 + 间距 4 + 格子 54 + 底距 2 ≈ 77，留 3pt 余量
    private let weekViewHeight: CGFloat = 80

    /// 日历区域总高度（唯一驱动外层布局的值）：周条 → 完全展开线性过渡
    private var calendarAreaHeight: CGFloat {
        weekViewHeight + (maxCalendarHeight - weekViewHeight) * revealProgress
    }
    
    // MARK: - Body

    var body: some View {
        // 宽屏：左账本 + 右详情（方案 2A 财务工作台）；窄屏/iPhone 单列语义不变
        HoloListDetailSplit {
            ledgerColumn
        } detail: {
            FinanceTransactionDetailPane(
                transaction: selectedTransaction,
                daySummary: daySummaryForPane,
                monthAnchor: calendarState.currentMonth,
                monthExpense: calendarState.currentMonthExpense,
                monthIncome: calendarState.currentMonthIncome,
                monthBudget: globalBudgetSummary?.totalBudgetAmount,
                onEdit: {
                    if let tx = selectedTransaction {
                        // 退款笔不走通用编辑表单（类型/分类不属于退款语义），弹退款编辑层
                        if tx.isRefund {
                            refundEditing = tx
                        } else {
                            editingTransaction = tx
                        }
                    }
                },
                onCopy: {
                    if let tx = selectedTransaction {
                        copyingTransaction = tx
                        copyTargetDate = tx.date
                    }
                },
                onDelete: {
                    if let tx = selectedTransaction {
                        transactionToDelete = tx
                        if tx.isInstallment {
                            showInstallmentDeleteOptions = true
                        } else {
                            showDeleteTransactionConfirm = true
                        }
                    }
                },
                onRecordRefund: {
                    if let tx = selectedTransaction { refundTarget = tx }
                },
                onEditRefunds: {
                    if let tx = selectedTransaction { refundListTarget = tx }
                },
                onShowRefundOrigin: { originalID, originalDate in
                    calendarState.locate(transactionID: originalID, on: originalDate)
                    selectedTransactionId = originalID
                },
                onQuickAdd: {
                    showAddTransaction = true
                },
                onTransactionUpdated: {
                    calendarState.refreshAfterDataChange()
                    showOperationMessage(String(localized: "已保存"), isError: false)
                }
            )
        }
        .background(Color.holoToolBackground)
        .sheet(item: Binding(
            get: { voiceActionTransactionID.map(IdentifiableTransactionID.init) },
            set: { voiceActionTransactionID = $0?.id }
        )) { wrapper in
            TransactionVoiceActionSheet(transactionID: wrapper.id)
        }
        .taskVoiceUndoBanner()
        .environment(\.holoMotionSurfaceIsActive, parentMotionSurfaceActive && !showAddTransaction && editingTransaction == nil && quickAddDate == nil && refundTarget == nil && refundEditing == nil && !showSearch && voiceActionTransactionID == nil)
        .overlay(alignment: .top) {
            if let operationMessage {
                FinanceOperationToast(text: operationMessage.text, isError: operationMessage.isError)
                    .padding(.top, 10)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        .onChange(of: searchTrigger) { _, _ in
            showSearch = true
        }
        #else
        // --- 弹窗月历（底部抽屉） ---
        // 预算详情页（预算总览卡点击进入）
        .sheet(isPresented: $showBudgetDetail) {
            BudgetDetailView(anchoredAccountId: nil)
        }
        .sheet(isPresented: $calendarState.isPopupVisible) {
            PopupCalendarSheet(calendarState: calendarState)
        }
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionSheet(editingTransaction: transaction) { _ in
                calendarState.refreshAfterDataChange()
                showOperationMessage(String(localized: "记账已保存"), isError: false)
            }
        }
        .sheet(item: $viewingTransferTarget) { target in
            AccountTransferDetailSheet(groupId: target.id) {
                calendarState.refreshAfterDataChange()
            }
            .holoSheetWidth(.form)
        }
        // 记退款（从原支出发起）：成功后刷新日历与统计
        .sheet(item: $refundTarget) { original in
            RefundEntrySheet(original: original)
                .onDisappear { calendarState.refreshAfterDataChange() }
        }
        // 编辑退款笔：按退款笔解析原交易后进入同一弹层
        .sheet(item: $refundEditing) { refund in
            RefundEntrySheet(
                original: refund.refundOfTransactionId.flatMap { FinanceRepository.shared.findTransaction(by: $0) } ?? refund,
                editingRefund: refund
            )
            .onDisappear { calendarState.refreshAfterDataChange() }
        }
        // 详情面板退款属性行 → 名下退款列表 → 选一笔进退款编辑层
        .sheet(item: $refundListTarget) { original in
            RefundPickerSheet(original: original) { refund in
                refundListTarget = nil
                refundEditing = refund
            }
        }
        // 长按日期快速记账 Sheet
        .sheet(isPresented: Binding(
            get: { quickAddDate != nil },
            set: { if !$0 { quickAddDate = nil } }
        )) {
            if let date = quickAddDate {
                AddTransactionSheet(editingTransaction: nil, presetDate: date) { _ in
                    calendarState.refreshAfterDataChange()
                    showOperationMessage(String(localized: "记账已保存"), isError: false)
                }
            }
        }
        .fullScreenCover(isPresented: $showSearch) {
            FinanceSearchView(onAction: handleSearchAction)
                .holoContentColumn()
        }
        .onChange(of: searchTrigger) { _, _ in
            showSearch = true
        }
        // 图片自动记账：有待复核直达复核列表，无则进图片记账页（与 FinanceView 深链同款弹层）
        .sheet(isPresented: $showReceiptReviewList, onDismiss: refreshReceiptDraftCount) {
            ReceiptReviewListView()
                .holoSheetWidth(.form)
        }
        .sheet(isPresented: $showReceiptBookingEntry, onDismiss: refreshReceiptDraftCount) {
            NavigationStack {
                ReceiptBookingSettingsView()
            }
            .holoSheetWidth(.form)
        }
        // 角标刷新：进页 + 回前台（快捷指令多在 App 后台跑完，草稿在后台落盘）
        .onAppear { refreshReceiptDraftCount() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshReceiptDraftCount() }
        }
        // 草案目录一变就刷新：确认/删除可发生在财务模块层自动弹出的复核页，
        // 本页没消失、自己的 sheet 也没动，onAppear/onDismiss 全错过（红点残留根治）
        .onReceive(
            NotificationCenter.default.publisher(for: ReceiptBookingResultStore.draftsDidChange)
                .receive(on: RunLoop.main)
        ) { _ in
            refreshReceiptDraftCount()
        }
        // 复制交易日期选择
        .sheet(item: $copyingTransaction) { tx in
            FinanceCopyDateSheet(
                targetDate: $copyTargetDate,
                onCancel: { copyingTransaction = nil },
                onConfirm: {
                    performCopyTransaction(tx, targetDate: copyTargetDate)
                    copyingTransaction = nil
                }
            )
        }
        #endif
        .task(id: parentMotionSurfaceActive) {
            guard parentMotionSurfaceActive else { return }
            // 等 Core Data store 就绪再读数：未就绪时 fetch 静默返回空，
            // 会导致预算卡等数据在内容揭示后才补齐、分批弹入
            await CoreDataStack.shared.waitUntilReady()
            guard !Task.isCancelled else { return }
            calendarState.setPresentationVisible(true)
            // 预算数据同步可得，先备好，避免内容揭示后再插入预算卡造成布局跳动
            loadBudgetData()
            guard !isInitialContentReady else { return }
            await calendarState.initialLoad()
            guard !Task.isCancelled else { return }
            // 数据全部就绪后，内容区一次性淡入（原子化揭示，避免分批弹入）
            withAnimation(HoloAnimation.quick) {
                isInitialContentReady = true
            }
            #if os(macOS)
            syncDesktopTransactionSelection()
            #endif
        }
        #if os(macOS)
        .onChange(of: calendarState.liveDayTransactions.map(\.id)) { _, _ in
            syncDesktopTransactionSelection()
        }
        #endif
        .onChange(of: parentMotionSurfaceActive, initial: true) { _, visible in
            calendarState.setPresentationVisible(visible)
        }
        .onDisappear {
            calendarState.setPresentationVisible(false)
            // 页面不在时不留悬挂的高亮清除任务
            locateClearTask?.cancel()
            locatedTransactionID = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
            // 账本数据刷新由 CalendarState 统一监听通知负责，这里只补视图本地的预算数据
            guard parentMotionSurfaceActive, isInitialContentReady else { return }
            loadBudgetData()
        }
        // 监听长按日期事件，触发快速记账 Sheet
        .onChange(of: calendarState.longPressDate) { _, newDate in
            if let date = newDate {
                calendarState.selectDate(date)
                quickAddDate = date
                calendarState.longPressDate = nil
            }
        }
    }

    #if os(macOS)
    private enum MacFinanceLedgerSheet: Identifiable {
        case budgetDetail
        case popupCalendar
        case editTransaction(Transaction)
        case refundTarget(Transaction)
        case refundEditing(Transaction)
        case refundList(Transaction)
        case quickAdd(Date)
        case search
        case copyTransaction(Transaction)
        case transferDetail(UUID)

        var id: String {
            switch self {
            case .budgetDetail: return "budgetDetail"
            case .popupCalendar: return "popupCalendar"
            case .editTransaction(let tx): return "edit-\(tx.id.uuidString)"
            case .refundTarget(let tx): return "refund-\(tx.id.uuidString)"
            case .refundEditing(let tx): return "refundEdit-\(tx.id.uuidString)"
            case .refundList(let tx): return "refundList-\(tx.id.uuidString)"
            case .quickAdd(let d): return "quickAdd-\(d.timeIntervalSince1970)"
            case .search: return "search"
            case .copyTransaction(let tx): return "copy-\(tx.id.uuidString)"
            case .transferDetail(let gid): return "transferDetail-\(gid.uuidString)"
            }
        }
    }

    private var macUnifiedSheetBinding: Binding<MacFinanceLedgerSheet?> {
        Binding(
            get: {
                if showBudgetDetail { return .budgetDetail }
                if calendarState.isPopupVisible { return .popupCalendar }
                if let tx = editingTransaction { return .editTransaction(tx) }
                if let tx = refundTarget { return .refundTarget(tx) }
                if let tx = refundEditing { return .refundEditing(tx) }
                if let tx = refundListTarget { return .refundList(tx) }
                if let date = quickAddDate { return .quickAdd(date) }
                if showSearch { return .search }
                if let tx = copyingTransaction { return .copyTransaction(tx) }
                if let target = viewingTransferTarget { return .transferDetail(target.id) }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showBudgetDetail { showBudgetDetail = false; return }
                if calendarState.isPopupVisible { calendarState.isPopupVisible = false; return }
                if editingTransaction != nil { editingTransaction = nil; return }
                if refundTarget != nil { refundTarget = nil; return }
                if refundEditing != nil { refundEditing = nil; return }
                if refundListTarget != nil { refundListTarget = nil; return }
                if quickAddDate != nil { quickAddDate = nil; return }
                if showSearch { showSearch = false; return }
                if copyingTransaction != nil { copyingTransaction = nil; return }
                if viewingTransferTarget != nil { viewingTransferTarget = nil; return }
            }
        )
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacFinanceLedgerSheet) -> some View {
        switch sheet {
        case .budgetDetail:
            BudgetDetailView(anchoredAccountId: nil)
                .holoMacSheetContainer(minWidth: 540, idealWidth: 620, minHeight: 520, idealHeight: 620)
        case .popupCalendar:
            PopupCalendarSheet(calendarState: calendarState)
                .holoMacSheetContainer(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 480)
        case .editTransaction(let transaction):
            AddTransactionSheet(editingTransaction: transaction) { _ in
                calendarState.refreshAfterDataChange()
                showOperationMessage(String(localized: "记账已保存"), isError: false)
            }
            .holoMacSheetContainer(minWidth: 500, idealWidth: 560, minHeight: 540, idealHeight: 640)
        case .refundTarget(let original):
            RefundEntrySheet(original: original)
                .onDisappear { calendarState.refreshAfterDataChange() }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .refundEditing(let refund):
            RefundEntrySheet(
                original: refund.refundOfTransactionId.flatMap { FinanceRepository.shared.findTransaction(by: $0) } ?? refund,
                editingRefund: refund
            )
            .onDisappear { calendarState.refreshAfterDataChange() }
            .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .refundList(let original):
            RefundPickerSheet(original: original) { refund in
                refundListTarget = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { refundEditing = refund }
            }
            .holoMacSheetContainer(minWidth: 440, idealWidth: 480, minHeight: 380, idealHeight: 440)
        case .quickAdd(let date):
            AddTransactionSheet(editingTransaction: nil, presetDate: date) { _ in
                calendarState.refreshAfterDataChange()
                showOperationMessage(String(localized: "记账已保存"), isError: false)
            }
            .holoMacSheetContainer(minWidth: 500, idealWidth: 560, minHeight: 540, idealHeight: 640)
        case .search:
            FinanceSearchView(onAction: handleSearchAction)
                .holoContentColumn()
                .holoMacSheetContainer(minWidth: 580, idealWidth: 660, minHeight: 520, idealHeight: 620)
        case .copyTransaction(let tx):
            FinanceCopyDateSheet(
                targetDate: $copyTargetDate,
                onCancel: { copyingTransaction = nil },
                onConfirm: {
                    performCopyTransaction(tx, targetDate: copyTargetDate)
                    copyingTransaction = nil
                }
            )
            .holoMacSheetContainer(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 480)
        case .transferDetail(let groupId):
            AccountTransferDetailSheet(groupId: groupId) {
                calendarState.refreshAfterDataChange()
            }
            .holoMacSheetContainer(minWidth: 440, idealWidth: 480, minHeight: 440, idealHeight: 520)
        }
    }
    #endif
    
    // MARK: - 顶部导航栏

    /// 2026-11-30 风格统一：紧凑单行页面头「账本」，右侧只留图片记账与搜索；
    /// 原顶栏的日历入口移到读数行「11 月 ▾」，「今」移到读数行右侧文字链接
    private var headerView: some View {
        #if os(macOS)
        // macOS：搜索钮注入父级 HoloMacWorkspaceHeader 右侧
        Color.clear
            .frame(width: 0, height: 0)
            .holoMacHeaderTrailing(token: "finance.ledger") {
                HoloMacHeaderIconButton(
                    systemName: "magnifyingglass",
                    title: String(localized: "搜索账单 (⌘F)"),
                    accessibilityId: "finance.ledger.search"
                ) {
                    showSearch = true
                }
            }
        #else
        HoloPageHeader(title: String(localized: "账本"), style: .compact, onBack: isWideLayout ? nil : onBack) {
            HStack(spacing: HoloSpacing.xs) {
                // 截图捕捉按钮：待复核有账时挂数字角标；
                // 点击有待复核直达复核列表，无则进截图捕捉页
                HoloIconButton(systemName: "camera.viewfinder", title: "截图捕捉", showsSurface: true) {
                    if receiptDraftCount > 0 {
                        showReceiptReviewList = true
                    } else {
                        showReceiptBookingEntry = true
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if receiptDraftCount > 0 {
                        Text(receiptDraftCount >= 100 ? "99+" : "\(receiptDraftCount)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.holoError))
                            .fixedSize()
                            .allowsHitTesting(false)
                    }
                }

                // 搜索按钮
                HoloIconButton(systemName: "magnifyingglass", title: "搜索", showsSurface: true) {
                    showSearch = true
                }
            }
        }
        #endif
    }

    /// 待复核角标刷新：读草稿目录计数（轻量小文件，与设置页同款口径）
    private func refreshReceiptDraftCount() {
        receiptDraftCount = ReceiptBookingResultStore.shared.loadDrafts().count
    }
    
    // MARK: - 拖拽手柄（控制月历展开/收起）

    /// 当前是否展开月历
    private var isCalendarExpanded: Bool {
        calendarRevealHeight > 0
    }

    /// 箭头：点击切换 + 拖拽连续控制
    /// 把手（2026-10-12 视觉改版）：裸箭头改标准把手条，可点可拖
    private var calendarDragHandle: some View {
        Capsule()
            .fill(Color.holoToolTextSecondary.opacity(0.35))
            .frame(width: 36, height: 4)
            .frame(maxWidth: .infinity, minHeight: 28)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .onTapGesture { toggleCalendarExpand() }
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { v in
                        let rounded = round(v.translation.height)
                        if rounded != dragTranslation { dragTranslation = rounded }
                    }
                    .onEnded { v in
                        let translation = v.translation.height
                        let velocity = v.predictedEndTranslation.height - v.translation.height
                        let target = calendarRevealHeight + translation
                        dragTranslation = 0

                        let shouldExpand: Bool
                        if translation >= 0 {
                            shouldExpand = target > maxCalendarHeight * 0.3 || velocity > 80
                        } else {
                            shouldExpand = target > maxCalendarHeight * 0.55 && velocity > -80
                        }

                        animateCalendarExpand(shouldExpand)
                    }
            )
    }

    /// 点击切换月历展开/收起
    private func toggleCalendarExpand() {
        animateCalendarExpand(!isCalendarExpanded)
    }

    /// 带动画的月历展开/收起
    private func animateCalendarExpand(_ expand: Bool) {
        withAnimation(HoloAnimation.resolved(HoloAnimation.smooth, reduceMotion: reduceMotion, fallback: HoloAnimation.reducedFade)) {
            calendarRevealHeight = expand ? maxCalendarHeight : 0
        }
        calendarState.expandState = expand ? .expanded : .collapsed
        if !expand {
            calendarState.syncMonthToSelectedDate()
        }
    }
    
    /// 当前右栏所选记录：从当日列表实时解析——记录被删除或日期切走后
    /// 自然回到无选中态，不展示过期详情（方案 3.2 统一详情规则）
    private var selectedTransaction: Transaction? {
        guard let id = selectedTransactionId else { return nil }
        return calendarState.liveDayTransactions.first { $0.id == id }
    }

    /// 搜索页回调：轻点结果行直接跳当日并高亮；长按「编辑」与「记退款」由此页承接。
    /// 搜索页关掉后按 ID 重取对象（跨页只传纯值，不传托管对象）
    private func handleSearchAction(_ action: FinanceSearchResultAction) {
        let repository = FinanceRepository.shared
        switch action {
        case .edit(let transactionID):
            guard let transaction = repository.findTransaction(by: transactionID) else { return }
            if let gid = transaction.transferGroupId {
                viewingTransferTarget = AccountTransferDetailTarget(id: gid)
            } else if transaction.isRefund {
                refundEditing = transaction
            } else {
                editingTransaction = transaction
            }
        case .jumpToDay(let transactionID, let date):
            calendarState.locate(transactionID: transactionID, on: date)
            #if os(macOS)
            selectedTransactionId = transactionID
            #endif
        case .recordRefund(let transactionID):
            guard let transaction = repository.findTransaction(by: transactionID) else { return }
            refundTarget = transaction
        }
    }

    /// 可对一笔交易发起退款：普通支出（非分期、自身非退款笔）
    private func canRecordRefund(_ tx: Transaction) -> Bool {
        tx.transactionType == .expense && !tx.isInstallment && !tx.isRefund
    }

    /// 无选中时右栏的本日摘要（统计口径：退款笔按负支出冲减当日支出）
    private var daySummaryForPane: FinanceTransactionDetailPane.DaySummary {
        let dayTx = calendarState.liveDayTransactions
        let expense = dayTx
            .filter { $0.statisticsType == .expense }
            .reduce(Decimal.zero) { $0 + ($1.statisticsAmount) }
        let income = dayTx
            .filter { $0.statisticsType == .income }
            .reduce(Decimal.zero) { $0 + ($1.statisticsAmount) }
        return .init(expense: expense, income: income, count: dayTx.count)
    }

    /// 账本列（原单列整页内容）：顶部导航 + 读数 + 日历 + 预算 + 交易列表
    /// 2026-11-30 风格统一：去掉白色圆角大面板与蓝灰卡片，全部落在暖纸底上，用发丝线分层
    private var ledgerColumn: some View {
        VStack(spacing: 0) {
            // 顶部导航（安全区内，避开灵动岛）
            headerView

            // 扁平读数（左：本月支出 · 11 月 ▾ ／ 大数字；右：涨跌列）
            monthReadout
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, HoloSpacing.xs)
                .opacity(isInitialContentReady ? 1 : 0)

            // 月度预算行（上行文字 + 3pt 细线，点击进预算详情）
            if let summary = globalBudgetSummary {
                BudgetSummaryCard(summary: summary, warnings: categoryWarnings) {
                    showBudgetDetail = true
                }
                .padding(.horizontal, HoloSpacing.page)
                .opacity(isInitialContentReady ? 1 : 0)
            }

            // 日历区域：ZStack 统一容器，单一高度值驱动外层布局
            ZStack(alignment: .top) {
                // 周视图：仅 opacity 渐隐，不改变高度
                WeekView(calendarState: calendarState)
                    .opacity(Double(1 - revealProgress))

                // 月历：通过高度 + clip 逐步揭示
                ExpandedCalendarView(calendarState: calendarState)
                    .frame(height: effectiveCalendarHeight)
                    .clipped()
                    // 部分展开时底缘渐隐，消除生硬裁切线；完全展开整月可见不渐隐
                    .mask {
                        if revealProgress < 1 {
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black, location: 0.72),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .top, endPoint: .bottom
                            )
                        } else {
                            Rectangle().fill(.black)
                        }
                    }
                    .allowsHitTesting(effectiveCalendarHeight > 0)
            }
            .frame(height: calendarAreaHeight)
            .clipped()
            // 展开态下切「全部」模式或换到行数不同的月份：锁定高度跟到新的完全展开高度
            .onChange(of: maxCalendarHeight) { _, newMax in
                guard isCalendarExpanded else { return }
                withAnimation(HoloAnimation.quick) { calendarRevealHeight = newMax }
            }

            VStack(spacing: 0) {
                // 拖拽手柄
                calendarDragHandle

                // 交易列表（支持左右滑动切换日期）：滑动状态隔离在子容器，
                // 避免每帧拖动重算整页 body（头部/读数/列表陪跑，行多时跟手性下降）
                DaySwipeContainer(state: daySwipeState, onDayChange: { forward in
                    if let newDate = Calendar.current.date(
                        byAdding: .day,
                        value: forward ? 1 : -1,
                        to: calendarState.selectedDate
                    ) {
                        calendarState.selectDate(newDate)
                    }
                }) {
                    ScrollView(showsIndicators: false) {
                        transactionListView
                            #if os(macOS)
                            .padding(.bottom, 28)
                            #else
                            .padding(.bottom, 120)
                            #endif
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .opacity(isInitialContentReady ? 1 : 0)
        }
        .background(Color.holoToolBackground)
    }

    // MARK: - 月度读数（取代蓝灰双卡片，数据口径不变）

    private var monthReadout: some View {
        @ObservedObject var displaySettings = FinanceDisplaySettings.shared

        let showExpense = displaySettings.showMonthlyExpense
        let showIncome = displaySettings.showMonthlyIncome
        let kind: FinanceMonthReadout.ReadoutKind? = showExpense ? .expense : (showIncome ? .income : nil)

        return FinanceMonthReadout(
            kind: kind,
            monthTitle: FinanceMonthReadout.monthTitle(for: calendarState.currentMonth),
            amount: kind == .income ? calendarState.currentMonthIncome : calendarState.currentMonthExpense,
            previousAmount: kind == .income ? calendarState.previousPeriodIncome : calendarState.previousPeriodExpense,
            // 两项都开时，本月收入放右列下方小字（原双卡片右卡的信息不丢）
            monthIncome: (showExpense && showIncome) ? calendarState.currentMonthIncome : nil,
            showsBackToToday: !calendarState.selectedDate.isToday,
            onMonthTap: { calendarState.showPopupCalendar() },
            onBackToToday: {
                withAnimation(HoloAnimation.standard) {
                    calendarState.goToToday()
                }
            }
        )
    }

    // MARK: - 交易列表（按选中日期）

    /// 定位高亮的行（搜索「跳当日」/长按退款「查看原消费」落点），约 2 秒后自动清除
    @State private var locatedTransactionID: UUID?
    @State private var locateClearTask: Task<Void, Never>?

    /// 等目标行渲染进当日列表后滚动定位并高亮；最多等 20 帧（明细加载 + 首帧渲染足够）
    private func performLocate(_ request: FinanceLedgerLocateRequest, proxy: ScrollViewProxy) async {
        defer { calendarState.locateRequest = nil }
        for _ in 0..<20 {
            if calendarState.liveDayTransactions.contains(where: { $0.id == request.transactionID }) { break }
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
        }
        withAnimation(HoloAnimation.standard) {
            proxy.scrollTo(request.transactionID, anchor: .center)
        }
        locatedTransactionID = request.transactionID
        locateClearTask?.cancel()
        locateClearTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(HoloAnimation.standard) { locatedTransactionID = nil }
        }
    }

    private var transactionListView: some View {
        VStack(spacing: 0) {
            ledgerDayHeader
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, HoloSpacing.sm)
                .padding(.bottom, HoloSpacing.xs)
            
            .task(id: calendarState.liveDayTransactions.map(\.id)) {
                let ids = calendarState.liveDayTransactions.filter { $0.transactionType == .expense && !$0.isTransfer && !$0.isRefund }.map(\.id)
                let summaries = TransactionLineItemRepository.shared.fetchSummaries(for: ids)
                dayLineItemCounts = summaries.mapValues(\.itemCount)
            }
            .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
                let ids = calendarState.liveDayTransactions.filter { $0.transactionType == .expense && !$0.isTransfer && !$0.isRefund }.map(\.id)
                let summaries = TransactionLineItemRepository.shared.fetchSummaries(for: ids)
                dayLineItemCounts = summaries.mapValues(\.itemCount)
            }
            // LazyVStack：账单一天可能几十上百行，懒加载只布局可见行
            // ScrollViewReader + 行 .id(tx.id)：搜索「跳当日」/长按退款「查看原消费」要滚动定位到行
            ScrollViewReader { listProxy in
                LazyVStack(spacing: 0) {
                    // 总账本合并展示每笔转账：只渲染转出腿代表整笔划转，过滤转入腿避免重复出现两行
                    let visibleDayTransactions = calendarState.liveDayTransactions.filter { !$0.isTransferIn }
                    ForEach(Array(visibleDayTransactions.enumerated()), id: \.element) { index, tx in
                        TransactionRowView(
                            transaction: tx,
                            isSelected: selectedTransactionId == tx.id,
                            ledgerStyle: true,
                            preloadedLineItemCount: dayLineItemCounts[tx.id],
                            isLocateHighlighted: locatedTransactionID == tx.id
                        ) {
                            // 容器 allowsHitTesting 在快速轻扫时会滞后一帧，执行时再查实时手势状态兜底
                            guard !daySwipeState.isSwiping else { return }
                            if let gid = tx.transferGroupId {
                                viewingTransferTarget = AccountTransferDetailTarget(id: gid)
                            } else if isWideLayout {
                                // 宽屏：右栏核对详情，编辑走右栏「编辑」入口（方案 2A）
                                #if os(macOS)
                                isLedgerListFocused = true
                                #endif
                                withAnimation(HoloAnimation.quick) {
                                    selectedTransactionId = tx.id
                                }
                            } else if tx.isRefund {
                                // 退款笔不走通用编辑表单，直接进退款编辑层
                                refundEditing = tx
                            } else {
                                editingTransaction = tx
                            }
                        }
                        .id(tx.id)
                        .financeLedgerRowMenu(
                            canRecordRefund: canRecordRefund(tx),
                            refundOrigin: FinanceRefundOriginState.resolve(for: tx),
                            onEdit: {
                                if let gid = tx.transferGroupId {
                                    viewingTransferTarget = AccountTransferDetailTarget(id: gid)
                                } else if tx.isRefund {
                                    refundEditing = tx
                                } else {
                                    editingTransaction = tx
                                }
                            },
                            onCopy: {
                                copyingTransaction = tx
                                copyTargetDate = tx.date
                            },
                            onRecordRefund: { refundTarget = tx },
                            onShowRefundOrigin: { origin in
                                calendarState.locate(transactionID: origin.transactionID, on: origin.date)
                                if isWideLayout {
                                    selectedTransactionId = origin.transactionID
                                }
                            },
                            onDelete: {
                                transactionToDelete = tx
                                if tx.isInstallment {
                                    showInstallmentDeleteOptions = true
                                } else {
                                    showDeleteTransactionConfirm = true
                                }
                            },
                            onVoiceAction: {
                                HapticManager.light()
                                voiceActionTransactionID = tx.id
                            }
                        )
                    // 行离场（删除/删分期）向右滑出淡出，与想法列表同一离场语言
                    // （不挂错峰入场：账本 DaySwipe 滑切天高频整体刷新，行行重播淡入是噪音）
                    .transition(.asymmetric(
                        insertion: .opacity,
                        removal: reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing))
                    ))
                }

                if calendarState.liveDayTransactions.isEmpty && !calendarState.isLoading {
                    ledgerEmptyState
                }
                }
                .padding(.horizontal, HoloSpacing.lg)
                #if os(macOS)
                .focusable()
                .focusEffectDisabled()
                .focused($isLedgerListFocused)
                .onKeyPress(.upArrow) {
                    stepDesktopTransactionSelection(by: -1, proxy: listProxy)
                }
                .onKeyPress(.downArrow) {
                    stepDesktopTransactionSelection(by: 1, proxy: listProxy)
                }
                .onKeyPress(.return) {
                    guard isWideLayout, let tx = selectedTransaction else { return .ignored }
                    if tx.isRefund {
                        refundEditing = tx
                    } else {
                        editingTransaction = tx
                    }
                    return .handled
                }
                #endif
                .onChange(of: calendarState.locateRequest, initial: false) { _, request in
                    guard let request else { return }
                    // selectDate 后当日明细是异步加载的：等目标行进入列表再滚，滚不到就下一帧重试
                    Task { @MainActor in
                        await performLocate(request, proxy: listProxy)
                    }
                }
            }
        }
        // 普通交易删除确认
        .holoBottomConfirm(
            isPresented: $showDeleteTransactionConfirm,
            title: String(localized: "确认删除"),
            // 有退款的原消费：文案写明退款会一起进回收站（与仓库层同批次软删同一口径）
            message: transactionToDelete.map { FinanceRepository.shared.transactionDeletionConfirmMessage(for: $0) },
            confirmTitle: String(localized: "删除这笔交易"),
            presentation: .sheet,
            onCancel: { transactionToDelete = nil }
        ) {
            if let tx = transactionToDelete {
                transactionToDelete = nil
                deleteTransactionFromList(tx)
            }
        }
        // 分期交易删除选项
        .holoBottomActionSheet(
            isPresented: $showInstallmentDeleteOptions,
            title: String(localized: "删除分期交易"),
            message: transactionToDelete.map { String(localized: "这是一笔分期交易（\($0.installmentLabel ?? "")），请选择删除方式") },
            presentation: .sheet
        ) {
            [
                HoloBottomAction(String(localized: "仅删除此期"), role: .destructive) {
                    if let tx = transactionToDelete {
                        deleteTransactionFromList(tx)
                    }
                },
                HoloBottomAction(String(localized: "删除全部分期"), role: .destructive) {
                    if let tx = transactionToDelete, let groupId = tx.installmentGroupId {
                        deleteInstallmentGroupFromList(groupId)
                    }
                },
                HoloBottomAction(String(localized: "取消"), role: .cancel) {
                    transactionToDelete = nil
                }
            ]
        }
    }
    
    /// 流水日期头：「28 日 · 周六」+ 当日合计（macOS 增加前后一天切换箭头）
    private var ledgerDayHeader: some View {
        let date = calendarState.selectedDate
        let expense = calendarState.selectedDayExpense
        #if os(macOS)
        return LedgerDayHeader(
            date: date,
            dayExpense: expense,
            dayIncome: calendarState.selectedDayIncome,
            onPreviousDay: { stepSelectedDay(-1) },
            onNextDay: { stepSelectedDay(1) }
        )
        #else
        return LedgerDayHeader(
            date: date,
            dayExpense: expense,
            dayIncome: calendarState.selectedDayIncome
        )
        #endif
    }

    #if os(macOS)
    private func stepSelectedDay(_ delta: Int) {
        if let newDate = Calendar.current.date(byAdding: .day, value: delta, to: calendarState.selectedDate) {
            calendarState.selectDate(newDate)
        }
    }

    /// 桌面宽屏下切天/首载时自动选中当日第一笔，避免右栏悬空
    private func syncDesktopTransactionSelection() {
        guard isWideLayout else { return }
        let ids = calendarState.liveDayTransactions.map(\.id)
        if let current = selectedTransactionId, ids.contains(current) {
            return
        }
        selectedTransactionId = ids.first
    }

    private func stepDesktopTransactionSelection(by delta: Int, proxy: ScrollViewProxy) -> KeyPress.Result {
        guard isWideLayout else { return .ignored }
        let items = calendarState.liveDayTransactions
        guard !items.isEmpty else { return .ignored }
        let currentIndex = selectedTransactionId.flatMap { id in items.firstIndex { $0.id == id } }
        let nextIndex: Int
        if let currentIndex {
            nextIndex = min(max(currentIndex + delta, 0), items.count - 1)
        } else {
            nextIndex = delta >= 0 ? 0 : items.count - 1
        }
        let targetId = items[nextIndex].id
        withAnimation(HoloAnimation.quick) {
            selectedTransactionId = targetId
            proxy.scrollTo(targetId, anchor: .center)
        }
        return .handled
    }
    #endif

    /// 空态：衬线短句。真·第一笔（全库无任何已发生交易）才给「记一笔」链接；
    /// 老用户空天只留一句陈述（右下「＋」已是本屏橙色主行动，链接用墨色）
    @ViewBuilder
    private var ledgerEmptyState: some View {
        if calendarState.hasAnyTransaction {
            HoloQuietEmptyState(line: "这一天还没有记录")
        } else {
            HoloQuietEmptyState(
                line: "从第一笔开始",
                byline: "说一句话或手动记一笔，都可以",
                actionTitle: "记一笔",
                actionStyle: .ink,
                action: { showAddTransaction = true },
                actionIdentifier: "financeEmptyCta"
            )
        }
    }

    /// 从列表直接删除交易
    private func deleteTransactionFromList(_ transaction: Transaction) {
        // 删除已过确认，先带动画从当日明细乐观移除（行滑出），删库失败时由 refresh 还原
        withAnimation(HoloAnimation.grounded) {
            calendarState.selectedDayTransactions.removeAll { $0.id == transaction.id }
        }
        Task {
            do {
                try await FinanceRepository.shared.deleteTransaction(transaction)
                await calendarState.refreshData()
                HapticManager.success()
                showOperationMessage(String(localized: "已删除"), isError: false)
            } catch {
                logger.error("删除交易失败: \(error)")
                showOperationMessage(String(localized: "删除失败：\(error.localizedDescription)"), isError: true)
                await calendarState.refreshData()
            }
            transactionToDelete = nil
        }
    }

    /// 删除整个分期组
    private func deleteInstallmentGroupFromList(_ groupId: UUID) {
        // 同单笔删除：先乐观移除该组落在当天的所有行，失败由 refresh 还原
        withAnimation(HoloAnimation.grounded) {
            calendarState.selectedDayTransactions.removeAll { $0.installmentGroupId == groupId }
        }
        Task {
            do {
                try await FinanceRepository.shared.deleteInstallmentGroup(groupId: groupId)
                await calendarState.refreshData()
                HapticManager.success()
                showOperationMessage(String(localized: "已删除分期"), isError: false)
            } catch {
                logger.error("删除分期组失败: \(error)")
                showOperationMessage(String(localized: "删除失败：\(error.localizedDescription)"), isError: true)
                await calendarState.refreshData()
            }
            transactionToDelete = nil
        }
    }

    /// 复制交易到指定日期
    private func performCopyTransaction(_ original: Transaction, targetDate: Date) {
        Task {
            do {
                guard let category = original.category,
                      let account = original.account else { return }
                _ = try await FinanceRepository.shared.addTransaction(
                    amount: abs(original.amount.decimalValue),
                    type: original.transactionType,
                    category: category,
                    account: account,
                    date: targetDate,
                    note: original.note,
                    remark: original.remark,
                    tags: original.tags
                )
                HapticManager.success()
                await calendarState.refreshData()
                showOperationMessage(String(localized: "已复制"), isError: false)
            } catch {
                logger.error("复制交易失败: \(error)")
                showOperationMessage(String(localized: "复制失败：\(error.localizedDescription)"), isError: true)
            }
        }
    }

    private func showOperationMessage(_ text: String, isError: Bool) {
        let message = OperationMessage(text: text, isError: isError)
        withAnimation(HoloAnimation.standard) {
            operationMessage = message
        }

        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            await MainActor.run {
                guard operationMessage == message else { return }
                withAnimation(HoloAnimation.standard) {
                    operationMessage = nil
                }
            }
        }
    }

    // MARK: - Budget Data

    /// 加载预算数据（首页卡片）
    private func loadBudgetData() {
        globalBudgetSummary = BudgetRepository.shared.computeGlobalTotalBudgetStatus(period: .month)
        categoryWarnings = BudgetRepository.shared.getWarningCategoryBudgets(period: .month)
    }
}

private struct OperationMessage: Equatable {
    let text: String
    let isError: Bool
}
