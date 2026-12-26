//
//  SettingsPaperHost.swift
//  Holo
//
//  设置主页纸本版宿主（2026-12-02 R2 B1）：承载统一页头、行值异步读入、全部二级页推入（不再弹第二个抽屉）
//  与账号退出/删除两个 alert。窄屏单列使用；iPad 宽屏双栏沿用旧 SettingsView 路径（功能完整）。
//

import SwiftUI
import CloudKit
import AuthenticationServices

struct SettingsPaperHost: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.holoContentWidth) private var settingsContentWidth
    @ObservedObject private var authService = AppleSignInAuthService.shared
    @ObservedObject private var iCloudSyncStatus = ICloudSyncStatusService.shared
    @ObservedObject private var aiConsent = HoloAIDataProcessingConsent.shared
    @ObservedObject private var aiModuleCoordinator = HoloAIModuleCoordinator.shared
    @ObservedObject private var appLockSettings = AppLockSettings.shared
    @ObservedObject private var darkModeManager = DarkModeManager.shared

    @ObservedObject private var notificationService = TodoNotificationService.shared

    /// true = 在外层导航栈内被推入（左上返回箭头）；false = 自带导航栈的弹层（左上关闭叉）
    let isPushed: Bool
    let isSplitLayout: Bool
    let initialRoute: InitialRoute?
    let onReturnHome: (() -> Void)?
    let loadStickerCount: () -> Int
    let thoughtAIScopeSheet: () -> AnyView
    let thoughtSettingsSheet: () -> AnyView
    #if DEBUG
    /// DEBUG 专用：旧版「开发者选项」折叠区内容由 SettingsView 原样传入（口径 6：旧调试口子逐字不动）
    let developerOptions: AnyView
    #endif

    @State private var stickerCount = 0
    @State private var dataRecordsTotal: Int?
    @State private var excludedTagCount: Int?

    enum InitialRoute: Equatable {
        case appearance

        fileprivate var pushRoute: PushRoute {
            switch self {
            case .appearance: return .appearance
            }
        }
    }

    fileprivate enum PushRoute: String, Hashable, Identifiable {
        case appearance
        case appLock
        case iCloudSync
        case notifications
        case holoAI
        case aiConsent
        case help
        case about

        var id: String { rawValue }
    }

    // 二级页推入（窄屏单一路标）与双栏右栏选中路由（iPad 834pt 竖屏及横屏默认展示外观）
    @State private var activeRoute: PushRoute?
    @State private var selectedSplitRoute: PushRoute = .appearance
    @State private var didApplyInitialRoute = false

    private func openPushRoute(_ route: PushRoute) {
        if isSplitLayout {
            selectedSplitRoute = route
        } else {
            activeRoute = route
        }
    }

    // 自带 NavigationStack 或表单类二级页（单通道承载，避免 macOS 多 sheet 互吞）
    private enum ModalSheet: String, Identifiable {
        case stickerLibrary
        case recycleBin
        case dataManagement
        case financeTransfer
        case calendar
        case thoughtAIScope
        case privacyPolicy
        case thoughtSettings
        case feedback
        case developerOptions

        var id: String { rawValue }
    }
    @State private var activeModalSheet: ModalSheet?

    @State private var showSignOutConfirmation = false
    @State private var showDeleteConfirmation = false
    @State private var deleteConfirmText = ""
    @State private var isDeletingAccountData = false
    @State private var accountDataDeletionMessage: String?
    @State private var accountDataDeletionFailed = false
    @State private var appleRevocationNeedsUserAction = false
    @State private var lastDeletedObjectCount = 0

    #if DEBUG
    init(
        isPushed: Bool,
        isSplitLayout: Bool,
        initialRoute: InitialRoute? = nil,
        onReturnHome: (() -> Void)? = nil,
        loadStickerCount: @escaping () -> Int,
        thoughtAIScopeSheet: @escaping () -> AnyView,
        thoughtSettingsSheet: @escaping () -> AnyView,
        @ViewBuilder developerOptions: () -> some View
    ) {
        self.isPushed = isPushed
        self.isSplitLayout = isSplitLayout
        self.initialRoute = initialRoute
        self.onReturnHome = onReturnHome
        self.loadStickerCount = loadStickerCount
        self.thoughtAIScopeSheet = thoughtAIScopeSheet
        self.thoughtSettingsSheet = thoughtSettingsSheet
        self.developerOptions = AnyView(developerOptions())
    }
    #else
    init(
        isPushed: Bool,
        isSplitLayout: Bool,
        initialRoute: InitialRoute? = nil,
        onReturnHome: (() -> Void)? = nil,
        loadStickerCount: @escaping () -> Int,
        thoughtAIScopeSheet: @escaping () -> AnyView,
        thoughtSettingsSheet: @escaping () -> AnyView
    ) {
        self.isPushed = isPushed
        self.isSplitLayout = isSplitLayout
        self.initialRoute = initialRoute
        self.onReturnHome = onReturnHome
        self.loadStickerCount = loadStickerCount
        self.thoughtAIScopeSheet = thoughtAIScopeSheet
        self.thoughtSettingsSheet = thoughtSettingsSheet
    }
    #endif

    var body: some View {
        Group {
            if isSplitLayout {
                splitPaperLayout
            } else {
                singleColumnPaperLayout
                    .navigationDestination(item: $activeRoute) { route in
                        routeDestinationView(for: route)
                    }
                    .swipeBackToDismiss(isEnabled: !hasPushedSubpage, ignoreNavigationStack: isPushed) {
                        closeSettings()
                    }
            }
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .task {
            await authService.refreshCredentialState()
            await iCloudSyncStatus.refreshAccountStatus()
            await loadRowValues()
        }
        .onAppear {
            guard !didApplyInitialRoute, let route = initialRoute?.pushRoute else { return }
            didApplyInitialRoute = true
            if isSplitLayout {
                selectedSplitRoute = route
            } else {
                DispatchQueue.main.async {
                    activeRoute = route
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .visualAssetsDidChange)) { _ in
            stickerCount = loadStickerCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: .todoDataDidChange)) { _ in
            Task { await loadDataRecordsTotal() }
        }
        // 以下页面各自自带 NavigationStack，且含数据删除 / 相机 / 系统选择器等重交互，
        // 直接推入会形成「栈中栈」（iOS 26 卡死转场红线）。单通道 sheet 承载，避免 macOS 吞弹窗。
        .sheet(item: $activeModalSheet) { sheet in
            switch sheet {
            case .stickerLibrary:
                VisualAssetLibraryView()
            case .recycleBin:
                RecycleBinView()
            case .dataManagement:
                DataManagementView()
            case .financeTransfer:
                SettingsFinanceTransferPage()
            case .calendar:
                SettingsSheetShell(String(localized: "日历接入")) {
                    ScheduleSettingsSection(showsSectionHeader: false)
                }
            case .thoughtAIScope:
                thoughtAIScopeSheet()
            case .thoughtSettings:
                thoughtSettingsSheet()
            case .privacyPolicy:
                LegalDocumentSheet(documentType: .privacyPolicy)
            case .feedback:
                FeedbackSheet()
            case .developerOptions:
                #if DEBUG
                NavigationStack {
                    ScrollView(showsIndicators: false) {
                        developerOptions
                            .padding(.horizontal, HoloSpacing.page)
                            .padding(.vertical, HoloSpacing.md)
                    }
                    .background(Color.holoToolBackground)
                    .navigationTitle("开发者选项")
                    #if canImport(UIKit)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        ToolbarItem(placement: HoloToolbarPlacement.navLeading) {
                            Button("关闭") { activeModalSheet = nil }
                        }
                    }
                }
                #else
                EmptyView()
                #endif
            }
        }
        .alert("退出 Apple 登录？", isPresented: $showSignOutConfirmation) {
            Button("取消", role: .cancel) {}
            Button("退出登录", role: .destructive) {
                authService.signOut()
            }
        } message: {
            Text("退出登录只会清除 Holo 的本地登录状态，不会删除本机数据，也不会删除 iCloud 云端数据。")
        }
        .interactiveDismissDisabled(isDeletingAccountData)
        .alert("删除 Holo 账号与数据？", isPresented: $showDeleteConfirmation) {
            TextField("输入「删除」以确认", text: $deleteConfirmText)
            Button("取消", role: .cancel) {
                deleteConfirmText = ""
            }
            Button("确认永久删除", role: .destructive) {
                deleteConfirmText = ""
                Task { await deleteAccountAndData() }
            }
            .disabled(deleteConfirmText.trimmingCharacters(in: .whitespacesAndNewlines) != "删除")
        } message: {
            Text("此操作不可撤销，将永久删除本机 Holo 数据、附件、AI 记忆、缓存和登录状态，并在系统同步后尝试删除 iCloud 数据。请输入「删除」以继续。")
        }
    }

    // MARK: - 行值

    private var notificationValue: String {
        let daily = DailyBriefScheduler.shared
        var enabledCount = 0
        if HabitReminderScheduler.shared.isEnabled { enabledCount += 1 }
        if WeeklyBriefScheduler.shared.isEnabled { enabledCount += 1 }
        if WeeklyReviewScheduler.shared.isEnabled { enabledCount += 1 }
        if BillDueReminderScheduler.shared.isEnabled { enabledCount += 1 }
        if BudgetOverrunNotificationService.shared.isEnabled { enabledCount += 1 }
        if MemoryInsightScheduleSettings.shared.weeklyReminderEnabled
            || MemoryInsightScheduleSettings.shared.monthlyReminderEnabled { enabledCount += 1 }
        return SettingsRowValues.notificationValue(
            authorized: notificationService.isAuthorized,
            dailyEnabled: daily.isEnabled,
            dailyTime: daily.reminderTime,
            enabledCount: enabledCount
        )
    }

    private var syncInput: SettingsRowValues.SyncInput {
        let account: SettingsRowValues.SyncAccount
        switch iCloudSyncStatus.accountStatus {
        case .available: account = .available
        case .noAccount: account = .noAccount
        default: account = .other
        }
        return SettingsRowValues.SyncInput(
            isCloudKitAvailable: CloudKitRuntimeAvailability.isAvailable,
            hasError: iCloudSyncStatus.lastErrorMessage != nil,
            isSyncing: iCloudSyncStatus.isSyncing,
            isInitialSyncPending: iCloudSyncStatus.isInitialSyncPending,
            account: account
        )
    }

    private var accountSubtitle: String {
        if authService.isSignedIn {
            return String(localized: "已通过 Apple 登录 Holo")
        }
        if authService.status == .credentialRevoked {
            return String(localized: "Apple 登录已失效，请重新登录")
        }
        return String(localized: "登录后可检查 iCloud 同步状态")
    }

    private func loadRowValues() async {
        stickerCount = await MainActor.run { loadStickerCount() }
        excludedTagCount = await MainActor.run {
            ThoughtRepository().countExcludedTags()
        }
        await loadDataRecordsTotal()
    }

    private func loadDataRecordsTotal() async {
        let counts = await RecycleBinService.shared.moduleDataCounts()
        dataRecordsTotal = counts.values.reduce(0, +)
    }

    // MARK: - 回首页

    private var hasPushedSubpage: Bool {
        activeRoute != nil
    }

    // 重看新手引导 = 重新打开「选一扇门」首屏；重看新人笔记 = 打开「如何使用 Holo」说明页
    private func replayCoachTour() {
        leaveToHome()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            OnboardingDoorFlowCoordinator.shared.reopenFromActionCard()
        }
    }

    private func replayWelcomeNote() {
        leaveToHome()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            OnboardingDoorFlowCoordinator.shared.showGuideSheet = true
        }
    }

    private func leaveToHome() {
        if let onReturnHome {
            onReturnHome()
        } else {
            dismiss()
        }
    }

    private func closeSettings() {
        if isPushed {
            dismiss()
        } else {
            leaveToHome()
        }
    }

    // MARK: - 删除账号

    private func deleteAccountAndData() async {
        guard !isDeletingAccountData else { return }
        isDeletingAccountData = true
        accountDataDeletionMessage = nil
        accountDataDeletionFailed = false
        defer { isDeletingAccountData = false }

        do {
            let result = try await AccountDataDeletionService.shared.deleteAccountAndLocalData()
            let revocation = await authService.completeAccountDeletion()
            UserAvatarRepository.shared.resetPublishedStateAfterAccountDeletion()
            lastDeletedObjectCount = result.deletedObjectCount
            appleRevocationNeedsUserAction = revocation.needsUserAction
            accountDataDeletionMessage = AccountDeletionFeedback.message(
                deletedObjectCount: result.deletedObjectCount, revocation: revocation)
        } catch {
            accountDataDeletionFailed = true
            appleRevocationNeedsUserAction = false
            accountDataDeletionMessage = String(localized: "删除失败：\(error.localizedDescription)")
        }
    }

    /// 删除后重试撤销 Apple 登录授权：重新走一次系统授权拿新鲜凭证（本机数据已经清完，不会重来）。
    private func retryAppleRevocation() async {
        guard !isDeletingAccountData else { return }
        isDeletingAccountData = true
        defer { isDeletingAccountData = false }
        let revocation = await authService.retryAppleRevocationAfterDeletion()
        appleRevocationNeedsUserAction = revocation.needsUserAction
        accountDataDeletionMessage = AccountDeletionFeedback.message(
            deletedObjectCount: lastDeletedObjectCount, revocation: revocation)
    }

    // MARK: - 纸本单列 / iPad 双栏布局

    private var singleColumnPaperLayout: some View {
        VStack(spacing: 0) {
            HoloPageHeader(
                title: String(localized: "设置"),
                style: .large,
                onBack: closeSettings,
                backSystemName: isPushed ? "chevron.left" : "xmark",
                backAccessibilityLabel: String(localized: isPushed ? "返回" : "关闭设置"),
                topInset: 8
            )
            settingsPaperPageView
        }
    }

    /// iPad 宽屏与竖屏 834pt 纸本双栏：左列 6 组无卡属性导航 + 右栏直出选中子页
    private var splitPaperLayout: some View {
        let masterWidth = HoloLayoutPolicy.masterColumnWidth(forSplitWidth: settingsContentWidth ?? 834)
        return VStack(spacing: 0) {
            #if os(macOS)
            HoloMacWorkspaceHeader {
                HoloMacHeaderTitle(title: String(localized: "设置"))
            }
            #endif
            HStack(spacing: 0) {
            VStack(spacing: 0) {
                // macOS：「设置」在窗口标题栏，左栏直接从账号条开始
                #if !os(macOS)
                HoloPageHeader(
                    title: String(localized: "设置"),
                    style: .large,
                    onBack: nil,
                    topInset: 8
                )
                #endif
                settingsPaperPageView
            }
            .frame(width: masterWidth)
            .background(Color.holoToolBackground.ignoresSafeArea())

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(width: 0.5)
                .ignoresSafeArea()

            NavigationStack {
                routeDestinationView(for: selectedSplitRoute)
                    #if os(macOS)
                    .frame(maxWidth: 660, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    #endif
            }
            .id(selectedSplitRoute)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.holoToolBackground.ignoresSafeArea())
        }
        }
    }

    private var settingsPaperPageView: some View {
        SettingsPaperPage(
            isPushed: isPushed,
            selectedRouteId: isSplitLayout ? selectedSplitRouteId : nil,
            onClose: { dismiss() },
            appearanceValue: darkModeManager.currentSetting.displayName,
            notificationValue: notificationValue,
            stickerValue: SettingsRowValues.stickerValue(count: stickerCount),
            iCloudValue: SettingsRowValues.iCloudValue(syncInput),
            dataRecordsValue: SettingsRowValues.dataRecordsValue(total: dataRecordsTotal),
            calendarValue: nil,
            appLockValue: SettingsRowValues.appLockValue(enabled: appLockSettings.isEnabled),
            aiConsentValue: SettingsRowValues.aiConsentValue(granted: aiConsent.isGranted),
            thoughtScopeValue: SettingsRowValues.thoughtScopeValue(tagCount: excludedTagCount),
            holoAIValue: aiModuleCoordinator.settingsSummaryText,
            versionValue: SettingsRowValues.versionValue(
                short: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ),
            isSignedIn: authService.isSignedIn,
            accountSubtitle: accountSubtitle,
            accountErrorText: authService.errorMessage != nil
                ? String(localized: "暂时无法确认登录状态，请重试 Apple 登录")
                : nil,
            accountDataDeletionMessage: accountDataDeletionMessage,
            accountDataDeletionFailed: accountDataDeletionFailed,
            appleRevocationNeedsUserAction: appleRevocationNeedsUserAction,
            onRetryAppleRevocation: { Task { await retryAppleRevocation() } },
            showsThoughtExcerpt: Binding(
                get: { HoloWidgetPrivacySettings.showsThoughtExcerpt },
                set: { visible in
                    HoloWidgetPrivacySettings.setShowsThoughtExcerpt(visible)
                    Task { @MainActor in
                        HoloWidgetSnapshotService.shared.refreshThoughtMemorySnapshot()
                    }
                }
            ),
            onOpenAppearance: { openPushRoute(.appearance) },
            onOpenStickerLibrary: { activeModalSheet = .stickerLibrary },
            onOpenNotifications: { openPushRoute(.notifications) },
            onOpenICloudSync: { openPushRoute(.iCloudSync) },
            onOpenRecycleBin: { activeModalSheet = .recycleBin },
            onOpenDataManagement: { activeModalSheet = .dataManagement },
            onOpenFinanceTransfer: { activeModalSheet = .financeTransfer },
            onOpenCalendar: { activeModalSheet = .calendar },
            onOpenAppLock: { openPushRoute(.appLock) },
            onOpenAIConsent: { openPushRoute(.aiConsent) },
            onOpenThoughtAIScope: { activeModalSheet = .thoughtAIScope },
            onOpenPrivacyPolicy: { activeModalSheet = .privacyPolicy },
            onOpenHoloAISettings: { openPushRoute(.holoAI) },
            onOpenThoughtSettings: { activeModalSheet = .thoughtSettings },
            onOpenHelp: { openPushRoute(.help) },
            onOpenFeedback: { activeModalSheet = .feedback },
            onOpenAbout: { openPushRoute(.about) },
            onOpenDeveloperOptions: {
                #if DEBUG
                activeModalSheet = .developerOptions
                #endif
            },
            onSignInCompletion: {
                Task { await iCloudSyncStatus.refreshAccountStatus() }
            },
            onSignOut: { showSignOutConfirmation = true },
            onDeleteAccount: { showDeleteConfirmation = true }
        )
    }

    private var selectedSplitRouteId: String {
        switch selectedSplitRoute {
        case .appearance: return "appearance"
        case .notifications: return "notifications"
        case .iCloudSync: return "iCloudSync"
        case .appLock: return "appLock"
        case .aiConsent: return "aiConsent"
        case .holoAI: return "holoAI"
        case .help: return "help"
        case .about: return "about"
        }
    }

    @ViewBuilder
    private func routeDestinationView(for route: PushRoute) -> some View {
        switch route {
        case .appearance:
            SettingsAppearancePaperPage(showsBackButton: !isSplitLayout)
        case .appLock:
            SettingsAppLockPage(showsBackButton: !isSplitLayout)
        case .iCloudSync:
            SettingsICloudSyncPaperPage(showsBackButton: !isSplitLayout)
        case .notifications:
            NotificationSettingsView(isPushed: true, showsBackButton: !isSplitLayout)
        case .holoAI:
            HoloAIUserSettingsView.makePaperContent(
                discoveryState: DiscoveryLocalService.shared.settingsDetailState,
                discoveryService: DiscoveryLocalService.shared,
                onOpenMemoryGallery: {
                    leaveToHome()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        DeepLinkState.shared.navigate(to: .memoryGallery(focusNewMemories: false))
                    }
                },
                isPushed: true,
                showsBackButton: !isSplitLayout
            )
        case .aiConsent:
            AIDataProcessingConsentView(isPushed: true, showsBackButton: !isSplitLayout)
        case .help:
            SettingsHelpPushPage(
                onReplayCoachTour: replayCoachTour,
                onReplayWelcomeNote: replayWelcomeNote,
                showsBackButton: !isSplitLayout
            )
        case .about:
            AboutView(
                onReplayCoachTour: replayCoachTour,
                onReplayWelcomeNote: replayWelcomeNote,
                isPushed: true,
                showsBackButton: !isSplitLayout
            )
        }
    }
}

/// 使用帮助推入页（纸本行件；动作与旧 SettingsHelpPage 一致）
struct SettingsHelpPushPage: View {
    @Environment(\.dismiss) private var dismiss
    let onReplayCoachTour: () -> Void
    let onReplayWelcomeNote: () -> Void
    var showsBackButton = true

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(title: String(localized: "使用帮助"), style: .compact, onBack: showsBackButton ? { dismiss() } : nil, topInset: 8)
            ScrollView(showsIndicators: false) {
                HoloPropertyList {
                    HoloPropertyRow(
                        title: "重看新手引导",
                        value: "再看看第一次打开的样子",
                        action: onReplayCoachTour
                    )
                    HoloPropertyRow(
                        title: "重看新人笔记",
                        value: "查看 Holo 的使用说明",
                        action: onReplayWelcomeNote
                    )
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 12)
                .holoContentColumn(paintsBackground: false)
            }
            .clipped()
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .swipeBackToDismiss(isEnabled: showsBackButton, ignoreNavigationStack: true) { dismiss() }
    }
}
