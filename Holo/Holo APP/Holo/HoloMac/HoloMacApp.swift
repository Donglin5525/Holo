//
//  HoloMacApp.swift
//  HoloMac
//
//  Holo Mac 版入口：
//  - 纸本工作台多模块外壳（MacModuleRootView）；
//  - 原生顶部菜单栏对齐全套桌面快捷键（⌘1–8 切模块 / ⌘, 设置 / ⌘K 命令面板 / ⌘⌥S 侧边栏 / ⌘N 新建 / ⌘F 搜索）；
//    ⌘K / ⌘F / ⌘⌥S 并入系统「显示」菜单，不另起一个名字相近的「视图」菜单；
//  - 补齐轻量化冷启动基础服务（iCloud 账号预热、长期记忆 V2 迁移、学习映射迁移、授权撤回清理）。
//

import SwiftUI
import AppKit
import CoreText
import os.log

/// Mac 端应用代理：负责启动期注册无弹窗静默远程推送（接收 CloudKit 变更提醒），
/// 并在切回窗口时按冷却策略自动轻推同步。
@MainActor
final class HoloMacAppDelegate: NSObject, NSApplicationDelegate {
    private static let logger = Logger(subsystem: "com.tangyuxuan.Holo", category: "MacRemotePush")
    private var hasActivatedOnce = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 通知代理 + 类别注册必须最先做（与 iOS HoloApp 同序）：
        // - macOS 只把启动早期的「点通知拉起 App」响应交给代理，晚于首帧设置会丢掉这次点击；
        // - 没设代理时 App 在前台不显示任何通知——用户正开着 Holo 写东西，提醒恰恰不响；
        // - 类别没注册时通知没有「完成 / 延期」按钮。
        // 此前 Mac 入口从未做这两步，本机创建的任务提醒即便排上也是哑的。
        TodoNotificationService.shared.setupDelegate()
        TodoNotificationService.shared.registerNotificationCategories()

        // 产品埋点：启动尝试（与 iOS 同一位置；失败静默）
        HoloProductAnalytics.shared.trackLaunchAttempt(background: false)
        // 上次崩溃 / 卡顿诊断补报：不等业务库就绪——启动早期就崩的用户等不到那一步
        Task { await HoloProductAnalytics.shared.uploadPendingDiagnosticsIfNeeded() }

        if CloudKitRuntimeAvailability.isAvailable {
            // 无参注册只开通静默远程推送通道（CloudKit 订阅依赖），不弹系统通知权限窗
            NSApplication.shared.registerForRemoteNotifications()
        }
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Self.logger.info("Mac 静默远程通知注册失败（不影响本地使用）：\(error.localizedDescription, privacy: .public)")
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // 冷启动首次激活时 NSPersistentCloudKitContainer 会自动跑首轮同步，跳过重复轻推
        guard hasActivatedOnce else {
            hasActivatedOnce = true
            return
        }
        if CloudKitRuntimeAvailability.isAvailable {
            Task { await ICloudSyncStatusService.shared.nudgeSyncOnForegroundIfNeeded() }
        }
    }
}

@main
struct HoloMacApp: App {
    @NSApplicationDelegateAdaptor(HoloMacAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Self.registerBundledFonts()
        // 理解引擎授权撤回监听 + 长期记忆/分类学习幂等迁移（与 iOS HoloApp 对齐）
        UnderstandingConsentSweeper.install(.holoAIDataProcessingConsentDidChange)
        HoloAILifecycleInvalidator.installObservers()
        HoloLongTermMemoryStore.performSemanticV2MigrationIfNeeded()
        CategoryLearnedMapping.migrateOldFormatKeys()

        // 冷启动即预热 iCloud 账号状态：让设置页同步状态与首次恢复判断第一时间准确
        if CloudKitRuntimeAvailability.isAvailable {
            _ = ICloudSyncStatusService.shared
            Task { await ICloudSyncStatusService.shared.warmUpAccountStatus() }
        }

        // V3 Phase 1：存量想法-主题关系一次性回填 ThoughtTopicLink（幂等，后台执行）
        ThoughtTopicLinkBackfillBootstrap.performIfNeeded()

        // V3 Phase 2：本机语义索引冷启动装配（幂等；内部自行等 Core Data 就绪）
        Task.detached(priority: .utility) {
            await ThoughtSemanticPipeline.shared.bootstrap()
        }

        // Mac 桌面小组件快照同步：监听各域数据变更自动刷新共享容器与 WidgetKit 时间线
        HoloWidgetSnapshotService.shared.startObserving()

        // 注意：此处不再主线程同步 prepareIfNeeded——连接改为 MacAppRootView 后台执行（带 45s 超时保护）。

        #if DEBUG
        // 验收工具：--snapshot 让主窗口自己离屏落盘（被别的窗口盖住时也能后台走查）
        MacDebugWindowSnapshot.installIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--ime-diag") {
                    MacEditorIMEDiagnosticView()
                } else {
                    MacAppRootView()
                }
                #else
                MacAppRootView()
                #endif
            }
            .onOpenURL { url in
                DeepLinkState.shared.handle(url: url)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            // 应用菜单「设置…」（⌘,）：直达双栏纸本设置页
            CommandGroup(replacing: .appSettings) {
                Button(String(localized: "设置…")) {
                    HoloShortcutBus.shared.post(.openSettings)
                }
                .keyboardShortcut(",", modifiers: .command)
                .accessibilityIdentifier("mac.menu.settings")
            }

            // 文件菜单「新建」（⌘N）：统一由快捷键总线分发给当前模块
            CommandGroup(replacing: .newItem) {
                Button(String(localized: "新建")) {
                    HoloShortcutBus.shared.post(.newItemAtCurrentModule)
                }
                .keyboardShortcut("n", modifiers: .command)
                .accessibilityIdentifier("mac.menu.newItem")
            }

            // 任意模块直接写想法（flomo 口径：随时记一笔，不用先切到想法页）
            CommandGroup(after: .newItem) {
                Button(String(localized: "新想法")) {
                    NotificationCenter.default.post(name: .macQuickCaptureThought, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }

            // 并入系统「显示」菜单（紧随系统自带的边栏开关之后）。此前另起了一个叫「视图」的
            // 菜单，与系统的「显示」并列，两个名字相近的菜单容易找错
            CommandGroup(after: .sidebar) {
                Button(String(localized: "快速命令面板")) {
                    HoloShortcutBus.shared.post(.openCommandPalette)
                }
                .keyboardShortcut("k", modifiers: .command)

                Button(String(localized: "在当前模块搜索")) {
                    HoloShortcutBus.shared.post(.searchInCurrentModule)
                }
                .keyboardShortcut("f", modifiers: .command)

                Divider()

                Button(String(localized: "展开 / 收起侧边栏")) {
                    HoloShortcutBus.shared.post(.toggleSidebar)
                }
                .keyboardShortcut("s", modifiers: [.command, .option])

                #if DEBUG
                Divider()
                Button(String(localized: "同步验证页")) {
                    openWindow(id: "mac-sync-verify")
                }
                .accessibilityIdentifier("mac.menu.syncVerify")
                Button(String(localized: "编辑器 IME 自检")) {
                    openWindow(id: "mac-ime-diag")
                }
                .accessibilityIdentifier("mac.menu.imeDiag")
                #endif
            }

            // 前往菜单（⌘1…⌘8）：严格按侧边栏视觉顺序 1:1 锁定（不含已移除的健康入口）
            CommandMenu(String(localized: "前往")) {
                Button(String(localized: "上一个模块")) {
                    NotificationCenter.default.post(name: .macCycleModule, object: -1)
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                Button(String(localized: "下一个模块")) {
                    NotificationCenter.default.post(name: .macCycleModule, object: 1)
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                Divider()
                ForEach(HoloSidebarDestination.platformCases) { dest in
                    if let number = dest.shortcutNumber {
                        Button(dest.title) {
                            HoloShortcutBus.shared.post(.goToSidebar(dest))
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
                    }
                }
            }
        }

        #if DEBUG
        WindowGroup("同步验证页", id: "mac-sync-verify") {
            MacSyncVerifyView()
                .frame(minWidth: 720, minHeight: 520)
        }

        /// IME 组字回归自检（2026-10-26 灾难级组字 bug 防回归）：
        /// `open HoloMac.app --args --ime-diag` 自动开跑，结果见窗口与 os_log（MacIMEDiag）
        WindowGroup("编辑器 IME 自检", id: "mac-ime-diag") {
            MacEditorIMEDiagnosticView()
        }
        #endif
    }

    /// 主工作台容器：由 MacModuleRootView 承载完整纸本侧边栏与多模块切换
    static func makeWorkspaceRoot() -> some View {
        MacModuleRootView()
    }

    /// 注册随包字体（macOS 不走 UIAppFonts，需进程级注册后 SwiftUI/AppKit 才能解析 HoloNoteSerif / HoloNoteHand）
    private static func registerBundledFonts() {
        let fontNames = [
            "HoloNoteSerif-Regular",
            "HoloNoteSerif-Bold",
            "HoloNoteHand-Regular",
            "HoloNoteHand-Bold"
        ]
        for name in fontNames {
            let url = Bundle.main.url(forResource: name, withExtension: "ttf")
                ?? Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "ThoughtFonts")
                ?? Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Resources/ThoughtFonts")
            if let url {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }

    // MARK: - 库就绪后的启动链

    /// 与 iOS HoloApp 启动链对齐（全部幂等）
    static func runOrganizationStartup() async {
        await CoreDataStack.shared.waitUntilReady()

        let repository = ThoughtRepository()
        repository.backfillTagAssignmentsIfNeeded()
        repository.normalizeExistingTags()
        repository.migrateLegacyThoughtIndexIfNeeded()

        FinanceProjectIncomeDetachBootstrap.performIfNeeded()
        TaskExecutionMigration.runIfNeeded()
        TodoListEphemeralMigration.runIfNeeded()

        _ = HoloPeriodReplayCoordinator.shared
        // 冷启动恢复上次未领取的云端分析任务（与 iOS 启动链同口径；结果云端暂存 ≤7 天）
        if HoloAIFeatureFlags.agentRuntimeEnabled {
            HoloCloudAnalysisService.shared.recoverIfNeeded()
        }
        GoalMilestoneAnnouncer.shared.startObserving()
        HoloReplayDigestObserver.startObserving()
        HoloReportUnderstandingCoordinator.startObserving()

        ThoughtOrganizationQueue.shared.startObservingNetwork()
        ThoughtOrganizationQueue.shared.rebuildFromDatabase(coldStart: true)
        Task {
            await AppleSignInAuthService.shared.refreshCredentialState()
            await HoloSubscriptionService.shared.refreshStatus()
        }
        Task {
            await CategoryLearningStore.shared.bootstrap()
            await ThoughtTagConvergenceJob.shared.resumePersistedJobIfNeeded()
        }

        // 产品埋点：首启事件 + 积压补报（独立于 AI 能力，iOS 在同一位置做）
        HoloProductAnalytics.shared.trackFirstLaunchIfNeeded()
        Task { await HoloProductAnalytics.shared.uploadIfNeeded() }

        // 通知权限状态 + 快照（变化才上报）；与 iOS 启动链同口径
        TodoNotificationService.shared.checkAuthorizationStatus()
        await HoloProductAnalytics.shared.trackNotificationPermissionSnapshot()

        // 各模块滚动提醒重排（目标风险 / 早报 / 习惯 / 周报 / 账单 / 预算 / 信用卡）。
        // 每个调度器自带「用户开关 + 系统授权」守卫：未授权或没开只清理不排期，
        // 不会在用户没要求时开通知。此前 Mac 从不重排 → 手机上开过的习惯 / 账单提醒在 Mac 永远不出。
        await HoloMacApp.rescheduleRollingReminders()
    }

    /// 与 iOS 启动链 / 回前台链同一组滚动提醒重排；波次间让出主线程
    @MainActor
    static func rescheduleRollingReminders() async {
        GoalNotificationService.shared.rescheduleAll()
        await Task.yield()
        await DailyBriefScheduler.shared.handleAppActivity()
        await HabitReminderScheduler.shared.handleAppActivity()
        await WeeklyBriefScheduler.shared.handleAppActivity()
        await WeeklyReviewScheduler.shared.handleAppActivity()
        await Task.yield()
        await BillDueReminderScheduler.shared.handleAppActivity()
        await BudgetOverrunNotificationService.shared.handleAppActivity()
        await BudgetCarryoverNotificationService.shared.handleAppActivity()
        await CreditCardDueReminderScheduler.shared.handleAppActivity()
    }
}


extension Notification.Name {
    /// 菜单「新想法」（⌘⇧N）：任意模块弹出想法编辑窗
    static let macQuickCaptureThought = Notification.Name("holo.mac.quickCaptureThought")
    /// 菜单「上/下一个模块」：object 为 +1 / -1
    static let macCycleModule = Notification.Name("holo.mac.cycleModule")
}
