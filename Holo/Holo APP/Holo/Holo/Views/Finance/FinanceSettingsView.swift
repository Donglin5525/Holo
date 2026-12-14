//
//  FinanceSettingsView.swift
//  Holo
//
//  财务设置视图（2026-09-19 重设计：全区块收敛到 HoloSettingsSection 统一卡片语言）
//

import SwiftUI

struct FinanceSettingsView: View {
    let onBack: () -> Void
    @ObservedObject private var displaySettings = FinanceDisplaySettings.shared
    @ObservedObject private var periodSettings = FinancePeriodSettings.shared
    @ObservedObject private var budgetSettings = FinanceBudgetSettings.shared
    @State private var showClearFinanceSheet = false
    /// 图片自动记账待复核数量（§11 角标）
    @State private var receiptDraftCount = 0
    /// AI 分类记忆条数（财务设置置顶分组展示）
    @State private var learnedMappingCount = 0
    /// 严格预算模式首次开启说明弹层（2026-09-27 方案一期：规则透明化）
    @State private var showStrictModeIntro = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
            // macOS：页签名在窗口工具栏的分段控件里，页内不占标题行
            #if os(macOS)
            Color.clear.frame(width: 0, height: 0)
            #else
            HoloPageHeader(title: String(localized: "设置"), style: .compact, onBack: onBack)
            #endif

            ScrollView(showsIndicators: false) {
                Group {
                #if os(macOS)
                // Mac 宽窗口：设置分两列并排（常用在左、数据与危险区在右）；窄窗自动退回单栏
                HoloMacTwoColumn(spacing: HoloSpacing.xl) {
                    VStack(spacing: HoloSpacing.xl) {
                        categorySection
                        strictBudgetSection
                        billingCycleSection
                    }
                } right: {
                    VStack(spacing: HoloSpacing.xl) {
                        displaySection
                        ImportExportView()
                        clearDataSection
                    }
                }
                #else
                VStack(spacing: HoloSpacing.xl) {
                    // 排序原则：干活的入口在上（分类管理/图片记账为最高频）、
                    // 设一次不太动的开关居中、危险区永远垫底（2026-10-06 东林反馈重排）

                    // 分类管理（最高频，置顶）
                    categorySection

                    // 图片自动记账（Mac 版无截图记账能力，仅 iOS/iPadOS 展示）
                    #if !os(macOS)
                    automationSection
                    #endif

                    // 预算模块
                    strictBudgetSection

                    // 记账周期模块
                    billingCycleSection

                    // 显示设置模块
                    displaySection

                    // 数据导入导出模块
                    ImportExportView()

                    // 危险区：清空财务数据（进 30 天回收站，设置-数据管理-最近删除可恢复）
                    clearDataSection
                }
                #endif
                }
                .padding(.top, HoloSpacing.md)
                #if os(macOS)
                .padding(.bottom, 36)
                #else
                .padding(.bottom, 100)
                #endif
                .holoDashboardColumn()
            }
        }
        .background(Color.holoToolBackground)
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        }
        .sheet(isPresented: $showStrictModeIntro) { strictModeIntroSheet }
    }

    // MARK: - 严格预算模式首次开启说明

    /// 首次开启（App 生命周期内第一次从全关到开）弹一次，讲清宽限期与总预算口径
    private var strictModeIntroSheet: some View {
        VStack(spacing: HoloSpacing.lg) {
            Text("严格预算模式已开启")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(.holoToolText)
                .padding(.top, 24)

            BudgetStrictModeRulesContent()
                .padding(.horizontal, 20)

            Button {
                showStrictModeIntro = false
            } label: {
                Text("我知道了")
                    .font(.system(size: 15, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.holoPrimary)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .holoSheetShell()
    }
}

// MARK: - 记账周期设置

private extension FinanceSettingsView {

    var billingCycleSection: some View {
        HoloSettingsSection(title: "记账周期") {
            HoloSettingsRow(
                icon: "calendar.badge.clock",
                title: "每月起始日",
                subtitle: cycleDescription
            ) {
                // 周期账单为 Plus 权益：非 Plus 只读展示当前生效值，点击升级
                if HoloEntitlementState.shared.isPlusActive {
                    Stepper(
                        "\(periodSettings.billingCycleStartDay) 号",
                        value: $periodSettings.billingCycleStartDay,
                        in: 1...31
                    )
                    .labelsHidden()
                } else {
                    Button {
                        HoloPlusActionCoordinator.shared.requirePlus(context: .billingCycle)
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(periodSettings.billingCycleStartDay) 号")
                                .font(.system(size: 15))
                            Image(systemName: "lock.fill")
                                .font(.system(size: 11))
                        }
                        .foregroundColor(.holoToolTextSecondary.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// 起始日的文字说明
    var cycleDescription: String {
        if periodSettings.isNaturalMonth {
            return String(localized: "当前按自然月（1 号到月底）统计")
        }
        let day = periodSettings.billingCycleStartDay
        return String(localized: "统计按 \(day) 号 → 次月 \(day - 1) 号计算，与信用卡账单对齐")
    }
}

// MARK: - 图片自动记账入口

private extension FinanceSettingsView {

    var automationSection: some View {
        // 直呼功能名不包「自动化」抽象分组：设置页里它是高频入口而非低频概念
        HoloSettingsSection(title: "截图捕捉") {
            NavigationLink {
                ReceiptBookingSettingsView(showsCloseButton: false)
            } label: {
                HoloSettingsRow(
                    icon: "viewfinder.circle",
                    title: "截图捕捉",
                    subtitle: "按一下操作按钮或敲背，自动记账、记待办与存想法"
                ) {
                    HStack(spacing: HoloSpacing.sm) {
                        // 待复核角标（§11）：存在待复核项时显示数量
                        if receiptDraftCount > 0 {
                            HoloSettingsBadge(count: receiptDraftCount)
                        }
                        HoloSettingsChevron()
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .onAppear {
            receiptDraftCount = ReceiptBookingResultStore.shared.loadDrafts().count
                + ScreenshotCaptureResultStore.shared.loadDraftsSync().count
        }
    }
}

// MARK: - 显示设置

private extension FinanceSettingsView {

    var displaySection: some View {
        HoloSettingsSection(title: "显示设置") {
            HoloSettingsRow(
                icon: "arrow.down.right",
                iconColor: .holoError,
                title: String(localized: "本月支出")
            ) {
                Toggle("", isOn: $displaySettings.showMonthlyExpense)
                    .labelsHidden()
                    .tint(.holoPrimary)
            }

            HoloSettingsDivider()

            HoloSettingsRow(
                icon: "arrow.up.right",
                iconColor: .holoSuccess,
                title: String(localized: "本月收入")
            ) {
                Toggle("", isOn: $displaySettings.showMonthlyIncome)
                    .labelsHidden()
                    .tint(.holoPrimary)
            }

            if displaySettings.showMonthlyExpense && displaySettings.showMonthlyIncome {
                HoloSettingsFootnote(text: String(localized: "双卡并排时隐藏「今日」金额，仅单独展示时显示"))
            }
        }
    }
}

// MARK: - 危险区（清空财务数据）

private extension FinanceSettingsView {

    var clearDataSection: some View {
        HoloSettingsSection {
            Button {
                showClearFinanceSheet = true
            } label: {
                HoloSettingsRow(
                    icon: "trash.circle",
                    iconColor: .holoError,
                    title: "清空财务数据",
                    titleColor: .holoError,
                    subtitle: "可选仅清交易或全部清空；30 天内可在最近删除恢复"
                )
            }
            .buttonStyle(PlainButtonStyle())
        }
        .sheet(isPresented: $showClearFinanceSheet) {
            ModuleClearSheet(module: .finance)
        }
    }
}

// MARK: - 分类管理入口

private extension FinanceSettingsView {

    var categorySection: some View {
        HoloSettingsSection(title: "分类管理") {
            NavigationLink {
                CategoryManagementView()
            } label: {
                HoloSettingsRow(icon: "folder.fill", title: "分类") {
                    HoloSettingsChevron()
                }
            }
            .buttonStyle(.plain)

            HoloSettingsDivider()

            NavigationLink {
                FinanceTagManagementView()
            } label: {
                HoloSettingsRow(icon: "tag.fill", title: String(localized: "标签与对象")) {
                    HoloSettingsChevron()
                }
            }
            .buttonStyle(.plain)

            HoloSettingsDivider()

            NavigationLink {
                CategoryLearnedMappingView()
            } label: {
                HoloSettingsRow(
                    icon: "arrow.triangle.2.circlepath",
                    title: String(localized: "AI 分类记忆"),
                    subtitle: String(localized: "记住你改过的商品与分类对应关系")
                ) {
                    HStack(spacing: HoloSpacing.xs) {
                        if learnedMappingCount > 0 {
                            Text(String(localized: "\(learnedMappingCount) 条"))
                                .font(.holoCaption)
                                .foregroundColor(.holoToolTextSecondary)
                                .monospacedDigit()
                        }
                        HoloSettingsChevron()
                    }
                }
            }
            .buttonStyle(.plain)
            .onAppear {
                learnedMappingCount = CategoryLearnedMapping.totalRuleCount()
            }
        }
    }
}

// MARK: - 严格预算模式设置（账户粒度）

private extension FinanceSettingsView {

    var strictBudgetSection: some View {
        let accounts = FinanceRepository.shared.getAccounts(includeArchived: false)
        guard !accounts.isEmpty else { return AnyView(EmptyView()) }

        return AnyView(HoloSettingsSection(title: "严格预算模式") {
            ForEach(accounts, id: \.id) { account in
                strictModeToggleRow(account)
                if account.id != accounts.last?.id {
                    HoloSettingsDivider()
                }
            }

            HoloSettingsFootnote(text: String(localized: "超支多少，下个月的预算额度就扣多少（最低扣到 0）；省下的钱不累积，下月不超支就自动恢复原额度。仅作用于账户总预算，分类预算不结转。"))
        })
    }

    private func strictModeToggleRow(_ account: Account) -> some View {
        HoloSettingsRow(
            icon: account.icon,
            iconColor: account.swiftUIColor,
            title: account.name
        ) {
            Toggle("", isOn: strictModeBinding(for: account))
                .labelsHidden()
                .tint(.holoPrimary)
        }
    }

    private func strictModeBinding(for account: Account) -> Binding<Bool> {
        Binding(
            get: { budgetSettings.isEnabled(for: account.id) },
            set: { enabled in
                if enabled { budgetSettings.enable(for: account.id) } else { budgetSettings.disable(for: account.id) }
                // 首次开启弹一次说明：宽限期 / 总预算口径 / 结转规则，规则不透明的惩罚系统会被当成 bug
                if enabled && !UserDefaults.standard.bool(forKey: "financeBudget.strictMode.introShown") {
                    UserDefaults.standard.set(true, forKey: "financeBudget.strictMode.introShown")
                    showStrictModeIntro = true
                }
            }
        )
    }
}
