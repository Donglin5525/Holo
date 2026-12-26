//
//  AccountDetailView.swift
//  Holo
//
//  账户详情页 - 账户信息、月度统计、交易历史
//

import SwiftUI
import CoreData

struct AccountDetailView: View {

    let account: Account

    @State private var balance: Decimal = 0
    @State private var monthlySummary: (income: Decimal, expense: Decimal, net: Decimal) = (0, 0, 0)
    @State private var transactions: [Transaction] = []
    /// 预计算的按日分组 + 批量预取退款/转账缓存：避免大账单账户下滑时每帧重算分组与触发 N+1 查库
    @State private var cachedDayGroups: [AccountTransactionDayGroup] = []
    @State private var cachedRefundTotals: [UUID: Decimal] = [:]
    @State private var cachedTransferRecords: [UUID: FinanceRepository.TransferRecord] = [:]
    // 信用卡账单信息（loadData 里取一次；body 内查库会让转场掉帧）
    @State private var creditCycleRange: (start: Date, end: Date)?
    @State private var creditStatement: (income: Decimal, expense: Decimal, net: Decimal) = (0, 0, 0)
    @State private var creditDaysToDue: Int?
    /// 还款提醒快捷开关（loadData 里取一次；名额判定要查库，不放 body）
    @State private var dueReminderOn = false
    @State private var dueReminderQuotaAllows = true
    /// 名额判定含会员状态：购买成功/过期即时刷新锁定态
    @ObservedObject private var entitlementState = HoloEntitlementState.shared
    @State private var budgetStatus: BudgetStatus?
    @State private var showEditSheet = false
    @State private var showAdjustBalance = false
    /// 对账状态（loadData 里取一次；body 内查库会让转场掉帧）
    @State private var reconciliationStatus: FinanceRepository.ReconciliationStatus = .neverReconciled
    /// 从对账页引导过来的「改期初余额」编辑
    @State private var editingFromReconcile: Account?
    @State private var showBudgetSettings = false
    @State private var showDeleteConfirm = false
    /// 免费名额已满的说明弹窗（先解释再让用户选，不直接甩付费墙）
    @State private var showDueQuotaAlert = false
    @State private var errorMessage: String?
    @State private var showError = false
    @Environment(\.dismiss) private var dismiss
    /// 删除已预检通过、等页面离场后落地（离场前删会让本页继续渲染已删账户而闪退）
    @State private var pendingDeletion = false

    /// 正在编辑的交易（点击交易行进入编辑）
    @State private var editingTransaction: Transaction?
    /// 原地语音改写锁定的交易 ID
    @State private var voiceActionTransactionID: UUID?

    private struct IdentifiableAccountTxID: Identifiable {
        let id: UUID
    }

    /// 记退款的目标原交易
    @State private var refundTarget: Transaction?

    /// 正在编辑的退款笔
    @State private var refundEditing: Transaction?
    /// 待删除的交易
    @State private var transactionToDelete: Transaction?
    /// 是否显示普通交易删除确认卡
    @State private var showDeleteTransactionConfirm = false
    /// 是否显示分期删除选项
    @State private var showInstallmentDeleteOptions = false
    /// 正在复制的交易
    @State private var copyingTransaction: Transaction?
    /// 复制目标日期
    @State private var copyTargetDate = Date()
    /// 账户间转账 / 信用卡还款启动请求
    @State private var transferLaunchRequest: AccountTransferLaunchRequest?
    /// 查看中的转账详情目标
    @State private var viewingTransferTarget: AccountTransferDetailTarget?
    /// 是否有至少 2 个活跃账户（决定是否露出转账/还款入口）
    @State private var canTransferBetweenAccounts: Bool = false

    // 分类预算相关
    @State private var categoryBudgetStatuses: [(budget: Budget, status: BudgetStatus)] = []
    @State private var showCategoryBudgetSheet = false
    @State private var editingCategoryBudget: Budget?

    var body: some View {
        Group {
            if account.isRenderable {
                ScrollView(showsIndicators: false) {
            #if os(macOS)
            // Mac 宽窗口：账户概况与预算在左、交易流水在右（与账户页签「总资产卡 + 账户清单」同构），
            // 不再把一串卡片拉成整窗宽；窄窗自动上下堆叠
            HoloMacTwoColumn(spacing: HoloSpacing.lg) {
                VStack(spacing: HoloSpacing.md) {
                    accountHeader
                    if account.accountType.isCreditCard {
                        creditCardStatementCard
                    }
                    monthlyStatsCard
                    budgetCard
                    categoryBudgetSection
                }
            } right: {
                transactionListSection
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.vertical, HoloSpacing.md)
            .holoDashboardColumn()
            #else
            LazyVStack(spacing: HoloSpacing.md) {
                // 账户信息头部
                accountHeader

                // 信用卡本期账单（仅信用卡）
                if account.accountType.isCreditCard {
                    creditCardStatementCard
                }

                // 本月收支：核心回顾信息，排在管理工具（预算）之前
                monthlyStatsCard

                // 月度预算卡片
                budgetCard

                // 分类预算列表
                categoryBudgetSection

                // 交易历史
                transactionListSection
            }
            .padding(HoloSpacing.lg)
            #endif
                }
            } else {
                Color.holoBackground.ignoresSafeArea()
            }
        }
        // 背景必须贯穿到导航栏/状态栏后面：否则 iOS 26 玻璃导航栏底下
        // 露出系统窗口黑底，页面顶部出现黑色片区
        .background(Color.holoBackground.ignoresSafeArea())
        #if !os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // 让位 FinanceView 的「记一笔」浮钮（右下角，悬在列表上层）：
            // 浮钮顶缘约在屏底 156pt 处，浮钮顶缘实测距屏底 190pt，扣除主屏指示条后内容让出 160pt
            // 才能保证滚到底时最后一笔金额完整可见（2026-10-17 设计审查 C4）
            Color.clear.frame(height: 160)
        }
        #endif
        .navigationTitle(account.isRenderable ? account.name : "")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        // Mac：系统工具栏会盖住财务纸本顶栏，改用统一纸本子页头（操作菜单迁到右侧）
        .holoMacSubpage(account.isRenderable ? account.name : "") {
            accountActionsMenu {
                HoloMacHeaderMenuGlyph()
            }
            .holoMacHeaderMenuStyle()
        }
        #else
        .toolbar {
            ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                accountActionsMenu {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.holoTextPrimary)
                }
            }
        }
        #endif
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        #else
        .sheet(isPresented: $showEditSheet) {
            AddAccountSheet(mode: .edit(account)) { _ in
                loadData()
            }
        }
        .sheet(isPresented: $showAdjustBalance) {
            ReconcileSheet(
                account: account,
                onEditInitialBalance: { target in
                    editingFromReconcile = target
                },
                onComplete: {
                    loadData()
                }
            )
        }
        .sheet(item: $editingFromReconcile) { target in
            AddAccountSheet(mode: .edit(target)) { _ in
                loadData()
            }
        }
        .sheet(isPresented: $showBudgetSettings) {
            BudgetSettingsSheet(
                account: account,
                existingBudget: budgetStatus?.budget
            ) {
                loadData()
            }
        }
        .sheet(isPresented: $showCategoryBudgetSheet) {
            BudgetSettingsSheet(
                account: account,
                existingBudget: editingCategoryBudget,
                initialMode: .category
            ) {
                loadData()
                editingCategoryBudget = nil
            }
        }
        #endif
        .holoBottomConfirm(
            isPresented: $showDeleteConfirm,
            title: String(localized: "确认删除"),
            message: String(localized: "确定要删除账户「\(account.isRenderable ? account.name : "")」吗？"),
            confirmTitle: String(localized: "删除"),
            presentation: {
                #if os(macOS)
                return .overlay
                #else
                return .sheet
                #endif
            }()
        ) {
            do {
                // 业务守卫（有交易/默认账户）在这里预检，失败留在本页提示；
                // 真正的删除延后到 onDisappear，本页不再渲染已删对象
                try FinanceRepository.shared.validateAccountDeletable(account)
                pendingDeletion = true
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
        }
        .onDisappear {
            guard pendingDeletion else { return }
            pendingDeletion = false
            // 详情页已关闭；预检已通过，仅剩落盘级失败（磁盘异常），与 SpendingProjectsView 同口径静默
            try? FinanceRepository.shared.deleteAccount(account)
        }
        .alert("操作失败", isPresented: $showError) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "未知错误")
        }
        .holoQuotaNotice(isPresented: $showDueQuotaAlert) {
            HoloPlusActionCoordinator.shared.requirePlus(
                context: .creditCardReminder,
                resume: { setDueReminder(true) }
            )
        }
        #if !os(macOS)
        // 编辑交易
        .sheet(item: $editingTransaction) { transaction in
            AddTransactionSheet(editingTransaction: transaction) { _ in
                loadData()
            }
        }
        .sheet(item: Binding(
            get: { voiceActionTransactionID.map(IdentifiableAccountTxID.init) },
            set: { voiceActionTransactionID = $0?.id }
        ), onDismiss: {
            loadData()
        }) { wrapper in
            TransactionVoiceActionSheet(transactionID: wrapper.id)
        }
        .taskVoiceUndoBanner()
        // 记退款（从原支出发起）
        .sheet(item: $refundTarget) { original in
            RefundEntrySheet(original: original)
                .onDisappear { loadData() }
        }
        // 正在编辑的退款笔
        .sheet(item: $refundEditing) { refund in
            RefundEntrySheet(
                original: refund.refundOfTransactionId.flatMap { FinanceRepository.shared.findTransaction(by: $0) } ?? refund,
                editingRefund: refund
            )
            .onDisappear { loadData() }
        }
        // 账户间转账 / 信用卡还款
        .sheet(item: $transferLaunchRequest) { request in
            AccountTransferSheet(request: request) {
                loadData()
            }
            .holoSheetWidth(.form)
        }
        // 转账明细查看
        .sheet(item: $viewingTransferTarget) { target in
            AccountTransferDetailSheet(groupId: target.id) {
                loadData()
            }
            .holoSheetWidth(.form)
        }
        // 复制交易日期选择
        .sheet(item: $copyingTransaction) { tx in
            NavigationStack {
                DatePicker(
                    "",
                    selection: $copyTargetDate,
                    displayedComponents: [.date]
                )
                .datePickerStyle(.graphical)
                .environment(\.locale, SeedLanguage.current.displayLocale)
                .padding(.horizontal, HoloSpacing.lg)
                .navigationTitle("复制到")
                #if canImport(UIKit)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            copyingTransaction = nil
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("确认") {
                            performCopyTransaction(tx, targetDate: copyTargetDate)
                            copyingTransaction = nil
                        }
                    }
                }
            }
            // 内容会超出现在的高度：补全屏档，底部不再被切掉
            .presentationDetents([.medium, .large])
        }
        #endif
        // 普通交易删除确认
        .holoBottomConfirm(
            isPresented: $showDeleteTransactionConfirm,
            title: String(localized: "确认删除"),
            message: String(localized: "删除后会移入回收站，30 天内可恢复。"),
            confirmTitle: String(localized: "删除这笔交易"),
            presentation: {
                #if os(macOS)
                return .overlay
                #else
                return .sheet
                #endif
            }(),
            onCancel: { transactionToDelete = nil }
        ) {
            if let tx = transactionToDelete {
                transactionToDelete = nil
                deleteTransaction(tx)
            }
        }
        // 分期交易删除选项
        .holoBottomActionSheet(
            isPresented: $showInstallmentDeleteOptions,
            title: String(localized: "删除分期交易"),
            message: transactionToDelete.map { String(localized: "这是一笔分期交易（\($0.installmentLabel ?? "")），请选择删除方式") },
            presentation: {
                #if os(macOS)
                return .overlay
                #else
                return .sheet
                #endif
            }()
        ) {
            [
                HoloBottomAction(String(localized: "仅删除此期"), role: .destructive) {
                    if let tx = transactionToDelete {
                        deleteTransaction(tx)
                    }
                },
                HoloBottomAction(String(localized: "删除全部分期"), role: .destructive) {
                    if let tx = transactionToDelete, let groupId = tx.installmentGroupId {
                        deleteInstallmentGroup(groupId)
                    }
                },
                HoloBottomAction(String(localized: "取消"), role: .cancel) {
                    transactionToDelete = nil
                }
            ]
        }
        .onAppear {
            loadData()
        }
    }

    /// 账户操作菜单（iOS 走导航栏「⋯」，Mac 走纸本子页头右侧）
    private func accountActionsMenu<MenuLabel: View>(@ViewBuilder label: () -> MenuLabel) -> some View {
        Menu {
            Button {
                showEditSheet = true
            } label: {
                Label("编辑", systemImage: "pencil")
            }

            Button {
                showAdjustBalance = true
            } label: {
                Label("对账", systemImage: "checkmark.seal")
            }

            Button {
                gateBudget { showBudgetSettings = true }
            } label: {
                Label("预算设置", systemImage: "chart.line.uptrend.xyaxis")
            }

            if account.isDefault {
                Button {} label: {
                    Label("设为默认（当前默认）", systemImage: "star.fill")
                }
                .disabled(true)
            } else {
                Button {
                    FinanceRepository.shared.setDefaultAccount(account)
                    loadData()
                } label: {
                    Label("设为默认", systemImage: "star")
                }
            }

            Divider()

            if !account.isArchived {
                Button(role: .destructive) {
                    do {
                        try FinanceRepository.shared.archiveAccount(account)
                        loadData()
                    } catch {
                        errorMessage = error.localizedDescription
                        showError = true
                    }
                } label: {
                    Label("归档", systemImage: "archivebox")
                }
            } else {
                Button {
                    FinanceRepository.shared.unarchiveAccount(account)
                    loadData()
                } label: {
                    Label("取消归档", systemImage: "archivebox.fill")
                }
            }

            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Label("删除", systemImage: "trash")
            }
        } label: {
            label()
        }
    }

    // MARK: - Account Header

    /// 对账状态条：日常灰色邀请（不说教）、对平绿色正反馈、基准变动红色警示；整行可点进对账
    @ViewBuilder
    private var reconciliationStatusRow: some View {
        Button {
            showAdjustBalance = true
        } label: {
            HStack(spacing: 6) {
                switch reconciliationStatus {
                case .neverReconciled:
                    let isNegativeOrdinary = !account.accountType.isCreditCard && balance < 0
                    Image(systemName: isNegativeOrdinary ? "exclamationmark.triangle" : "checkmark.seal")
                        .font(.holoCaption)
                        .foregroundColor(isNegativeOrdinary ? .holoToolError : .holoTextSecondary)
                    Text(isNegativeOrdinary ? "当前余额为负" : "尚未对账")
                        .font(.holoCaption)
                        .foregroundColor(isNegativeOrdinary ? .holoToolError : .holoTextSecondary)
                    Text(verbatim: "·")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextPlaceholder)
                    Text(isNegativeOrdinary ? "去对账" : "点此核对余额")
                        .font(.holoCaption.weight(.medium))
                        .foregroundColor(.holoToolAction)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.holoTextPlaceholder)
                case .reconciled:
                    Image(systemName: "checkmark.seal.fill")
                        .font(.holoCaption)
                        .foregroundColor(.holoSuccess)
                    Text("已对平 · \(relativeDays(reconciliationStatus))")
                        .font(.holoCaption)
                        .foregroundColor(.holoSuccess)
                case .reconciledWithActivity:
                    Image(systemName: "checkmark.seal.fill")
                        .font(.holoCaption)
                        .foregroundColor(.holoSuccess)
                    Text("已对平 · \(relativeDays(reconciliationStatus)) · 此后 \(statusCountLabel) 笔")
                        .font(.holoCaption)
                        .foregroundColor(.holoSuccess)
                case .broken:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.holoCaption)
                        .foregroundColor(.holoToolError)
                    Text("账目有变动，建议重新对账")
                        .font(.holoCaption)
                        .foregroundColor(.holoToolError)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var statusCountLabel: String {
        if case let .reconciledWithActivity(_, _, count) = reconciliationStatus {
            return "\(count)"
        }
        return ""
    }

    private func relativeDays(_ status: FinanceRepository.ReconciliationStatus) -> String {
        let date: Date
        switch status {
        case .reconciled(let d, _), .reconciledWithActivity(let d, _, _), .broken(let d):
            date = d
        case .neverReconciled:
            return ""
        }
        let days = Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0
        switch days {
        case 0: return "今天"
        case 1: return "昨天"
        case 2...6: return "\(days) 天前"
        case 7...29: return "\(days / 7) 周前"
        default: return "\(days / 30) 个月前"
        }
    }

    /// 余额卡：身份行 + 大字余额 + 对账状态条（通栏），不再放大标题（与导航栏重复）
    private var accountHeader: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(account.swiftUIColor.opacity(0.1))
                        .frame(width: 36, height: 36)
                    Image(systemName: account.icon)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(account.swiftUIColor)
                }

                Text(account.name)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.holoTextPrimary)
                    .lineLimit(1)

                Text(account.accountType.displayName)
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.holoGlassBackground)
                    .clipShape(Capsule())

                if account.isDefault {
                    Text("默认账户")
                        .font(.holoCaption)
                        .foregroundColor(.holoPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.holoPrimary.opacity(0.1))
                        .clipShape(Capsule())
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.top, HoloSpacing.lg)

            Text(formatSignedAmount(balance))
                .font(.holoHeroNumber(size: 36))
                .monospacedDigit()
                .foregroundColor(balance >= 0 ? .holoTextPrimary : .holoError)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
                .animation(HoloAnimation.smooth, value: balance)
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.top, HoloSpacing.sm)
                .padding(.bottom, HoloSpacing.md)

            Divider()

            reconciliationStatusRow
        }
        .frame(maxWidth: .infinity)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
        .shadow(color: HoloShadow.card, radius: 4, x: 0, y: 2)
    }

    // MARK: - Budget Card

    private var budgetCard: some View {
        Group {
            if let status = budgetStatus {
                // 有预算：显示进度卡片
                budgetProgressCard(status)
            } else {
                // 无预算：显示引导卡片
                budgetEmptyCard
            }
        }
    }

    private func budgetProgressCard(_ status: BudgetStatus) -> some View {
        VStack(spacing: HoloSpacing.md) {
            Text("月度预算")
                .font(.holoLabel)
                .foregroundColor(.holoTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            // 进度条
            HoloProgress(value: status.progress, color: budgetProgressColor(status.progress), lineWidth: 12)

            // 金额和进度百分比（分母为严格模式有效额度）
            HStack(spacing: 8) {
                Text("\(formatAmount(status.spentAmount)) / \(formatAmount(status.effectiveAmount))")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.holoTextPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                Spacer(minLength: 4)

                Text("\(Int(status.progress * 100))%")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(budgetProgressColor(status.progress))
                    .lineLimit(1)
                    .fixedSize()
            }

            // 严格预算模式：让用户看懂「设了 10000 为什么显示 7000」
            if status.carryoverDeduction > 0 {
                HStack {
                    Text("上月超支结转 −\(formatAmount(status.carryoverDeduction)) · 原额度 \(formatAmount(status.budgetAmount))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundColor(.holoTextPlaceholder)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer()
                }
            }

            // 剩余信息
            HStack {
                if status.isOverBudget {
                    Text("已超支 \(formatAmount(abs(status.remainingAmount)))")
                        .font(.holoCaption)
                        .monospacedDigit()
                        .foregroundColor(.holoToolError)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else {
                    Text("剩余 \(formatAmount(status.remainingAmount))")
                        .font(.holoCaption)
                        .monospacedDigit()
                        .foregroundColor(.holoTextSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Text("·")
                    .foregroundColor(.holoTextSecondary)

                Text("\(status.remainingDays)天")
                    .font(.holoCaption)
                    .monospacedDigit()
                    .foregroundColor(.holoTextSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .shadow(color: HoloShadow.card, radius: 4, x: 0, y: 2)
    }

    private var budgetEmptyCard: some View {
        Button {
            gateBudget { showBudgetSettings = true }
        } label: {
            HStack(spacing: HoloSpacing.md) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 20))
                    .foregroundColor(.holoTextSecondary)

                Text("点击设置月度预算")
                    .font(.holoBody)
                    .foregroundColor(.holoTextSecondary)

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.holoTextSecondary)
            }
            .padding(HoloSpacing.md)
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
            .shadow(color: HoloShadow.card, radius: 4, x: 0, y: 2)
        }
    }

    /// 根据进度返回对应颜色
    private func budgetProgressColor(_ progress: Double) -> Color {
        if progress >= 1.0 {
            return .holoError
        } else if progress >= 0.8 {
            return .holoPrimary
        } else if progress >= 0.6 {
            return .holoChart8
        } else {
            return .holoSuccess
        }
    }

    // MARK: - Category Budget Section

    /// 分类预算列表区域
    private var categoryBudgetSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            // 标题行 + 添加按钮
            HStack {
                Text("分类预算")
                    .font(.holoLabel)
                    .foregroundColor(.holoTextSecondary)
                Spacer()
                Button {
                    gateBudget {
                        editingCategoryBudget = nil
                        showCategoryBudgetSheet = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 12))
                        Text("添加")
                            .font(.holoCaption)
                    }
                    .foregroundColor(.holoPrimary)
                }
            }

            if categoryBudgetStatuses.isEmpty {
                // 空状态
                VStack(spacing: HoloSpacing.sm) {
                    Image(systemName: "chart.pie")
                        .font(.system(size: 24))
                        .foregroundColor(.holoTextSecondary.opacity(0.4))
                    Text("暂无分类预算")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, HoloSpacing.lg)
            } else {
                // 分类预算行
                ForEach(categoryBudgetStatuses.filter { $0.budget.isRenderable }, id: \.budget.id) { item in
                    categoryBudgetRow(budget: item.budget, status: item.status)
                }
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
    }

    /// 预算为 Plus 权益：非 Plus 弹付费墙，购买成功后回开原入口；存量预算展示不受影响
    private func gateBudget(_ open: @escaping () -> Void) {
        guard HoloEntitlementState.shared.isPlusActive else {
            HoloPlusActionCoordinator.shared.requirePlus(context: .budget, resume: open)
            return
        }
        open()
    }

    /// 单个分类预算行
    private func categoryBudgetRow(budget: Budget, status: BudgetStatus) -> some View {
        Button {
            gateBudget {
                editingCategoryBudget = budget
                showCategoryBudgetSheet = true
            }
        } label: {
            HStack(spacing: HoloSpacing.md) {
                // 分类图标
                categoryIconForBudget(budget)

                // 名称 + mini 进度条
                VStack(alignment: .leading, spacing: 4) {
                    Text(categoryNameForBudget(budget))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.holoTextPrimary)
                        .lineLimit(1)

                    HoloProgress(value: status.progress, color: budgetProgressColor(status.progress), lineWidth: 4)
                }

                Spacer()

                // 百分比 + 剩余/超支
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(status.progress * 100))%")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(budgetProgressColor(status.progress))
                        .lineLimit(1)
                    if status.isOverBudget {
                        Text("超支 \(NumberFormatter.compactCurrency(abs(status.remainingAmount)))")
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundColor(.holoToolError)
                            .lineLimit(1)
                    } else {
                        Text("剩余 \(NumberFormatter.compactCurrency(status.remainingAmount))")
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundColor(.holoTextSecondary)
                            .lineLimit(1)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }
            .padding(.vertical, HoloSpacing.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .contextMenu {
            Button(role: .destructive) {
                deleteCategoryBudget(budget)
            } label: {
                Label("删除预算", systemImage: "trash")
            }
        }
    }

    /// 分类预算行的分类名称
    private func categoryNameForBudget(_ budget: Budget) -> String {
        guard let catId = budget.categoryId else { return "总预算" }
        return BudgetRepository.shared.findCategory(by: catId)?.name ?? "未知分类"
    }

    /// 分类预算行的分类图标
    private func categoryIconForBudget(_ budget: Budget) -> some View {
        let category = budget.categoryId.flatMap { BudgetRepository.shared.findCategory(by: $0) }
        return CategoryIconBadge(
            iconName: category?.icon ?? "chart.pie",
            color: category?.swiftUIColor ?? .holoTextSecondary,
            diameter: 32
        )
    }

    /// 删除分类预算
    private func deleteCategoryBudget(_ budget: Budget) {
        do {
            try BudgetRepository.shared.deleteBudget(budget)
            HapticManager.success()
            loadData()
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    // MARK: - Credit Card Statement

    /// 信用卡本期账单卡片
    private var creditCardStatementCard: some View {
        // 数据在 loadData() 里取（@State），body 内直接查库会让每次重画都
        // 同步跑一遍 Core Data 查询——页面转场时主线程被占住直接掉帧
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HStack {
                Text("账单信息")
                    .font(.holoLabel)
                    .foregroundColor(.holoTextSecondary)
                Spacer()
                if let cycleRange = creditCycleRange {
                    Text(cycleRangeText(cycleRange))
                        .font(.system(size: 11))
                        .foregroundColor(.holoTextPlaceholder)
                }
            }

            // 账单日和还款日是账户的长期属性，放在详情页常驻展示。
            HStack(spacing: 0) {
                billingDateSummary(label: "账单日", day: account.billingDayInt)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Divider()
                    .frame(height: 30)

                billingDateSummary(label: "还款日", day: account.dueDayInt)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // 本期账单总额
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("¥")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.holoToolError)
                Text(formatAmount(creditStatement.expense))
                    .font(.holoHeroNumber(size: 28))
                    .monospacedDigit()
                    .foregroundColor(.holoTextPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer()
                if canTransferBetweenAccounts {
                    Button {
                        let suggestedAmount: Decimal? = balance < 0
                            ? abs(balance)
                            : (creditStatement.expense > 0 ? creditStatement.expense : nil)
                        transferLaunchRequest = AccountTransferLaunchRequest(
                            presetToAccount: account,
                            presetAmount: suggestedAmount,
                            presetNote: String(localized: "还\(account.name)")
                        )
                    } label: {
                        Text(String(localized: "去还款"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.holoToolAction)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.holoToolAction.opacity(0.10)))
                            .overlay(
                                Capsule().strokeBorder(Color.holoToolAction.opacity(0.5), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("accountDetail.repayButton")
                }
            }

            HStack(spacing: HoloSpacing.md) {
                // 还款日倒计时
                if let days = creditDaysToDue {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("距还款日")
                            .font(.system(size: 11))
                            .foregroundColor(.holoTextSecondary)
                        Text(days > 0 ? "\(days) 天" : days == 0 ? "今天" : "已逾期 \(-days) 天")
                            .font(.system(size: 14, weight: .semibold))
                            .monospacedDigit()
                            .foregroundColor(days < 0 ? .holoError : (days <= 3 ? .holoError : .holoTextPrimary))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }

                // 可用额度
                if let limit = account.creditLimitDecimal {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("可用额度")
                            .font(.system(size: 11))
                            .foregroundColor(.holoTextSecondary)
                        Text(formatAmount(max(limit - creditStatement.expense, 0)))
                            .font(.system(size: 14, weight: .semibold))
                            .monospacedDigit()
                            .foregroundColor(.holoTextPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }

                Spacer(minLength: 4)

                dueReminderQuickControl
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .shadow(color: HoloShadow.card, radius: 4, x: 0, y: 2)
    }

    /// 还款提醒快捷入口：日期没配过 → 铃铛进编辑页先设置；配过 → 开关（免费开第 4 张拨动即弹付费墙）
    private var dueReminderQuickControl: some View {
        HStack(spacing: HoloSpacing.xs) {
            Text("还款提醒")
                .font(.system(size: 11))
                .foregroundColor(.holoTextSecondary)

            if account.billingDayInt == nil || account.dueDayInt == nil {
                Button {
                    showEditSheet = true
                } label: {
                    Image(systemName: "bell.badge")
                        .font(.system(size: 14))
                        .foregroundColor(.holoTextSecondary)
                        .frame(width: 44, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("设置还款提醒"))
            } else {
                Toggle("还款提醒", isOn: Binding(
                    get: { dueReminderOn },
                    set: { setDueReminder($0) }
                ))
                .labelsHidden()
                .tint(.holoPrimary)
            }
        }
    }

    /// 快捷开关落库（走 Repository 通道，保存后自动重排提醒）。
    /// 免费名额已满时不落库，先弹说明（升级由用户主动选择），购买成功后自动开回
    private func setDueReminder(_ enabled: Bool) {
        if enabled && !(entitlementState.isPlusActive || dueReminderQuotaAllows) {
            showDueQuotaAlert = true
            return
        }
        do {
            try FinanceRepository.shared.updateAccount(account, dueReminderEnabled: enabled)
            dueReminderOn = enabled
            if enabled { CreditCardDueReminderScheduler.requestAuthorizationIfNeeded() }
        } catch {
            errorMessage = String(localized: "保存失败：\(error.localizedDescription)")
            showError = true
        }
    }

    /// 展示信用卡的固定账单日期。
    private func billingDateSummary(label: String, day: Int?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(.holoTextSecondary)
            Text(day.map { "每月 \($0) 号" } ?? "未设置")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(day == nil ? .holoTextPlaceholder : .holoTextPrimary)
                .monospacedDigit()
        }
    }

    /// 信用卡当前账单周期范围（按该账户自己的 billingDay）
    private var creditCardCycleRange: (start: Date, end: Date) {
        let billingDay = account.billingDayInt ?? 1
        return BillingCycleCalculator.currentCycleRange(startDay: billingDay, reference: Date())
    }

    private static let cycleDayFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "M/d"
        return fmt
    }()

    /// 账单周期文字描述
    private func cycleRangeText(_ range: (start: Date, end: Date)) -> String {
        // end 是半开区间（次周期起始日），显示前一天作为周期末尾
        let lastDay = Calendar.current.date(byAdding: .second, value: -1, to: range.end) ?? range.end
        return "\(Self.cycleDayFormatter.string(from: range.start)) - \(Self.cycleDayFormatter.string(from: lastDay))"
    }

    /// 距还款日天数（负数=已逾期）
    private func daysUntilRepayment(cycleRange: (start: Date, end: Date)) -> Int? {
        guard let billingDay = account.billingDayInt, let dueDay = account.dueDayInt else { return nil }
        let dueDate = BillingCycleCalculator.dueDate(
            billingDay: billingDay,
            dueDay: dueDay,
            cycleStart: cycleRange.start
        )
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let dueDayStart = cal.startOfDay(for: dueDate)
        return cal.dateComponents([.day], from: today, to: dueDayStart).day ?? 0
    }

    // MARK: - Monthly Stats

    private var monthlyStatsCard: some View {
        VStack(spacing: HoloSpacing.md) {
            Text("本月收支")
                .font(.holoLabel)
                .foregroundColor(.holoTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 0) {
                VStack(spacing: HoloSpacing.xs) {
                    Text("收入")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                    Text(formatAmount(monthlySummary.income))
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.holoSuccess)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                }
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity)

                Divider()
                    .frame(height: 36)

                VStack(spacing: HoloSpacing.xs) {
                    Text("支出")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                    Text(formatAmount(monthlySummary.expense))
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.holoToolError)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                }
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity)

                Divider()
                    .frame(height: 36)

                VStack(spacing: HoloSpacing.xs) {
                    Text("净变动")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                    Text(formatSignedAmount(monthlySummary.net))
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(monthlySummary.net > 0 ? .holoSuccess
                                         : monthlySummary.net < 0 ? .holoToolError
                                         : .holoTextPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                }
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(HoloSpacing.md)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .shadow(color: HoloShadow.card, radius: 4, x: 0, y: 2)
    }

    // MARK: - Transaction List

    private var transactionListSection: some View {
        LazyVStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("交易记录")
                .font(.holoLabel)
                .foregroundColor(.holoTextSecondary)

            if cachedDayGroups.isEmpty {
                VStack(spacing: HoloSpacing.md) {
                    Image(systemName: "receipt")
                        .font(.system(size: 32))
                        .foregroundColor(.holoTextSecondary)
                    Text("暂无交易记录")
                        .font(.holoBody)
                        .foregroundColor(.holoTextSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(HoloSpacing.xl)
                .background(Color.holoCardBackground)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
            } else {
                ForEach(cachedDayGroups) { group in
                    Text(group.dateLabel)
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                        .padding(.leading, HoloSpacing.sm)
                        .padding(.top, group.id == cachedDayGroups.first?.id ? 0 : HoloSpacing.xs)

                    ForEach(group.transactions.renderable, id: \.objectID) { tx in
                        TransactionRowView(
                            transaction: tx,
                            preloadedRefundTotal: .some(cachedRefundTotals[tx.id]),
                            preloadedTransferRecord: .some(tx.transferGroupId.flatMap { cachedTransferRecords[$0] })
                        ) {
                            // 转账笔进专属转账明细页；退款笔进退款编辑层
                            if let gid = tx.transferGroupId {
                                viewingTransferTarget = AccountTransferDetailTarget(id: gid)
                            } else if tx.isRefund {
                                refundEditing = tx
                            } else {
                                editingTransaction = tx
                            }
                        }
                        .contextMenu {
                            Button {
                                HapticManager.light()
                                voiceActionTransactionID = tx.id
                            } label: {
                                Label(String(localized: "对 Holo 说"), systemImage: "mic")
                            }
                            Divider()
                            if let refundOrigin = FinanceRefundOriginState.resolve(for: tx) {
                                switch refundOrigin {
                                case .linked(let summary):
                                    Section(header: Text("关联原消费 · \(FinanceRefundOriginSummary.dateText(summary.date))")) {
                                        Button {
                                            if let original = FinanceRepository.shared.findTransaction(by: summary.transactionID) {
                                                editingTransaction = original
                                            }
                                        } label: {
                                            Label("查看原消费（\(summary.name) · ¥\(summary.amount.formattedAsCurrency())）", systemImage: "arrow.right.circle")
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
                                if let gid = tx.transferGroupId {
                                    viewingTransferTarget = AccountTransferDetailTarget(id: gid)
                                } else if tx.isRefund {
                                    refundEditing = tx
                                } else {
                                    editingTransaction = tx
                                }
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }

                            Button {
                                copyingTransaction = tx
                                copyTargetDate = tx.date
                            } label: {
                                Label("复制", systemImage: "doc.on.doc")
                            }

                            if tx.transactionType == .expense && !tx.isInstallment && !tx.isRefund {
                                Button {
                                    refundTarget = tx
                                } label: {
                                    Label("记退款", systemImage: "arrow.uturn.backward")
                                }
                            }

                            Button(role: .destructive) {
                                transactionToDelete = tx
                                if tx.isInstallment {
                                    showInstallmentDeleteOptions = true
                                } else {
                                    showDeleteTransactionConfirm = true
                                }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func loadData() {
        guard account.isRenderable else { return }
        canTransferBetweenAccounts = FinanceRepository.shared.getAccounts(includeArchived: false).count >= 2
        balance = FinanceRepository.shared.getAccountBalance(account)
        reconciliationStatus = FinanceRepository.shared.getReconciliationStatus(account)
        monthlySummary = FinanceRepository.shared.getAccountMonthlySummary(
            accountId: account.id,
            month: Date()
        )
        let fetched = FinanceRepository.shared.getAccountTransactions(accountId: account.id)
        transactions = fetched
        cachedDayGroups = Self.buildDayGroups(from: fetched)
        let expenseIDs = fetched.compactMap { ($0.transactionType == .expense && !$0.isRefund && !$0.isTransfer) ? $0.id : nil }
        cachedRefundTotals = FinanceRepository.shared.fetchRefundTotalsByOriginalID(expenseIDs)
        let transferGroupIDs = fetched.compactMap(\.transferGroupId)
        cachedTransferRecords = FinanceRepository.shared.fetchTransferRecordsByGroupId(transferGroupIDs)

        // 信用卡账单信息（一次取好，body 只读状态）
        if account.accountType.isCreditCard {
            let range = creditCardCycleRange
            creditCycleRange = range
            creditStatement = FinanceRepository.shared.getAccountSummary(
                accountId: account.id,
                from: range.start,
                to: range.end
            )
            creditDaysToDue = daysUntilRepayment(cycleRange: range)
            dueReminderOn = account.dueReminderEnabled
            dueReminderQuotaAllows = CreditCardDueReminderScheduler.freeQuotaAllows(for: account)
        } else {
            creditCycleRange = nil
            creditDaysToDue = nil
        }

        budgetStatus = BudgetRepository.shared.computeTotalBudgetStatus(
            forAccount: account.id,
            period: .month
        )

        // 加载分类预算
        let categoryBudgets = BudgetRepository.shared.getCategoryBudgets(forAccount: account.id)
        categoryBudgetStatuses = categoryBudgets.compactMap { budget in
            guard let status = BudgetRepository.shared.computeBudgetStatus(budget: budget) else {
                return nil
            }
            return (budget, status)
        }
    }
}

private struct AccountTransactionDayGroup: Identifiable {
    let date: Date
    let dateLabel: String
    let transactions: [Transaction]
    var id: Date { date }
}

private extension AccountDetailView {
    static let currencyFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    func formatAmount(_ amount: Decimal) -> String {
        Self.currencyFormatter.string(from: NSDecimalNumber(decimal: abs(amount))) ?? "¥0.00"
    }

    /// 带符号金额：净变动、账户余额这类「方向即信息」的数值必须保留负号，
    /// 否则 -¥592 的欠款会被读成 ¥592 的存款
    func formatSignedAmount(_ amount: Decimal) -> String {
        amount < 0 ? "-\(formatAmount(amount))" : formatAmount(amount)
    }

    /// 同年分组标题：「8月22日 星期六」
    static let sameYearDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()

    /// 跨年分组标题：「2027年1月5日 星期二」，不带年份会分不清归属年份
    static let crossYearDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 EEEE"
        return formatter
    }()

    static func formatDate(_ date: Date, currentYear: Int, calendar: Calendar) -> String {
        if calendar.component(.year, from: date) == currentYear {
            return sameYearDateFormatter.string(from: date)
        }
        return crossYearDateFormatter.string(from: date)
    }

    static func buildDayGroups(from transactions: [Transaction]) -> [AccountTransactionDayGroup] {
        let calendar = Calendar.current
        let currentYear = calendar.component(.year, from: Date())
        var groups: [Date: [Transaction]] = [:]
        for tx in transactions {
            let key = calendar.startOfDay(for: tx.date)
            groups[key, default: []].append(tx)
        }
        return groups.keys.sorted(by: >).compactMap { date in
            guard let dayTxns = groups[date], !dayTxns.isEmpty else { return nil }
            return AccountTransactionDayGroup(
                date: date,
                dateLabel: formatDate(date, currentYear: currentYear, calendar: calendar),
                transactions: dayTxns
            )
        }
    }

    // MARK: - 交易编辑/删除/复制

    /// 删除单笔交易
    func deleteTransaction(_ transaction: Transaction) {
        Task {
            do {
                try await FinanceRepository.shared.deleteTransaction(transaction)
                loadData()
            } catch {
                errorMessage = "删除失败：\(error.localizedDescription)"
                showError = true
            }
            transactionToDelete = nil
            showInstallmentDeleteOptions = false
        }
    }

    /// 删除整个分期组
    func deleteInstallmentGroup(_ groupId: UUID) {
        Task {
            do {
                try await FinanceRepository.shared.deleteInstallmentGroup(groupId: groupId)
                loadData()
            } catch {
                errorMessage = "删除失败：\(error.localizedDescription)"
                showError = true
            }
            transactionToDelete = nil
            showInstallmentDeleteOptions = false
        }
    }

    /// 复制交易到指定日期
    func performCopyTransaction(_ original: Transaction, targetDate: Date) {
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
                loadData()
            } catch {
                errorMessage = "复制失败：\(error.localizedDescription)"
                showError = true
            }
        }
    }
}

#if os(macOS)
private extension AccountDetailView {
    enum MacAccountDetailSheet: Identifiable {
        case editAccount
        case adjustBalance
        case editFromReconcile(Account)
        case budgetSettings
        case categoryBudget
        case editTransaction(Transaction)
        case refundTarget(Transaction)
        case refundEditing(Transaction)
        case copyTransaction(Transaction)
        case transfer(AccountTransferLaunchRequest)
        case transferDetail(UUID)

        var id: String {
            switch self {
            case .editAccount: return "editAccount"
            case .adjustBalance: return "adjustBalance"
            case .editFromReconcile(let a): return "reconcileEdit-\(a.safeObjectIdentifier)"
            case .budgetSettings: return "budgetSettings"
            case .categoryBudget: return "categoryBudget"
            case .editTransaction(let tx): return "editTx-\(tx.safeObjectIdentifier)"
            case .refundTarget(let tx): return "refund-\(tx.safeObjectIdentifier)"
            case .refundEditing(let tx): return "refundEdit-\(tx.safeObjectIdentifier)"
            case .copyTransaction(let tx): return "copyTx-\(tx.safeObjectIdentifier)"
            case .transfer(let req): return "transfer-\(req.id.uuidString)"
            case .transferDetail(let gid): return "transferDetail-\(gid.uuidString)"
            }
        }
    }

    var macUnifiedSheetBinding: Binding<MacAccountDetailSheet?> {
        Binding(
            get: {
                if showEditSheet { return .editAccount }
                if showAdjustBalance { return .adjustBalance }
                if let a = editingFromReconcile { return .editFromReconcile(a) }
                if showBudgetSettings { return .budgetSettings }
                if showCategoryBudgetSheet { return .categoryBudget }
                if let tx = editingTransaction { return .editTransaction(tx) }
                if let tx = refundTarget { return .refundTarget(tx) }
                if let tx = refundEditing { return .refundEditing(tx) }
                if let tx = copyingTransaction { return .copyTransaction(tx) }
                if let req = transferLaunchRequest { return .transfer(req) }
                if let target = viewingTransferTarget { return .transferDetail(target.id) }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showEditSheet { showEditSheet = false; return }
                if showAdjustBalance { showAdjustBalance = false; return }
                if editingFromReconcile != nil { editingFromReconcile = nil; return }
                if showBudgetSettings { showBudgetSettings = false; return }
                if showCategoryBudgetSheet { showCategoryBudgetSheet = false; return }
                if editingTransaction != nil { editingTransaction = nil; return }
                if refundTarget != nil { refundTarget = nil; return }
                if refundEditing != nil { refundEditing = nil; return }
                if copyingTransaction != nil { copyingTransaction = nil; return }
                if transferLaunchRequest != nil { transferLaunchRequest = nil; return }
                if viewingTransferTarget != nil { viewingTransferTarget = nil; return }
            }
        )
    }

    @ViewBuilder
    func macUnifiedSheetContent(_ sheet: MacAccountDetailSheet) -> some View {
        switch sheet {
        case .editAccount:
            AddAccountSheet(mode: .edit(account)) { _ in loadData() }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 480, idealHeight: 560)
        case .adjustBalance:
            ReconcileSheet(
                account: account,
                onEditInitialBalance: { target in
                    showAdjustBalance = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { editingFromReconcile = target }
                },
                onComplete: { loadData() }
            )
            .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 440, idealHeight: 520)
        case .editFromReconcile(let target):
            AddAccountSheet(mode: .edit(target)) { _ in loadData() }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 480, idealHeight: 560)
        case .budgetSettings:
            BudgetSettingsSheet(account: account, existingBudget: budgetStatus?.budget) { loadData() }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .categoryBudget:
            BudgetSettingsSheet(account: account, existingBudget: editingCategoryBudget, initialMode: .category) {
                loadData()
                editingCategoryBudget = nil
            }
            .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .editTransaction(let transaction):
            AddTransactionSheet(editingTransaction: transaction) { _ in loadData() }
                .holoMacSheetContainer(minWidth: 500, idealWidth: 560, minHeight: 540, idealHeight: 640)
        case .refundTarget(let original):
            RefundEntrySheet(original: original)
                .onDisappear { loadData() }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .refundEditing(let refund):
            RefundEntrySheet(
                original: refund.refundOfTransactionId.flatMap { FinanceRepository.shared.findTransaction(by: $0) } ?? refund,
                editingRefund: refund
            )
            .onDisappear { loadData() }
            .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .copyTransaction(let tx):
            NavigationStack {
                DatePicker("", selection: $copyTargetDate, displayedComponents: [.date])
                    .datePickerStyle(.graphical)
                    .environment(\.locale, SeedLanguage.current.displayLocale)
                    .padding(.horizontal, HoloSpacing.lg)
                    .navigationTitle("复制到")
                    // Mac：纸本弹层头（✕ = 原「取消」，右侧「确认」）
                    .holoMacSheetHeader(
                        String(localized: "复制到"),
                        onClose: { copyingTransaction = nil }
                    ) {
                        HoloMacSheetPrimaryButton(title: String(localized: "确认")) {
                            performCopyTransaction(tx, targetDate: copyTargetDate)
                            copyingTransaction = nil
                        }
                    }
            }
            .holoMacSheetContainer(minWidth: 400, idealWidth: 440, minHeight: 400, idealHeight: 460)
        case .transfer(let request):
            AccountTransferSheet(request: request) { loadData() }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 560, idealHeight: 680)
        case .transferDetail(let groupId):
            AccountTransferDetailSheet(groupId: groupId) { loadData() }
                .holoMacSheetContainer(minWidth: 440, idealWidth: 480, minHeight: 440, idealHeight: 520)
        }
    }
}
#endif
