//
//  AccountListView.swift
//  Holo
//
//  账户总览页 - 财务模块底部第 1 个 Tab
//  净资产卡 + 全部账户平铺列表（点行进详情、长按弹出管理菜单）
//  【1.0.1 改版】收起卡堆拟物形式，回归信息密度优先的列表骨架：
//  一屏看全所有账户，点哪进哪，无翻卡、无置顶、无屏中空白。
//

import SwiftUI

extension Account: Identifiable {}

// MARK: - 列表行数据

/// 账户列表一行需要的数据（余额在父视图统一取数，避免行内反复查询）
struct AccountRowItem: Identifiable {
    /// 列表行对账徽标：只显示两态（已对平/需重对），「从未对账」不显示避免列表噪音
    enum ReconcileBadge {
        case none
        case ok
        case needsRecheck
    }

    let id: UUID
    let account: Account
    let balance: Decimal
    var reconcileBadge: ReconcileBadge = .none

    init(account: Account, balance: Decimal, reconcileBadge: ReconcileBadge = .none) {
        // 创建行快照时固化 UUID，禁止在 Identifiable.id 中动态读取 account.id（删除瞬间会触发 SIGTRAP）
        self.id = account.id
        self.account = account
        self.balance = balance
        self.reconcileBadge = reconcileBadge
    }

    /// 信用卡余额为负（欠款），行内语义「已用额度」取其绝对值
    var outstanding: Decimal? {
        guard account.accountType.isCreditCard, balance < 0 else { return nil }
        return -balance
    }

    /// 普通账户余额为负 = 负债状态，与净资产卡「总负债」同一口径
    var isDebt: Bool {
        !account.accountType.isCreditCard && balance < 0
    }
}

// MARK: - 页面模式

/// 账户页顶部「账户 | 项目」切换（项目 = 跨分类/跨账户聚合支出的观察维度）
enum AccountPageMode: CaseIterable {
    case accounts
    case projects
}

// MARK: - AccountListView

struct AccountListView: View {

    /// 返回上一级（与其他 Tab 一致的返回交互）
    let onBack: () -> Void

    /// 外部（模块级 FAB）请求新增账户：置 true 时本视图自己弹「新建账户」，
    /// 保存后走自身的 loadData 刷新；消费完立即复位
    @Binding var externalAddRequest: Bool

    @State private var pageMode: AccountPageMode = .accounts
    @State private var items: [AccountRowItem] = []
    @State private var archivedItems: [AccountRowItem] = []
    @State private var netWorthData: (assets: Decimal, liabilities: Decimal, netWorth: Decimal) = (0, 0, 0)

    @State private var detailAccount: Account?
    @State private var showDetail = false
    @State private var showAddAccount = false
    @State private var showAddProject = false
    @State private var editingAccount: Account?
    @State private var adjustingAccount: Account?
    /// 账户间转账启动请求（净资产卡「账户转账」或信用卡行「去还款」）
    @State private var transferLaunchRequest: AccountTransferLaunchRequest?

    @State private var errorMessage: String?
    @State private var showError = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // macOS：页签名在窗口工具栏的分段控件里；「添加」进窗口工具栏，页内不占标题行
                #if os(macOS)
                Color.clear
                    .frame(width: 0, height: 0)
                    .holoMacHeaderTrailing(token: "finance.accounts.\(pageMode == .accounts ? "accounts" : "projects")") {
                        HoloMacHeaderIconButton(
                            systemName: "plus",
                            title: pageMode == .accounts ? String(localized: "添加账户") : String(localized: "新建项目"),
                            accessibilityId: pageMode == .accounts ? "finance.addAccount" : "finance.addProject"
                        ) {
                            if pageMode == .accounts {
                                showAddAccount = true
                            } else {
                                showAddProject = true
                            }
                        }
                    }
                #else
                HoloPageHeader(
                    title: pageMode == .accounts ? String(localized: "账户") : String(localized: "项目"),
                    style: .compact,
                    onBack: onBack
                ) {
                    FinanceHeaderAddButton(
                        accessibilityLabelText: pageMode == .accounts ? "添加账户" : "新建项目",
                        accessibilityId: pageMode == .accounts ? "finance.addAccount" : "finance.addProject"
                    ) {
                        if pageMode == .accounts {
                            showAddAccount = true
                        } else {
                            showAddProject = true
                        }
                    }
                }
                #endif

                pageSwitcher
                    .holoDashboardColumn()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: HoloSpacing.md) {
                        switch pageMode {
                        case .accounts:
                            accountsContent
                        case .projects:
                            FinanceProjectListView(showAddProject: $showAddProject)
                        }
                    }
                    #if os(macOS)
                    // Mac：与财务其它页签同一左缘（= 顶栏页签的 20pt）
                    .padding(.horizontal, HoloSpacing.page)
                    #else
                    .padding(.horizontal, HoloSpacing.lg)
                    #endif
                    .padding(.top, HoloSpacing.xs)
                    #if os(macOS)
                    .padding(.bottom, 36)
                    #endif
                    .holoDashboardColumn()
                }
            }
            // 背景贯穿到导航栏/状态栏后面，避免玻璃导航栏下露出黑底
            .background(Color.holoBackground.ignoresSafeArea())
            #if !os(macOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: 88)
            }
            #endif
            #if canImport(UIKit)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .swipeBackToDismiss(isResidentScreenRoot: true) { onBack() }
            .navigationDestination(isPresented: $showDetail) {
                if let account = detailAccount.renderable {
                    AccountDetailView(account: account)
                }
            }
            #if os(macOS)
            .sheet(item: macUnifiedSheetBinding) { sheet in
                macUnifiedSheetContent(sheet)
                    .buttonStyle(.plain)
            }
            #else
            .sheet(isPresented: $showAddAccount) {
                AddAccountSheet(mode: .create) { _ in loadData() }
                    .holoSheetWidth(.form)
            }
            .sheet(isPresented: $showAddProject) {
                AddProjectSheet(mode: .create) { }
                    .holoSheetWidth(.form)
            }
            .sheet(item: $editingAccount) { account in
                AddAccountSheet(mode: .edit(account)) { _ in loadData() }
                    .holoSheetWidth(.form)
            }
            .sheet(item: $adjustingAccount) { account in
                ReconcileSheet(
                    account: account,
                    onEditInitialBalance: { target in
                        // 复用既有编辑 sheet：期初字段在编辑模式已放开
                        editingAccount = target
                    },
                    onComplete: { loadData() }
                )
                .holoSheetWidth(.form)
            }
            .sheet(item: $transferLaunchRequest) { request in
                AccountTransferSheet(request: request) {
                    loadData()
                }
                .holoSheetWidth(.form)
            }
            #endif
            .alert("操作失败", isPresented: $showError) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "未知错误")
            }
            .onAppear { loadData() }
            // 从账户详情返回后刷新（详情内可能改了余额/归档/删除）
            .onChange(of: showDetail) { _, showing in
                if !showing {
                    detailAccount = nil
                    loadData()
                }
            }
            // 详情页惰性删除发生在 onDisappear（晚于 showDetail 变 false），
            // 必须监听数据变更通知及时刷新列表，绝不残留已删账户
            .onReceive(NotificationCenter.default.publisher(for: .financeDataDidChange)) { _ in
                loadData()
            }
            // 模块级 FAB（账户页签）请求新增：按当前子页签分流到账户或项目表单
            .onChange(of: externalAddRequest) { _, requested in
                guard requested else { return }
                externalAddRequest = false
                if pageMode == .accounts {
                    showAddAccount = true
                } else {
                    showAddProject = true
                }
            }
        }
    }

    #if os(macOS)
    private enum MacAccountListSheet: Identifiable {
        case addAccount
        case addProject
        case editAccount(Account)
        case adjustAccount(Account)
        case transfer(AccountTransferLaunchRequest)

        var id: String {
            switch self {
            case .addAccount: return "addAccount"
            case .addProject: return "addProject"
            case .editAccount(let a): return "edit-\(a.safeObjectIdentifier)"
            case .adjustAccount(let a): return "adjust-\(a.safeObjectIdentifier)"
            case .transfer(let req): return "transfer-\(req.id.uuidString)"
            }
        }
    }

    private var macUnifiedSheetBinding: Binding<MacAccountListSheet?> {
        Binding(
            get: {
                if showAddAccount { return .addAccount }
                if showAddProject { return .addProject }
                if let a = editingAccount { return .editAccount(a) }
                if let a = adjustingAccount { return .adjustAccount(a) }
                if let req = transferLaunchRequest { return .transfer(req) }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showAddAccount { showAddAccount = false; return }
                if showAddProject { showAddProject = false; return }
                if editingAccount != nil { editingAccount = nil; return }
                if adjustingAccount != nil { adjustingAccount = nil; return }
                if transferLaunchRequest != nil { transferLaunchRequest = nil; return }
            }
        )
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacAccountListSheet) -> some View {
        switch sheet {
        case .addAccount:
            AddAccountSheet(mode: .create) { _ in loadData() }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 480, idealHeight: 560)
        case .addProject:
            AddProjectSheet(mode: .create) { }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 460, idealHeight: 540)
        case .editAccount(let account):
            AddAccountSheet(mode: .edit(account)) { _ in loadData() }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 480, idealHeight: 560)
        case .adjustAccount(let account):
            ReconcileSheet(
                account: account,
                onEditInitialBalance: { target in
                    adjustingAccount = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { editingAccount = target }
                },
                onComplete: { loadData() }
            )
            .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 440, idealHeight: 520)
        case .transfer(let request):
            AccountTransferSheet(request: request) { loadData() }
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 560, idealHeight: 680)
        }
    }
    #endif

    // MARK: - 页面切换条（账户 | 项目，与分析页下划线 Tab 同款样式）

    @ViewBuilder
    private var pageSwitcher: some View {
        #if os(macOS)
        // Mac：与任务/习惯/固定支出统一的胶囊分段（原橙色下划线仅 iOS 保留）
        FocusSegmented(
            items: [(AccountPageMode.accounts, String(localized: "账户")),
                    (AccountPageMode.projects, String(localized: "项目"))],
            selection: $pageMode
        )
        .frame(maxWidth: 260)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HoloSpacing.page)
        .padding(.vertical, HoloSpacing.xs)
        #else
        iosPageSwitcher
        #endif
    }

    private var iosPageSwitcher: some View {
        HStack(spacing: 0) {
            ForEach(AccountPageMode.allCases, id: \.hashValue) { mode in
                Button {
                    withAnimation(HoloAnimation.standard) {
                        pageMode = mode
                    }
                } label: {
                    Text(mode == .accounts ? "账户" : "项目")
                        .font(.system(size: 14))
                        .fontWeight(pageMode == mode ? .semibold : .medium)
                        .foregroundColor(pageMode == mode ? .holoPrimary : .holoTextSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            VStack {
                                Spacer()
                                Rectangle()
                                    .fill(pageMode == mode ? Color.holoPrimary : Color.clear)
                                    .frame(height: 2)
                            }
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode == .accounts ? "账户" : "项目")
                .accessibilityIdentifier(mode == .accounts ? "finance.tab.accounts" : "finance.tab.projects")
            }
        }
        .padding(.horizontal, HoloSpacing.lg)
    }

    // MARK: - 账户侧内容（净资产卡 + 账户列表）

    @ViewBuilder
    private var accountsContent: some View {
        #if os(macOS)
        // Mac 宽窗口：净资产卡在左、账户列表在右；窄于 880pt 自动退回单栏
        HoloMacTwoColumn(spacing: HoloSpacing.lg) {
            netWorthCard
        } right: {
            VStack(spacing: HoloSpacing.md) {
                if items.isEmpty {
                    emptyStateView
                } else {
                    accountListSection
                }
                if !archivedItems.isEmpty {
                    archivedSection
                }
            }
        }
        #else
        netWorthCard

        if items.isEmpty {
            emptyStateView
        } else {
            accountListSection
        }

        if !archivedItems.isEmpty {
            archivedSection
        }
        #endif
    }

    // MARK: - 净资产卡（暖深褐材质 + 品牌橙负债比例条）

    private var netWorthCard: some View {
        VStack(spacing: HoloSpacing.md) {
            HStack(alignment: .center) {
                Text("总净资产 · NET WORTH")
                    .font(.system(size: 11, weight: .medium))
                    .tracking(1.1)
                    .foregroundColor(Color(hex: "#F0C9A8"))

                Spacer()

                // 克制入口：仅当拥有 2 个及以上活跃账户时展示「账户转账」
                if items.count >= 2 {
                    Button {
                        transferLaunchRequest = AccountTransferLaunchRequest()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 10.5, weight: .medium))
                            Text(String(localized: "账户转账"))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .overlay(
                            Capsule().strokeBorder(Color.white.opacity(0.26), lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("accounts.transferButton")
                }
            }

            Text(formatAmount(netWorthData.netWorth))
                .font(.holoHeroNumber(size: 31))
                .foregroundColor(netWorthData.netWorth >= 0 ? Color(hex: "#FFE8D5") : AccountCardMaterial.debtColor)
                .contentTransition(.numericText())
                .animation(HoloAnimation.smooth, value: netWorthData.netWorth)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: HoloSpacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("总资产 ASSETS")
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(hex: "#F0C9A8"))
                        .lineLimit(1)
                    Text(formatAmount(netWorthData.assets))
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(Color(hex: "#7EE2A8"))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .contentTransition(.numericText())
                        .animation(HoloAnimation.smooth, value: netWorthData.assets)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("总负债 LIABILITIES")
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(hex: "#F0C9A8"))
                        .lineLimit(1)
                    Text(formatAmount(netWorthData.liabilities))
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(AccountCardMaterial.debtColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .contentTransition(.numericText())
                        .animation(HoloAnimation.smooth, value: netWorthData.liabilities)
                }
            }

            // 资产/负债比例条：暖绿 vs 品牌橙
            HoloProportionBar(segments: [
                .init(id: "assets", label: "资产占比", weight: Double(assetRatio), color: .holoSuccess),
                .init(id: "debt", label: "负债占比", weight: Double(1 - assetRatio), color: .holoPrimary)
            ], height: 3)
        }
        .padding(20)
        .modifier(AccountCardMaterial(palette: netWorthPalette, isCurrent: false))
        .overlay(
            RoundedRectangle(cornerRadius: AccountCardMaterial.cornerRadius, style: .continuous)
                .strokeBorder(Color(hex: "#FED7AA").opacity(0.38), lineWidth: 1)
        )
    }

    private var netWorthPalette: AccountCardPalette {
        AccountCardPalette(
            c1: Color(hex: "#1C1614"),
            c2: Color(hex: "#2A1B15"),
            c3: Color(hex: "#321E18"),
            accent: .holoPrimaryDark
        )
    }

    private var assetRatio: CGFloat {
        let total = netWorthData.assets + netWorthData.liabilities
        guard total > 0 else { return 1 }
        let ratio = NSDecimalNumber(decimal: netWorthData.assets / total).doubleValue
        return min(max(CGFloat(ratio), 0), 1)
    }

    // MARK: - 账户列表（单卡容器，N 行平铺）

    private var accountListSection: some View {
        let renderableItems = items.filter { $0.account.isRenderable }
        return VStack(spacing: 0) {
            ForEach(renderableItems) { item in
                accountRow(item: item, isArchived: false)
                if item.id != renderableItems.last?.id {
                    Divider()
                        .background(Color.holoDivider.opacity(0.55))
                        .padding(.leading, 68)
                }
            }
        }
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.lg)
                .strokeBorder(Color.holoDivider.opacity(0.4), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.05), radius: 10, y: 4)
    }

    // MARK: 已归档账户（不计入净资产）

    @ViewBuilder
    private var archivedSection: some View {
        let renderableArchived = archivedItems.filter { $0.account.isRenderable }
        VStack(spacing: 0) {
            Text("已归档 · \(renderableArchived.count) 个（不计入净资产）")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.holoTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 4)

            ForEach(renderableArchived) { item in
                accountRow(item: item, isArchived: true)
                if item.id != renderableArchived.last?.id {
                    Divider()
                        .background(Color.holoDivider.opacity(0.55))
                        .padding(.leading, 68)
                }
            }
        }
        .background(Color.holoCardBackground.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.lg)
                .strokeBorder(Color.holoDivider.opacity(0.4), lineWidth: 0.5)
        )
    }

    // MARK: 账户行

    private func accountRow(item: AccountRowItem, isArchived: Bool) -> some View {
        let palette = AccountCardPalette.palette(for: item.account)
        return VStack(spacing: 0) {
            Button {
                detailAccount = item.account
                showDetail = true
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(palette.accent.opacity(0.16))
                        Image(systemName: item.account.icon)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(palette.accent)
                    }
                    .frame(width: 40, height: 40)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.accent.opacity(0.25), lineWidth: 0.5)
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.account.name)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.holoTextPrimary)
                                .lineLimit(1)
                            if item.account.isDefault && !isArchived {
                                Text("默认")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundColor(.holoToolWarning)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.holoPrimary.opacity(0.10)))
                            }
                            if isArchived {
                                Text("已归档")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundColor(.holoTextSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.holoGlassBackground))
                            }
                        }
                        HStack(spacing: 4) {
                            Text("\(item.account.accountType.displayName) · \(item.account.accountType.englishLabel)")
                                .font(.system(size: 11))
                                .foregroundColor(.holoTextSecondary)
                            switch item.reconcileBadge {
                            case .none:
                                EmptyView()
                            case .ok:
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 9))
                                    .foregroundColor(.holoSuccess)
                                    .accessibilityHidden(true)
                            case .needsRecheck:
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 9))
                                    .foregroundColor(.holoToolError)
                                    .accessibilityHidden(true)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(displayAmount(for: item))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(rowAmountColor(for: item))
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                        Text(rowAmountLabel(for: item))
                            .font(.system(size: 9.5))
                            .tracking(0.6)
                            .foregroundColor(.holoTextSecondary)
                            .lineLimit(1)
                    }
                    .layoutPriority(1)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if isArchived {
                    Button {
                        FinanceRepository.shared.unarchiveAccount(item.account)
                        HapticManager.light()
                        HoloToastCenter.shared.show(String(localized: "已恢复「\(item.account.name)」"), type: .success)
                        loadData()
                    } label: {
                        Label("取消归档", systemImage: "arrow.uturn.backward")
                    }
                } else {
                    if items.count >= 2 {
                        if item.account.accountType.isCreditCard {
                            Button {
                                transferLaunchRequest = AccountTransferLaunchRequest(
                                    presetToAccount: item.account,
                                    presetAmount: item.outstanding,
                                    presetNote: String(localized: "还\(item.account.name)")
                                )
                            } label: {
                                Label(String(localized: "去还款"), systemImage: "arrow.left.arrow.right")
                            }
                        } else {
                            Button {
                                transferLaunchRequest = AccountTransferLaunchRequest(
                                    presetFromAccount: item.account
                                )
                            } label: {
                                Label(String(localized: "发起转账"), systemImage: "arrow.left.arrow.right")
                            }
                        }
                    }
                    Button { editingAccount = item.account } label: {
                        Label("编辑账户", systemImage: "pencil")
                    }
                    Button { adjustingAccount = item.account } label: {
                        Label("对账", systemImage: "checkmark.seal")
                    }
                    if item.account.isDefault {
                        Label("设为默认（当前默认）", systemImage: "star.fill")
                    } else {
                        Button {
                            FinanceRepository.shared.setDefaultAccount(item.account)
                            HapticManager.light()
                            HoloToastCenter.shared.show(String(localized: "已将「\(item.account.name)」设为默认账户"), type: .success)
                            loadData()
                        } label: {
                            Label("设为默认", systemImage: "star")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        do {
                            try FinanceRepository.shared.archiveAccount(item.account)
                            HapticManager.light()
                            HoloToastCenter.shared.show(String(localized: "已归档「\(item.account.name)」，可在已归档列表随时恢复"), type: .info)
                            loadData()
                        } catch {
                            errorMessage = String(localized: "归档失败，请稍后重试")
                            showError = true
                        }
                    } label: {
                        Label("归档账户", systemImage: "archivebox")
                    }
                }
            }

            if item.isDebt && item.outstanding == nil && !isArchived {
                Divider()
                    .background(Color.holoDivider.opacity(0.55))
                    .padding(.leading, 68)
                Button {
                    adjustingAccount = item.account
                } label: {
                    HStack(spacing: 6) {
                        Text("余额为负，可核对期初余额")
                            .font(.system(size: 11.5))
                            .foregroundColor(.holoToolTextSecondary)
                        Spacer(minLength: 8)
                        HStack(spacing: 2) {
                            Text("去对账")
                                .font(.system(size: 11.5, weight: .semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundColor(.holoToolAction)
                    }
                    .padding(.leading, 68)
                    .padding(.trailing, 16)
                    .padding(.vertical, 8)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 行内金额：信用卡欠款显示「已用额度」，普通负余额显示「负债」
    private func displayAmount(for item: AccountRowItem) -> String {
        if let outstanding = item.outstanding {
            return "¥\(AccountCardFormat.amount(outstanding))"
        }
        return AccountCardFormat.prefixed(item.balance)
    }

    private func rowAmountLabel(for item: AccountRowItem) -> String {
        if item.outstanding != nil { return "已用额度" }
        return item.isDebt ? "负债" : "当前余额"
    }

    private func rowAmountColor(for item: AccountRowItem) -> Color {
        (item.isDebt || item.outstanding != nil) ? .holoToolError : .holoTextPrimary
    }

    // MARK: - 空状态

    private var emptyStateView: some View {
        VStack(spacing: HoloSpacing.md) {
            Image(systemName: "wallet.pass")
                .font(.system(size: 56, weight: .light))
                .foregroundColor(.holoTextSecondary.opacity(0.5))

            Text("还没有账户")
                .font(.holoBody)
                .foregroundColor(.holoTextSecondary)

            Button {
                showAddAccount = true
            } label: {
                Text("添加第一个账户")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.holoPrimary))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    // MARK: - 数据

    private func loadData() {
        let all = FinanceRepository.shared.getAccounts(includeArchived: true).renderable
        let activeRows = all.filter { !$0.isArchived }.map { account in
            AccountRowItem(
                account: account,
                balance: FinanceRepository.shared.getAccountBalance(account),
                reconcileBadge: reconcileBadge(for: account)
            )
        }
        items = activeRows
        archivedItems = all.filter { $0.isArchived }.map { account in
            AccountRowItem(
                account: account,
                balance: FinanceRepository.shared.getAccountBalance(account)
            )
        }
        var totalAssets: Decimal = 0
        var totalLiabilities: Decimal = 0
        for row in activeRows {
            if row.balance >= 0 {
                totalAssets += row.balance
            } else {
                totalLiabilities += abs(row.balance)
            }
        }
        netWorthData = (totalAssets, totalLiabilities, totalAssets - totalLiabilities)
    }

    private func reconcileBadge(for account: Account) -> AccountRowItem.ReconcileBadge {
        switch FinanceRepository.shared.getReconciliationStatus(account) {
        case .neverReconciled:
            return .none
        case .reconciled, .reconciledWithActivity:
            return .ok
        case .broken:
            return .needsRecheck
        }
    }

    private static let currencyFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    private func formatAmount(_ amount: Decimal) -> String {
        Self.currencyFormatter.string(from: NSDecimalNumber(decimal: amount)) ?? "¥0.00"
    }
}
