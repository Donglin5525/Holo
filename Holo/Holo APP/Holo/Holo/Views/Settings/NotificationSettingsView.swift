//
//  NotificationSettingsView.swift
//  Holo
//
//  统一通知设置页（推送管理 · 批次3 两级化）
//  首页：四组九行，一行一类总览（状态摘要 + 开关/入口），点行进详情；
//  详情：说明卡 + 时间精调 + 预览通知样式（账单/预算为批次1新增，习惯详情为批次2页面）。
//  （原入口均保留：任务页 bell 入口不变，系统设置页 AI 回放区不变）
//

import SwiftUI
#if canImport(UIKit)
#else
import AppKit
#endif
import CoreData
import UserNotifications

// MARK: - 详情页路由

/// 首页行 → 详情页 push 目标
enum NotificationDetailRoute: String, Codable, Hashable, Identifiable {
    case daily
    case habit
    case weekly
    case insight
    case bill
    case budget
    case strongReminder

    var id: String { rawValue }
}

/// 通知设置首页：一行一类总览，点行进详情
struct NotificationSettingsView: View {

    @StateObject private var notificationService = TodoNotificationService.shared
    @ObservedObject private var insightSettings = MemoryInsightScheduleSettings.shared
    @ObservedObject private var entitlementState = HoloEntitlementState.shared
    @Environment(\.dismiss) var dismiss

    @State private var showPermissionAlert = false
    @State private var path: [NotificationDetailRoute] = []

    // 首页 Toggle 状态（.task 读入；拨动写回调度器即时重排；详情页返回时重读）
    @State private var dailyEnabled = false
    @State private var habitEnabled = false
    @State private var weeklyEnabled = false
    @State private var weeklyReviewEnabled = false
    @State private var billEnabled = false
    @State private var budgetEnabled = false

    /// 摘要计数（Core Data 查询，加载/回前台/数据变化时刷新，不在 body 中执行）
    @State private var soloHabitCount = 0
    @State private var taskReminderCount = 0
    @State private var anniversaryReminderCount = 0
    @State private var goalNudgeCount = 0
    /// 已开启还款提醒的信用卡数
    @State private var ccDueReminderCount = 0

    /// 入口行（任务/纪念日/目标）展开的说明。
    /// 主导航栈耦合在 HomeView 内、无法从设置 sheet 全局切 tab，跳转退化为行内展开说明
    @State private var expandedEntry: EntryNote?

    /// true = 在外层导航栈内被推入（设置页里「进入页面」，不再叠第二个抽屉）：
    /// 不自带 NavigationStack、不显示关闭钮；详情页经「路径末项 → 单项目的地」桥接推入同一个栈。
    /// false = 自带路径导航栈的弹层（原行为）。
    var isPushed = false
    var showsBackButton = true

    private enum EntryNote: String, Identifiable {
        case tasks
        case anniversary
        case goal
        case creditCard

        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if isPushed {
                rootContent
                    .navigationDestination(item: pushedRoute) { route in
                        destination(for: route)
                    }
            } else {
                NavigationStack(path: $path) {
                    rootContent
                        .navigationDestination(for: NotificationDetailRoute.self) { route in
                            destination(for: route)
                        }
                }
            }
        }
    }

    /// 推入模式桥接：路径数组的末项即当前应呈现的详情页（详情页内部仍用 path.append / removeAll）
    private var pushedRoute: Binding<NotificationDetailRoute?> {
        Binding(
            get: { path.last },
            set: { newValue in path = newValue.map { [$0] } ?? [] }
        )
    }

    private var usesPaper: Bool { HoloUIRollout.isPersonalV3Enabled() }

    private var rootContent: some View {
            VStack(spacing: 0) {
                if usesPaper {
                    HoloPageHeader(
                        title: String(localized: "通知"),
                        style: .compact,
                        onBack: showsBackButton ? { dismiss() } : nil,
                        backSystemName: isPushed ? "chevron.left" : "xmark",
                        backAccessibilityLabel: String(localized: isPushed ? "返回" : "关闭"),
                        topInset: 8
                    )
                }

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: usesPaper ? 0 : HoloSpacing.md) {
                        // 通知权限状态
                        permissionSection

                        group(String(localized: "每日 · 每周汇总")) {
                            dailyRow
                            habitRow
                            weeklyRow
                            weeklyReviewRow
                            insightRow
                        }

                        group(String(localized: "财务提醒")) {
                            billRow
                            creditCardEntryRow
                            budgetRow
                        }

                        group(String(localized: "按条设置的提醒")) {
                            if StrongReminderScheduler.isPlatformSupported {
                                strongReminderRow
                            }
                            taskEntryRow
                            anniversaryEntryRow
                        }

                        group(String(localized: "AI 主动提醒")) {
                            goalEntryRow
                        }

                        #if DEBUG
                        testSection
                        #endif
                    }
                    .padding(.horizontal, usesPaper ? HoloSpacing.page : HoloSpacing.lg)
                    .padding(.top, usesPaper ? 12 : HoloSpacing.md)
                    .padding(.bottom, usesPaper ? 34 : 0)
                    .holoContentColumn(paintsBackground: false)
                }
                .clipped()
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            .navigationTitle("通知设置")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(usesPaper ? .hidden : .visible, for: .navigationBar)
            #endif
            #if os(macOS)
            // Mac：纸本版已有自绘页头（关闭 / 返回），隐藏弹层 / 推入时长出的系统窗口工具栏，避免双层标题
            .toolbar(usesPaper ? .hidden : .automatic, for: .windowToolbar)
            .navigationBarBackButtonHidden(usesPaper && isPushed)
            #endif
            .swipeBackToDismiss(isEnabled: usesPaper && showsBackButton && path.isEmpty, ignoreNavigationStack: isPushed) { dismiss() }
            .toolbar {
                if !isPushed, !usesPaper {
                    ToolbarItem(placement: HoloToolbarPlacement.navLeading) {
                        Button("关闭") {
                            dismiss()
                        }
                        .foregroundColor(.holoTextSecondary)
                    }
                }
            }
            .alert("通知权限", isPresented: $showPermissionAlert) {
                Button("取消", role: .cancel) { }
                Button("去设置") {
                    #if canImport(UIKit)
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                    #else
                    if let url = URL(string: "x-apple.systempreferences:com.apple.notifications") {
                        NSWorkspace.shared.open(url)
                    }
                    #endif
                }
            } message: {
                Text("请在系统设置中开启 Holo 的通知权限")
            }
            .task {
                loadRowStates()
                loadCounts()
            }
            .onChange(of: path) { _, _ in
                // 从详情页返回：行开关与摘要可能已在详情页改过，重读一遍
                loadRowStates()
                loadCounts()
            }
            #if canImport(UIKit)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                loadCounts()
            }
            #else
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willBecomeActiveNotification)) { _ in
                loadCounts()
            }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .todoDataDidChange)) { _ in
                loadCounts()
            }
            .onReceive(NotificationCenter.default.publisher(for: .habitDataDidChange)) { _ in
                loadCounts()
                loadRowStates()
            }
            .onReceive(NotificationCenter.default.publisher(for: .anniversaryDataDidChange)) { _ in
                loadCounts()
            }
            .onReceive(NotificationCenter.default.publisher(for: .goalDataDidChange)) { _ in
                loadCounts()
            }
    }

    // MARK: - 详情导航

    @ViewBuilder
    private func destination(for route: NotificationDetailRoute) -> some View {
        switch route {
        case .daily:
            DailyBriefNotificationDetailView()
        case .habit:
            HabitReminderDetailView()
        case .weekly:
            WeeklyBriefNotificationDetailView()
        case .insight:
            InsightNotificationDetailView()
        case .bill:
            BillDueNotificationDetailView()
        case .budget:
            BudgetOverrunNotificationDetailView()
        case .strongReminder:
            StrongReminderSettingsView()
        }
    }

    // MARK: - 权限状态

    @ViewBuilder
    private var permissionSection: some View {
        if usesPaper {
            NotificationPermissionPaperRow(
                isAuthorized: notificationService.isAuthorized,
                isDenied: notificationService.isDenied,
                onRequest: requestPermission,
                onOpenSettings: { showPermissionAlert = true }
            )
        } else if notificationService.isAuthorized {
            Text("通知权限已开启")
                .font(.holoCaption)
                .foregroundColor(.holoTextPlaceholder)
                .frame(maxWidth: .infinity)
        } else {
            HStack(spacing: HoloSpacing.md) {
                Image(systemName: notificationService.isDenied ? "bell.slash.fill" : "bell.badge")
                    .font(.system(size: 22))
                    .foregroundColor(notificationService.isDenied ? .holoError : .holoPrimary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(notificationService.isDenied ? String(localized: "通知权限已被拒绝") : String(localized: "通知权限未开启"))
                        .font(.holoBody)
                        .foregroundColor(.holoTextPrimary)

                    Text("开启后才能收到各类提醒通知")
                        .font(.holoCaption)
                        .foregroundColor(.holoTextSecondary)
                }

                Spacer()

                Button("授权") {
                    requestPermission()
                }
                .font(.holoCaption)
                .foregroundColor(.holoPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.holoPrimary.opacity(0.1))
                .clipShape(Capsule())
            }
            .padding(12)
            .background(Color.holoCardBackground)
            .cornerRadius(HoloRadius.md)
        }
    }

    private func requestPermission() {
        Task {
            // 授权成功后的重排由协调器统一完成；被系统拒绝过时系统不再弹窗，引导去系统设置
            let granted = await notificationService.requestAuthorization(source: .settings)
            if !granted { showPermissionAlert = true }
        }
    }

    // MARK: - 每日 · 每周汇总

    private var dailyRow: some View {
        settingRow(
            icon: "sunrise.fill",
            title: String(localized: "每日早报"),
            summary: dailyEnabled ? String(localized: "每天 \(timeText(DailyBriefScheduler.shared.reminderTime))") : String(localized: "已关闭"),
            action: { path.append(.daily) }
        ) {
            toggle(isOn: $dailyEnabled) { newValue in
                DailyBriefScheduler.shared.isEnabled = newValue
                HoloProductAnalytics.shared.trackNotificationSettingsChanged(scope: .daily, enabled: newValue)
            }
        }
    }

    private var habitRow: some View {
        settingRow(
            icon: "checkmark.seal.fill",
            title: String(localized: "习惯打卡"),
            summary: habitSummary,
            action: { path.append(.habit) }
        ) {
            toggle(isOn: $habitEnabled) { newValue in
                HabitReminderScheduler.shared.isEnabled = newValue
                HoloProductAnalytics.shared.trackNotificationSettingsChanged(scope: .habit, enabled: newValue)
            }
        }
    }

    /// 习惯行摘要：总开关关=已关闭；兜底开=兜底时间+单独数；兜底关=只剩单独数
    private var habitSummary: String {
        guard habitEnabled else { return String(localized: "已关闭") }
        let scheduler = HabitReminderScheduler.shared
        let fallback = timeText(scheduler.reminderTime)
        return scheduler.fallbackEnabled
            ? String(localized: "每日汇总 \(fallback) · \(soloHabitCount) 个单独")
            : String(localized: "\(soloHabitCount) 个单独")
    }

    private var strongReminderRow: some View {
        let enabledCount = StrongReminderStore.shared.totalEnabledCount
        let summary = enabledCount > 0
            ? String(localized: "已开启 \(enabledCount) 项 · \(StrongReminderStore.shared.ringtone.displayName)")
            : StrongReminderStore.shared.ringtone.displayName
        return settingRow(
            icon: "alarm",
            title: String(localized: "强提醒"),
            summary: summary,
            action: { path.append(.strongReminder) }
        ) {
            EmptyView()
        }
    }

    private var weeklyRow: some View {
        settingRow(
            icon: "flag.checkered",
            title: String(localized: "周一晨报"),
            summary: weeklyEnabled ? String(localized: "周一 \(timeText(WeeklyBriefScheduler.shared.reminderTime))") : String(localized: "已关闭"),
            action: { path.append(.weekly) }
        ) {
            toggle(isOn: $weeklyEnabled) { newValue in
                WeeklyBriefScheduler.shared.isEnabled = newValue
            }
        }
    }

    /// 每周回顾（2026-11-07 拍板：周四 20:30 固定，一期无详情页，仅独立开关）
    private var weeklyReviewRow: some View {
        settingRow(
            icon: "calendar",
            title: String(localized: "每周回顾"),
            summary: weeklyReviewEnabled ? String(localized: "周四 20:30") : String(localized: "已关闭"),
            action: {}
        ) {
            toggle(isOn: $weeklyReviewEnabled) { newValue in
                WeeklyReviewScheduler.shared.isEnabled = newValue
                HoloProductAnalytics.shared.trackNotificationSettingsChanged(scope: .weeklyReview, enabled: newValue)
            }
        }
    }

    private var insightRow: some View {
        settingRow(
            icon: "smallcircle.filled.circle",
            iconColor: .holoAI,
            title: String(localized: "AI 回放"),
            summary: insightSummary,
            action: { path.append(.insight) }
        ) {
            // 写回与排期由 MemoryInsightScheduleSettings.didSet 处理
            toggle(isOn: $insightSettings.weeklyReminderEnabled) { newValue in
                HoloProductAnalytics.shared.trackNotificationSettingsChanged(scope: .insight, enabled: newValue)
            }
        }
    }

    /// AI 回放摘要：周开=「周X H时」、月开=「每月d日」，都开用「·」连接，都关=已关闭
    private var insightSummary: String {
        var parts: [String] = []
        if insightSettings.weeklyReminderEnabled {
            parts.append(String(localized: "\(weekdayName(insightSettings.weeklyReminderWeekday)) \(insightSettings.weeklyReminderHour)时"))
        }
        if insightSettings.monthlyReminderEnabled {
            parts.append(String(localized: "每月\(insightSettings.monthlyReminderDay)日"))
        }
        return parts.isEmpty ? String(localized: "已关闭") : parts.joined(separator: " · ")
    }

    // MARK: - 财务提醒

    /// 订阅与周期账单到期提醒（免费档限 3 个订阅，总开关与默认时间/提前量全员可配）
    private var billRow: some View {
        settingRow(
            icon: "receipt",
            title: String(localized: "订阅与周期到期提醒"),
            summary: billSummary,
            action: { path.append(.bill) }
        ) {
            toggle(isOn: $billEnabled) { newValue in
                BillDueReminderScheduler.shared.isEnabled = newValue
            }
        }
    }

    private var billSummary: String {
        guard billEnabled else { return String(localized: "已关闭") }
        let scheduler = BillDueReminderScheduler.shared
        return "\(advanceText(scheduler.advance)) \(timeText(scheduler.reminderTime))"
    }

    private var budgetRow: some View {
        settingRow(
            icon: "chart.bar.fill",
            title: String(localized: "预算超支提醒"),
            summary: budgetEnabled ? String(localized: "超支时提醒一次") : String(localized: "已关闭"),
            action: { path.append(.budget) }
        ) {
            toggle(isOn: $budgetEnabled) { newValue in
                BudgetOverrunNotificationService.shared.isEnabled = newValue
            }
        }
    }

    // MARK: - 按条设置的提醒（入口行：就地展开说明）

    /// 信用卡还款提醒入口行：每张卡独立开关，统一挂进通知管理（2026-11-09 东林拍板）
    private var creditCardEntryRow: some View {
        entryRow(
            icon: "creditcard.fill",
            title: String(localized: "信用卡还款提醒"),
            summary: ccDueSummary,
            note: .creditCard,
            noteText: String(localized: "在财务 → 账户里点开信用卡，打开「还款提醒」即可，每张卡单独设置。")
        )
    }

    /// 摘要：开了提醒的卡数；免费档带上名额说明（第 4 张被锁的原因要让用户在这里看得见）
    private var ccDueSummary: String {
        if entitlementState.isPlusActive {
            return ccDueReminderCount == 0 ? String(localized: "未设置") : String(localized: "\(ccDueReminderCount) 张已开启")
        }
        return String(localized: "\(ccDueReminderCount)/3 张已开启")
    }

    private var taskEntryRow: some View {
        entryRow(
            icon: "bell.fill",
            title: String(localized: "任务提醒"),
            summary: String(localized: "\(taskReminderCount) 项已设置"),
            note: .tasks,
            noteText: String(localized: "各任务的提醒在对应任务的详情页设置：打开任务模块，点开任务后选择「提醒」。")
        )
    }

    private var anniversaryEntryRow: some View {
        entryRow(
            icon: "heart.fill",
            iconColor: .holoError,
            title: String(localized: "纪念日提醒"),
            summary: String(localized: "\(anniversaryReminderCount) 个已设置"),
            note: .anniversary,
            noteText: String(localized: "纪念日提醒在纪念日编辑页设置：可开关提醒、配置提前提醒的天数。")
        )
    }

    // MARK: - AI 主动提醒（入口行）

    private var goalEntryRow: some View {
        entryRow(
            icon: "target",
            iconColor: .holoAI,
            title: String(localized: "目标风险提醒"),
            summary: String(localized: "\(goalNudgeCount) 个目标已开启"),
            note: .goal,
            noteText: String(localized: "目标快到截止、或停了两周没动静时，HoloAI 会主动提醒你。开关在每个目标的详情页（「允许 HoloAI 主动围绕此目标提醒」），按目标单独控制。")
        )
    }

    // MARK: - 行组件

    /// 组：纸本版用 HoloSectionLabel + HoloPropertyList；旧版沿用灰字组头 + 行卡片
    @ViewBuilder
    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        if usesPaper {
            VStack(alignment: .leading, spacing: 0) {
                HoloSectionLabel(text: title)
                    .padding(.top, 26)
                HoloPropertyList {
                    content()
                }
            }
        } else {
            VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                Text(title)
                    .font(.holoLabel)
                    .foregroundColor(.holoTextSecondary)

                VStack(spacing: HoloSpacing.sm) {
                    content()
                }
            }
        }
    }

    /// 首页行：纸本版为属性行 + 暖墨控件；旧版沿用 30pt 圆底图标卡片
    @ViewBuilder
    private func settingRow<Trailing: View>(
        icon: String,
        iconColor: Color = .holoPrimary,
        title: String,
        plusBadge: Bool = false,
        summary: String,
        action: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        if usesPaper {
            // 未授权时不用整行半透明（会把关闭态开关一并压到纸底上隐形），改为标题降为次要墨
            HoloPropertyRow(
                title: title,
                subtitle: summary,
                tone: notificationService.isAuthorized ? .normal : .dimmed,
                showsChevron: false
            ) {
                HStack(spacing: 8) {
                    if plusBadge {
                        HoloInlineStamp(text: "PLUS", tone: .neutral)
                    }
                    trailing()
                }
            }
            .onTapGesture(perform: action)
        } else {
            HStack(spacing: 10) {
                NotificationSettingsIconBlock(systemName: icon, tint: iconColor)

                // 两行式行模板（同习惯「更多选项」行结构）：标题+徽章一行、摘要一行，
                // 避免长标题被徽章和摘要挤成「周期账...」式截断
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.holoBody)
                            .foregroundColor(.holoTextPrimary)
                            .lineLimit(1)

                        if plusBadge {
                            NotificationSettingsPlusBadge()
                        }
                    }

                    Text(summary)
                        .font(.system(size: 12))
                        .foregroundColor(.holoTextSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: HoloSpacing.sm)

                trailing()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.holoCardBackground)
            .cornerRadius(HoloRadius.md)
            .opacity(notificationService.isAuthorized ? 1 : 0.5)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
        }
    }

    /// 按条提醒在原记录中设置；这里明确提供设置方法，不伪装成跳转入口。
    @ViewBuilder
    private func entryRow(
        icon: String,
        iconColor: Color = .holoPrimary,
        title: String,
        summary: String,
        note: EntryNote,
        noteText: String
    ) -> some View {
        if usesPaper {
            VStack(alignment: .leading, spacing: 0) {
                HoloPropertyRow(
                    title: title,
                    subtitle: summary + String(localized: " · 查看设置方法"),
                    showsChevron: false,
                    action: {
                        withAnimation(HoloAnimation.standard) {
                            expandedEntry = expandedEntry == note ? nil : note
                        }
                    }
                ) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Color.holoInkSoft)
                        .rotationEffect(.degrees(expandedEntry == note ? 90 : 0))
                        .accessibilityHidden(true)
                }
                if expandedEntry == note {
                    Text(noteText)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 12)
                }
            }
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { expandedEntry == note },
                set: { expandedEntry = $0 ? note : nil }
            )) {
                Text(noteText)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, HoloSpacing.sm)
            } label: {
                HoloSettingsRow(icon: icon, iconColor: iconColor, title: title,
                                subtitle: summary + String(localized: " · 查看设置方法"))
            }
            .tint(.holoToolTextSecondary)
            .padding(.horizontal, HoloSpacing.md)
            .holoSurface()
            .animation(HoloAnimation.standard, value: expandedEntry)
        }
    }

    /// 行内 Toggle（未授权时禁用）。回调走 Binding set 而非 onChange：
    /// onChange 对 loadRowStates 的程序化赋值也会触发，进页面/详情页返回时的重读
    /// 会空跑调度器写回并误报埋点；set 只有用户经 Toggle 拨动才走。
    @ViewBuilder
    private func toggle(isOn: Binding<Bool>, onChange: @escaping (Bool) -> Void) -> some View {
        let binding = Binding(
            get: { isOn.wrappedValue },
            set: { newValue in
                isOn.wrappedValue = newValue
                onChange(newValue)
            }
        )
        if usesPaper {
            Toggle("", isOn: binding)
                .labelsHidden()
                .toggleStyle(.holoPaper)
                .disabled(!notificationService.isAuthorized)
        } else {
            Toggle("", isOn: binding)
                .labelsHidden()
                .tint(.holoPrimary)
                .disabled(!notificationService.isAuthorized)
        }
    }

    // MARK: - 测试

    /// 弱化的测试行（沿用既有发送逻辑）
    private var testSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            Text("测试")
                .font(.holoLabel)
                .foregroundColor(.holoTextPlaceholder)

            Button {
                sendTestNotification()
            } label: {
                Text("发送测试通知")
                    .font(.holoCaption)
                    .foregroundColor(notificationService.isAuthorized ? .holoTextSecondary : .holoTextPlaceholder)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .disabled(!notificationService.isAuthorized)
        }
        .padding(.top, HoloSpacing.sm)
    }

    // MARK: - 数据加载

    private func loadRowStates() {
        dailyEnabled = DailyBriefScheduler.shared.isEnabled
        habitEnabled = HabitReminderScheduler.shared.isEnabled
        weeklyEnabled = WeeklyBriefScheduler.shared.isEnabled
        weeklyReviewEnabled = WeeklyReviewScheduler.shared.isEnabled
        billEnabled = BillDueReminderScheduler.shared.isEnabled
        budgetEnabled = BudgetOverrunNotificationService.shared.isEnabled
    }

    /// 首页各行摘要计数（直查 Core Data，不依赖各模块是否加载过）
    private func loadCounts() {
        soloHabitCount = HabitRepository.shared.getActiveHabits()
            .filter { $0.isCheckInType && $0.habitReminderMode == .solo }
            .count

        let taskRequest = TodoTask.fetchRequest()
        taskRequest.predicate = NSPredicate(format: "deletedFlag == NO AND archived == NO AND completed == NO")
        taskReminderCount = ((try? CoreDataStack.shared.viewContext.fetch(taskRequest)) ?? [])
            .filter { !$0.remindersSet.isEmpty }
            .count

        anniversaryReminderCount = AnniversaryRepository.shared
            .allAnniversaries()
            .filter { $0.reminderEnabled }
            .count

        let goalRequest = Goal.fetchRequest()
        goalRequest.predicate = NSPredicate(format: "proactiveNudge == YES AND allowAIContext == YES")
        goalNudgeCount = (try? CoreDataStack.shared.viewContext.count(for: goalRequest)) ?? 0

        ccDueReminderCount = CreditCardDueReminderScheduler.enabledReminderAccounts().count
    }

    // MARK: - 动作与文案辅助

    private func sendTestNotification() {
        Task {
            do {
                try await notificationService.sendTestNotification()
            } catch {
                // 错误已在服务中处理
            }
        }
    }

    /// 时:分 文本（如 "20:30"）
    private func timeText(_ time: (hour: Int, minute: Int)) -> String {
        String(format: "%02d:%02d", time.hour, time.minute)
    }

    /// 提前量文本（0=当天早上 / 1=提前 1 天 / 3=提前 3 天）
    private func advanceText(_ days: Int) -> String {
        switch days {
        case 0: return String(localized: "当天早上")
        case 1: return String(localized: "提前 1 天")
        default: return String(localized: "提前 3 天")
        }
    }

    private func weekdayName(_ weekday: Int) -> String {
        let symbols = Calendar.current.weekdaySymbols
        guard symbols.indices.contains(weekday - 1) else { return String(localized: "周一") }
        return symbols[weekday - 1]
    }
}

// MARK: - 每日早报详情页

private struct DailyBriefNotificationDetailView: View {

    @ObservedObject private var notificationService = TodoNotificationService.shared

    @State private var enabled = false
    @State private var time = Date()

    var body: some View {
        Group {
            if HoloUIRollout.isPersonalV3Enabled() {
                NotificationDetailPaperScaffold(title: String(localized: "每日早报")) {
                    DetailNoteCard(text: String(localized: "开启后，每天早上的通知会直接告诉你今天有几件事、最要紧的是哪件；当天没有待办时保持安静，不会打扰。"))

                    HoloPropertyList {
                        DetailToggleRow(icon: "sunrise.fill", title: String(localized: "每日早报"), isOn: $enabled, disabled: !notificationService.isAuthorized)
                            .onChange(of: enabled) { _, newValue in
                                DailyBriefScheduler.shared.isEnabled = newValue
                            }

                        if enabled {
                            DetailTimeRow(title: String(localized: "提醒时间"), time: $time, disabled: !notificationService.isAuthorized) {
                                saveTime()
                            }
                        }
                    }

                    PreviewButtonRow(title: String(localized: "预览通知样式")) {
                        sendPreview()
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: HoloSpacing.md) {
                        DetailNoteCard(text: String(localized: "开启后，每天早上的通知会直接告诉你今天有几件事、最要紧的是哪件；当天没有待办时保持安静，不会打扰。"))

                        VStack(spacing: 0) {
                            DetailToggleRow(icon: "sunrise.fill", title: String(localized: "每日早报"), isOn: $enabled, disabled: !notificationService.isAuthorized)
                                .onChange(of: enabled) { _, newValue in
                                    DailyBriefScheduler.shared.isEnabled = newValue
                                }

                            if enabled {
                                Divider().padding(.horizontal, 12)

                                DetailTimeRow(title: String(localized: "提醒时间"), time: $time, disabled: !notificationService.isAuthorized) {
                                    saveTime()
                                }
                            }
                        }
                        .background(Color.holoCardBackground)
                        .cornerRadius(HoloRadius.md)
                        .opacity(notificationService.isAuthorized ? 1 : 0.5)

                        PreviewButtonRow(title: String(localized: "预览通知样式")) {
                            sendPreview()
                        }
                    }
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.vertical, HoloSpacing.sm)
                }
                .background(Color.holoBackground)
                .navigationTitle("每日早报")
                #if canImport(UIKit)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            }
        }
        .task {
            enabled = DailyBriefScheduler.shared.isEnabled
            time = notificationTimeDate(DailyBriefScheduler.shared.reminderTime)
        }
    }

    private func saveTime() {
        let calendar = Calendar.current
        DailyBriefScheduler.shared.reminderTime = (
            hour: calendar.component(.hour, from: time),
            minute: calendar.component(.minute, from: time)
        )
    }

    /// 复用早报文案生成：今天有到期/过期任务用真实数据，否则按同格式给示例
    private func sendPreview() {
        let brief = DailyBriefScheduler.briefContent(for: Date(), tasks: TodoRepository.shared.activeTasks)
        sendPreviewNotification(
            title: brief?.title ?? String(localized: "早上好，今天 2 件事"),
            body: brief?.body ?? String(localized: "最要紧：准备周会材料（14:00 截止） · 1 件已过期"),
            category: TodoNotificationCategory.dailyReminder
        )
    }
}

// MARK: - 周一晨报详情页

private struct WeeklyBriefNotificationDetailView: View {

    @ObservedObject private var notificationService = TodoNotificationService.shared

    @State private var enabled = false
    @State private var time = Date()

    var body: some View {
        Group {
            if HoloUIRollout.isPersonalV3Enabled() {
                NotificationDetailPaperScaffold(title: String(localized: "周一晨报")) {
                    DetailNoteCard(text: String(localized: "一条通知回顾上周完成了几件事、打卡了几天，点开直达今日看板；上周没有任何记录时保持安静。"))

                    HoloPropertyList {
                        DetailToggleRow(icon: "flag.checkered", title: String(localized: "周一晨报"), isOn: $enabled, disabled: !notificationService.isAuthorized)
                            .onChange(of: enabled) { _, newValue in
                                WeeklyBriefScheduler.shared.isEnabled = newValue
                            }

                        if enabled {
                            DetailTimeRow(title: String(localized: "提醒时间"), prefix: String(localized: "周一"), time: $time, disabled: !notificationService.isAuthorized) {
                                saveTime()
                            }
                        }
                    }

                    PreviewButtonRow(title: String(localized: "预览通知样式")) {
                        sendPreviewNotification(
                            title: String(localized: "上周小结 · 新的一周"),
                            body: String(localized: "完成 12 件事 · 打卡 5 天｜本周重点：完成产品评审方案"),
                            category: TodoNotificationCategory.weeklyBrief
                        )
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: HoloSpacing.md) {
                        DetailNoteCard(text: String(localized: "一条通知回顾上周完成了几件事、打卡了几天，点开直达今日看板；上周没有任何记录时保持安静。"))

                        VStack(spacing: 0) {
                            DetailToggleRow(icon: "flag.checkered", title: String(localized: "周一晨报"), isOn: $enabled, disabled: !notificationService.isAuthorized)
                                .onChange(of: enabled) { _, newValue in
                                    WeeklyBriefScheduler.shared.isEnabled = newValue
                                }

                            if enabled {
                                Divider().padding(.horizontal, 12)

                                DetailTimeRow(title: String(localized: "提醒时间"), prefix: String(localized: "周一"), time: $time, disabled: !notificationService.isAuthorized) {
                                    saveTime()
                                }
                            }
                        }
                        .background(Color.holoCardBackground)
                        .cornerRadius(HoloRadius.md)
                        .opacity(notificationService.isAuthorized ? 1 : 0.5)

                        PreviewButtonRow(title: String(localized: "预览通知样式")) {
                            sendPreviewNotification(
                                title: String(localized: "上周小结 · 新的一周"),
                                body: String(localized: "完成 12 件事 · 打卡 5 天｜本周重点：完成产品评审方案"),
                                category: TodoNotificationCategory.weeklyBrief
                            )
                        }
                    }
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.vertical, HoloSpacing.sm)
                }
                .background(Color.holoBackground)
                .navigationTitle("周一晨报")
                #if canImport(UIKit)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            }
        }
        .task {
            enabled = WeeklyBriefScheduler.shared.isEnabled
            time = notificationTimeDate(WeeklyBriefScheduler.shared.reminderTime)
        }
    }

    private func saveTime() {
        let calendar = Calendar.current
        WeeklyBriefScheduler.shared.reminderTime = (
            hour: calendar.component(.hour, from: time),
            minute: calendar.component(.minute, from: time)
        )
    }
}

// MARK: - AI 回放详情页

private struct InsightNotificationDetailView: View {

    @ObservedObject private var notificationService = TodoNotificationService.shared
    @ObservedObject private var insightSettings = MemoryInsightScheduleSettings.shared

    var body: some View {
        if HoloUIRollout.isPersonalV3Enabled() {
            NotificationDetailPaperScaffold(title: String(localized: "AI 回放")) {
                DetailNoteCard(text: String(localized: "AI 会把你的上周 / 上月记录整理成回放，生成后通知你查看。周 / 月可以分别开关。"))

                HoloPropertyList {
                    DetailToggleRow(
                        icon: "smallcircle.filled.circle",
                        iconColor: .holoAI,
                        title: String(localized: "每周提醒我生成周回放"),
                        isOn: $insightSettings.weeklyReminderEnabled,
                        disabled: !notificationService.isAuthorized
                    )

                    if insightSettings.weeklyReminderEnabled {
                        weeklyInsightTimeRow
                    }

                    DetailToggleRow(
                        icon: "wand.and.stars",
                        iconColor: .holoAI,
                        title: String(localized: "自动生成每周观察"),
                        isOn: $insightSettings.weeklyAutoGenerationEnabled
                    )

                    DetailToggleRow(
                        icon: "calendar.circle",
                        iconColor: .holoAI,
                        title: String(localized: "每月提醒我生成月回放"),
                        isOn: $insightSettings.monthlyReminderEnabled,
                        disabled: !notificationService.isAuthorized
                    )

                    if insightSettings.monthlyReminderEnabled {
                        monthlyInsightTimeRow
                    }
                }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    DetailNoteCard(text: String(localized: "AI 会把你的上周 / 上月记录整理成回放，生成后通知你查看。周 / 月可以分别开关。"))

                    VStack(spacing: 0) {
                        DetailToggleRow(
                            icon: "smallcircle.filled.circle",
                            iconColor: .holoAI,
                            title: String(localized: "每周提醒我生成周回放"),
                            isOn: $insightSettings.weeklyReminderEnabled,
                            disabled: !notificationService.isAuthorized
                        )

                        if insightSettings.weeklyReminderEnabled {
                            Divider().padding(.horizontal, 12)

                            weeklyInsightTimeRow
                        }

                        Divider().padding(.horizontal, 12)

                        // 周观察自动生成（2026-10-23 独立开关）：控制后台+前台补偿两路的每周观察
                        // 自动生成；与提醒互相独立（提醒开不自动生成）。默认开=此前行为。
                        DetailToggleRow(
                            icon: "wand.and.stars",
                            iconColor: .holoAI,
                            title: String(localized: "自动生成每周观察"),
                            isOn: $insightSettings.weeklyAutoGenerationEnabled
                        )

                        Divider().padding(.horizontal, 12)

                        DetailToggleRow(
                            icon: "calendar.circle",
                            iconColor: .holoAI,
                            title: String(localized: "每月提醒我生成月回放"),
                            isOn: $insightSettings.monthlyReminderEnabled,
                            disabled: !notificationService.isAuthorized
                        )

                        if insightSettings.monthlyReminderEnabled {
                            Divider().padding(.horizontal, 12)

                            monthlyInsightTimeRow
                        }
                    }
                    .background(Color.holoCardBackground)
                    .cornerRadius(HoloRadius.md)
                    .opacity(notificationService.isAuthorized ? 1 : 0.5)
                }
                .padding(.horizontal, HoloSpacing.md)
                .padding(.vertical, HoloSpacing.sm)
            }
            .background(Color.holoBackground)
            .navigationTitle("AI 回放")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }

    /// 周回放时间：周几 + 小时
    private var weeklyInsightTimeRow: some View {
        HStack(spacing: 10) {
            NotificationSettingsIconBlock(systemName: "clock", tint: .holoTextSecondary)

            Text("提醒时间")
                .font(.holoBody)
                .foregroundColor(.holoTextPrimary)

            Spacer()

            Picker("", selection: $insightSettings.weeklyReminderWeekday) {
                ForEach(1...7, id: \.self) { weekday in
                    Text(weekdayName(weekday)).tag(weekday)
                }
            }
            .labelsHidden()

            Picker("", selection: $insightSettings.weeklyReminderHour) {
                ForEach(0..<24, id: \.self) { hour in
                    Text(String(format: "%02d:00", hour)).tag(hour)
                }
            }
            .labelsHidden()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    /// 月回放时间：每月几日 + 小时
    private var monthlyInsightTimeRow: some View {
        HStack(spacing: 10) {
            NotificationSettingsIconBlock(systemName: "clock", tint: .holoTextSecondary)

            Text("提醒时间")
                .font(.holoBody)
                .foregroundColor(.holoTextPrimary)

            Spacer()

            Picker("", selection: $insightSettings.monthlyReminderDay) {
                ForEach(1...28, id: \.self) { day in
                    Text("每月\(day)日").tag(day)
                }
            }
            .labelsHidden()

            Picker("", selection: $insightSettings.monthlyReminderHour) {
                ForEach(0..<24, id: \.self) { hour in
                    Text(String(format: "%02d:00", hour)).tag(hour)
                }
            }
            .labelsHidden()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func weekdayName(_ weekday: Int) -> String {
        let symbols = Calendar.current.weekdaySymbols
        guard symbols.indices.contains(weekday - 1) else { return String(localized: "周一") }
        return symbols[weekday - 1]
    }
}

// MARK: - 周期账单到期提醒详情页

private struct BillDueNotificationDetailView: View {

    @ObservedObject private var notificationService = TodoNotificationService.shared
    @ObservedObject private var entitlementState = HoloEntitlementState.shared

    @State private var enabled = false
    @State private var time = Date()
    @State private var advance = 1

    var body: some View {
        Group {
            if HoloUIRollout.isPersonalV3Enabled() {
                NotificationDetailPaperScaffold(title: String(localized: "订阅与周期到期提醒")) {
                    DetailNoteCard(text: String(localized: "开启后，在固定支出中打开提醒的订阅与分期会在到期前按各自提前天数推送通知。"))

                    HoloPropertyList {
                        DetailToggleRow(icon: "receipt", title: String(localized: "到期提醒"), isOn: $enabled, disabled: !notificationService.isAuthorized)
                            .onChange(of: enabled) { _, newValue in
                                BillDueReminderScheduler.shared.isEnabled = newValue
                            }

                        if enabled {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("默认提前提醒")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.holoInkSoft)
                                HoloBoxedSegment(
                                    items: [0, 1, 3, 7].map {
                                        HoloSegmentItem(tag: $0, title: Self.advanceText($0))
                                    },
                                    selection: Binding(
                                        get: { advance },
                                        set: { days in
                                            advance = days
                                            BillDueReminderScheduler.shared.advance = days
                                        }
                                    )
                                )
                            }
                            .padding(.vertical, 12)
                            .overlay(alignment: .top) {
                                Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
                            }

                            DetailTimeRow(title: String(localized: "提醒时间"), time: $time, disabled: !notificationService.isAuthorized) {
                                saveTime()
                            }
                        }
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: HoloSpacing.md) {
                        DetailNoteCard(text: String(localized: "开启后，在固定支出中打开提醒的订阅与分期会在到期前按各自提前天数推送通知。"))

                        plusCard
                            .opacity(notificationService.isAuthorized ? 1 : 0.5)
                    }
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.vertical, HoloSpacing.sm)
                }
                .background(Color.holoBackground)
                .navigationTitle("订阅与周期到期提醒")
                #if canImport(UIKit)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            }
        }
        .task {
            let scheduler = BillDueReminderScheduler.shared
            enabled = scheduler.isEnabled
            time = notificationTimeDate(scheduler.reminderTime)
            advance = scheduler.advance
        }
    }

    /// 全局开关 + 默认提前量（0/1/3/7 天）+ 提醒时间
    private var plusCard: some View {
        VStack(spacing: 0) {
            DetailToggleRow(icon: "receipt", title: String(localized: "到期提醒"), isOn: $enabled, disabled: !notificationService.isAuthorized)
                .onChange(of: enabled) { _, newValue in
                    BillDueReminderScheduler.shared.isEnabled = newValue
                }

            if enabled {
                Divider().padding(.horizontal, 12)

                advanceChips(interactive: true)

                Divider().padding(.horizontal, 12)

                DetailTimeRow(title: String(localized: "提醒时间"), time: $time, disabled: !notificationService.isAuthorized) {
                    saveTime()
                }
            }
        }
        .background(Color.holoCardBackground)
        .cornerRadius(HoloRadius.md)
    }

    /// 非 Plus：整卡禁用态展示当前生效值 + lock 说明，点击升级
    private var lockedCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                NotificationSettingsIconBlock(systemName: "receipt", tint: .holoPrimary)

                Text("到期提醒")
                    .font(.holoBody)
                    .foregroundColor(.holoTextPrimary)

                NotificationSettingsPlusBadge()

                Spacer()

                Image(systemName: "lock.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.holoTextSecondary.opacity(0.6))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().padding(.horizontal, 12)

            advanceChips(interactive: false)

            Divider().padding(.horizontal, 12)

            DetailTimeRow(title: String(localized: "提醒时间"), time: $time, disabled: true) {}

            Divider().padding(.horizontal, 12)

            Text("周期账单到期提醒为 Holo Plus 权益，升级后可配置提前量与提醒时间。")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .background(Color.holoCardBackground)
        .cornerRadius(HoloRadius.md)
        .opacity(0.6)
        .contentShape(Rectangle())
        .onTapGesture {
            HoloPlusActionCoordinator.shared.requirePlus(context: .billingCycle)
        }
    }

    /// 默认提前量 chips（0/1/3/7 天）
    private func advanceChips(interactive: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach([0, 1, 3, 7], id: \.self) { days in
                let selected = advance == days
                Button {
                    withAnimation(HoloAnimation.quick) {
                        advance = days
                        BillDueReminderScheduler.shared.advance = days
                    }
                } label: {
                    Text(Self.advanceText(days))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(selected ? .white : .holoTextSecondary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(selected ? Color.holoPrimary : Color.holoNestedCardBackground)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!interactive)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func saveTime() {
        let calendar = Calendar.current
        BillDueReminderScheduler.shared.reminderTime = (
            hour: calendar.component(.hour, from: time),
            minute: calendar.component(.minute, from: time)
        )
    }

    /// 提前量文本（0=当天 / 1=提前 1 天 / 3=提前 3 天 / 7=提前 7 天）
    private static func advanceText(_ days: Int) -> String {
        switch days {
        case 0: return String(localized: "当天")
        case 1: return String(localized: "提前 1 天")
        case 3: return String(localized: "提前 3 天")
        default: return String(localized: "提前 \(days) 天")
        }
    }
}

// MARK: - 预算超支提醒详情页

private struct BudgetOverrunNotificationDetailView: View {

    @ObservedObject private var notificationService = TodoNotificationService.shared

    @State private var enabled = false

    var body: some View {
        Group {
            if HoloUIRollout.isPersonalV3Enabled() {
                NotificationDetailPaperScaffold(title: String(localized: "预算超支提醒")) {
                    DetailNoteCard(text: String(localized: "某个预算超支的当天提醒一次，之后不再重复；花销降回预算以内后，再次超支才会再提醒——不会天天念叨。"))

                    HoloPropertyList {
                        DetailToggleRow(icon: "chart.bar.fill", title: String(localized: "预算超支提醒"), isOn: $enabled, disabled: !notificationService.isAuthorized)
                            .onChange(of: enabled) { _, newValue in
                                BudgetOverrunNotificationService.shared.isEnabled = newValue
                            }
                    }

                    PreviewButtonRow(title: String(localized: "预览通知样式")) {
                        sendPreviewNotification(
                            title: String(localized: "「餐饮」预算超支了"),
                            body: String(localized: "已花 ¥2,340，超了预算 ¥340"),
                            category: TodoNotificationCategory.budgetOverrun
                        )
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: HoloSpacing.md) {
                        DetailNoteCard(text: String(localized: "某个预算超支的当天提醒一次，之后不再重复；花销降回预算以内后，再次超支才会再提醒——不会天天念叨。"))

                        VStack(spacing: 0) {
                            DetailToggleRow(icon: "chart.bar.fill", title: String(localized: "预算超支提醒"), isOn: $enabled, disabled: !notificationService.isAuthorized)
                                .onChange(of: enabled) { _, newValue in
                                    BudgetOverrunNotificationService.shared.isEnabled = newValue
                                }
                        }
                        .background(Color.holoCardBackground)
                        .cornerRadius(HoloRadius.md)
                        .opacity(notificationService.isAuthorized ? 1 : 0.5)

                        PreviewButtonRow(title: String(localized: "预览通知样式")) {
                            sendPreviewNotification(
                                title: String(localized: "「餐饮」预算超支了"),
                                body: String(localized: "已花 ¥2,340，超了预算 ¥340"),
                                category: TodoNotificationCategory.budgetOverrun
                            )
                        }
                    }
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.vertical, HoloSpacing.sm)
                }
                .background(Color.holoBackground)
                .navigationTitle("预算超支提醒")
                #if canImport(UIKit)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            }
        }
        .task {
            enabled = BudgetOverrunNotificationService.shared.isEnabled
        }
    }
}

// MARK: - 详情页共用组件

/// 详情页说明卡
private struct DetailNoteCard: View {

    let text: String

    var body: some View {
        if HoloUIRollout.isPersonalV3Enabled() {
            HoloFootnote(text: text)
                .padding(.vertical, 4)
        } else {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.system(size: 14))
                    .foregroundColor(.holoTextSecondary)
                    .padding(.top, 2)

                Text(text)
                    .font(.holoCaption)
                    .foregroundColor(.holoTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.holoCardBackground)
            .cornerRadius(HoloRadius.md)
        }
    }
}

/// 详情页开关行：图标 + 名称（可带 PLUS 徽章）+ Toggle
private struct DetailToggleRow: View {

    let icon: String
    var iconColor: Color = .holoPrimary
    let title: String
    var plusBadge: Bool = false
    let isOn: Binding<Bool>
    var disabled: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 用户拨动开关时带动画写回：下方随开关出现的时间行展开/收起，不硬跳
    private var animatedIsOn: Binding<Bool> {
        isOn.animation(HoloAnimation.resolved(HoloAnimation.standard, reduceMotion: reduceMotion))
    }

    var body: some View {
        if HoloUIRollout.isPersonalV3Enabled() {
            NotificationDetailTogglePaperRow(title: title, plusBadge: plusBadge, isOn: animatedIsOn, disabled: disabled)
        } else {
            HStack(spacing: 10) {
                NotificationSettingsIconBlock(systemName: icon, tint: iconColor)

                Text(title)
                    .font(.holoBody)
                    .foregroundColor(.holoTextPrimary)

                if plusBadge {
                    NotificationSettingsPlusBadge()
                }

                Spacer()

                Toggle("", isOn: animatedIsOn)
                    .labelsHidden()
                    .tint(.holoPrimary)
                    .disabled(disabled)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }
}

/// 详情页时间行：可带前缀文本（如「周一」）+ 时分选择器
private struct DetailTimeRow: View {

    let title: String
    var prefix: String? = nil
    let time: Binding<Date>
    var disabled: Bool = false
    var onChange: () -> Void = {}

    var body: some View {
        if HoloUIRollout.isPersonalV3Enabled() {
            NotificationDetailTimePaperRow(
                title: title,
                prefix: prefix,
                time: time,
                disabled: disabled,
                onChange: onChange
            )
        } else {
            HStack(spacing: 10) {
                NotificationSettingsIconBlock(systemName: "clock", tint: .holoTextSecondary)

                Text(title)
                    .font(.holoBody)
                    .foregroundColor(.holoTextPrimary)

                Spacer()

                if let prefix {
                    Text(prefix)
                        .font(.holoCaption)
                        .foregroundColor(.holoPrimaryDark)
                }

                DatePicker("", selection: time, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .disabled(disabled)
                    .onChange(of: time.wrappedValue) { _, _ in
                        onChange()
                    }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }
}

/// 「预览通知样式」行：发送一条该类真实格式的即时通知
private struct PreviewButtonRow: View {

    let title: String
    let action: () -> Void

    var body: some View {
        if HoloUIRollout.isPersonalV3Enabled() {
            NotificationPreviewPaperButton(title: title, action: action)
        } else {
            Button(action: action) {
                HStack(spacing: 10) {
                    NotificationSettingsIconBlock(systemName: "eye", tint: .holoPrimary)

                    Text(title)
                        .font(.holoBody)
                        .foregroundColor(.holoPrimary)

                    Spacer()

                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.holoPrimary.opacity(0.6))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.holoPrimary.opacity(0.08))
                .cornerRadius(HoloRadius.md)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// 30pt 圆角小底块图标（首页行与详情行共用）
private struct NotificationSettingsIconBlock: View {

    let systemName: String
    let tint: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(tint)
            .frame(width: 30, height: 30)
            .background(tint.opacity(0.12))
            .cornerRadius(HoloRadius.sm)
    }
}

/// PLUS 小胶囊徽章（holoToolInset 底 / holoToolWarning 字：两模式对比达标）
private struct NotificationSettingsPlusBadge: View {

    var body: some View {
        Text("PLUS")
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.holoToolWarning)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.holoToolInset)
            .cornerRadius(5)
    }
}

// MARK: - Preview 通知发送

/// 发送一条即时预览通知（identifier 带 preview 前缀，不与真实排程冲突）
private func sendPreviewNotification(title: String, body: String, category: String) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    content.categoryIdentifier = category

    let request = UNNotificationRequest(
        identifier: "holo.preview.\(category).\(Int(Date().timeIntervalSince1970))",
        content: content,
        trigger: nil
    )

    Task {
        try? await UNUserNotificationCenter.current().add(request)
    }
}

/// (hour, minute) → 同日的 Date（DatePicker 绑定用）
private func notificationTimeDate(_ time: (hour: Int, minute: Int)) -> Date {
    var comps = DateComponents()
    comps.hour = time.hour
    comps.minute = time.minute
    return Calendar.current.date(from: comps) ?? Date()
}

// MARK: - Preview

#Preview {
    NotificationSettingsView()
}
