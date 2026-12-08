//
//  HoloHomeScreenQuickActionService.swift
//  Holo
//
//  iOS 桌面长按 App 图标快捷操作（Home Screen Quick Actions）
//  支持 4 个高频瞬时录入入口 + 隐私友好的动态副标题，以及冷/热启动直达路由。
//

#if canImport(UIKit)
import CoreData
import Foundation
import UIKit

/// 桌面长按快捷操作定义（系统上限 4 项，顺序即菜单展示顺序）。
enum HoloHomeScreenQuickAction: String, CaseIterable, Equatable {
    case addTransaction = "com.holo.shortcut.addTransaction"
    case voiceAI = "com.holo.shortcut.voiceAI"
    case recordThought = "com.holo.shortcut.recordThought"
    case addTask = "com.holo.shortcut.addTask"

    var title: String {
        switch self {
        case .addTransaction:
            return String(localized: "记一笔")
        case .voiceAI:
            return String(localized: "语音问 Holo")
        case .recordThought:
            return String(localized: "写想法")
        case .addTask:
            return String(localized: "加待办")
        }
    }

    /// 遵循 iOS 原生快捷菜单的单色线性 SF Symbols 风格，自动适配浅色/深色与毛玻璃材质。
    var systemImageName: String {
        switch self {
        case .addTransaction:
            return "yensign.circle"
        case .voiceAI:
            return "waveform"
        case .recordThought:
            return "square.and.pencil"
        case .addTask:
            return "checklist"
        }
    }

    /// 对应的 App 内直达目标（全部对免费用户开放，不弹付费墙）。
    var deepLinkTarget: DeepLinkTarget {
        switch self {
        case .addTransaction:
            return .addTransaction
        case .voiceAI:
            return .ai(voiceInput: true)
        case .recordThought:
            return .recordThought
        case .addTask:
            return .addTask
        }
    }

    func subtitle(using snapshot: HoloHomeScreenQuickActionSnapshot) -> String {
        switch self {
        case .addTransaction:
            if snapshot.todayTransactionCount > 0 {
                return String(localized: "今日已记 \(snapshot.todayTransactionCount) 笔")
            }
            return String(localized: "快速记录收支")
        case .voiceAI:
            return String(localized: "直接开口说")
        case .recordThought:
            return String(localized: "捕捉此刻灵感")
        case .addTask:
            if snapshot.todayRemainingTaskCount > 0 {
                return String(localized: "今日剩余 \(snapshot.todayRemainingTaskCount) 项未完成")
            }
            return String(localized: "记下要做的事")
        }
    }

    func makeShortcutItem(snapshot: HoloHomeScreenQuickActionSnapshot) -> UIApplicationShortcutItem {
        UIApplicationShortcutItem(
            type: rawValue,
            localizedTitle: title,
            localizedSubtitle: subtitle(using: snapshot),
            icon: UIApplicationShortcutIcon(systemImageName: systemImageName),
            userInfo: nil
        )
    }
}

/// 动态副标题所需的状态快照（仅统计数量，不暴露金额或具体任务文本，保护公共场合隐私）。
struct HoloHomeScreenQuickActionSnapshot: Equatable {
    let todayTransactionCount: Int
    let todayRemainingTaskCount: Int

    static let empty = HoloHomeScreenQuickActionSnapshot(
        todayTransactionCount: 0,
        todayRemainingTaskCount: 0
    )
}

@MainActor
final class HoloHomeScreenQuickActionService {

    static let shared = HoloHomeScreenQuickActionService()

    private var observers: [NSObjectProtocol] = []
    private var isObserving = false
    private var pendingRefreshTask: Task<Void, Never>?
    private var lastAppliedSnapshot: HoloHomeScreenQuickActionSnapshot?

    private static let coalesceWindow: Duration = .seconds(2)

    private init() {}

    // MARK: - Pure Builders & Parsers

    static func buildShortcutItems(
        snapshot: HoloHomeScreenQuickActionSnapshot
    ) -> [UIApplicationShortcutItem] {
        HoloHomeScreenQuickAction.allCases.map { $0.makeShortcutItem(snapshot: snapshot) }
    }

    static func resolveAction(forType type: String) -> HoloHomeScreenQuickAction? {
        HoloHomeScreenQuickAction(rawValue: type)
    }

    static func resolveTarget(forType type: String) -> DeepLinkTarget? {
        resolveAction(forType: type)?.deepLinkTarget
    }

    // MARK: - Lifecycle & Observation

    /// 首启保底：若主屏幕尚未登记过任何快捷操作，立刻写入静态保底 4 项，
    /// 保证首次打开 App 后退回桌面长按即刻生效。
    func installInitialShortcutsIfNeeded() {
        let existing = UIApplication.shared.shortcutItems ?? []
        guard existing.isEmpty else { return }
        apply(snapshot: .empty, force: true)
    }

    /// 订阅记账与待办数据变更，自动刷新动态副标题。
    func startObserving() {
        guard !isObserving else { return }
        isObserving = true

        for name in [Notification.Name.financeDataDidChange, .todoDataDidChange] {
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    let owner = self
                    Task { @MainActor in
                        owner?.scheduleRefresh()
                    }
                }
            )
        }

        // 退后台前若有待刷新快捷操作，立刻更新一次再挂起
        observers.append(
            NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                let owner = self
                Task { @MainActor in
                    guard let owner, owner.pendingRefreshTask != nil else { return }
                    owner.refreshDynamicShortcuts()
                }
            }
        )

        refreshDynamicShortcuts()
    }

    /// 立即根据当前库内数据更新桌面长按快捷项（前后台切换、启动就绪时调用）。
    func refreshDynamicShortcuts(date: Date = Date()) {
        pendingRefreshTask?.cancel()
        pendingRefreshTask = nil

        guard CoreDataStack.shared.isReady else {
            installInitialShortcutsIfNeeded()
            return
        }

        let context = CoreDataStack.shared.viewContext
        let snapshot = HoloHomeScreenQuickActionSnapshot(
            todayTransactionCount: fetchTodayTransactionCount(in: context, date: date),
            todayRemainingTaskCount: fetchTodayRemainingTaskCount(in: context)
        )
        apply(snapshot: snapshot, force: false)
    }

    /// 处理用户点击桌面长按菜单中的快捷操作（冷启动 / 热启动统一入口）。
    @discardableResult
    func handle(_ shortcutItem: UIApplicationShortcutItem) -> Bool {
        guard let action = Self.resolveAction(forType: shortcutItem.type) else {
            return false
        }
        DeepLinkState.shared.navigate(to: action.deepLinkTarget)
        return true
    }

    // MARK: - Private

    private func scheduleRefresh() {
        pendingRefreshTask?.cancel()
        pendingRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.coalesceWindow)
            guard !Task.isCancelled else { return }
            self?.refreshDynamicShortcuts()
        }
    }

    private func apply(snapshot: HoloHomeScreenQuickActionSnapshot, force: Bool) {
        if !force,
           lastAppliedSnapshot == snapshot,
           (UIApplication.shared.shortcutItems?.count ?? 0) == HoloHomeScreenQuickAction.allCases.count {
            return
        }
        lastAppliedSnapshot = snapshot
        UIApplication.shared.shortcutItems = Self.buildShortcutItems(snapshot: snapshot)
    }

    private func fetchTodayTransactionCount(in context: NSManagedObjectContext, date: Date) -> Int {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: date)
        guard let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) else {
            return 0
        }
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Transaction")
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND date >= %@ AND date < %@",
            todayStart as NSDate,
            tomorrowStart as NSDate
        )
        let count = (try? context.count(for: request)) ?? 0
        return max(0, count)
    }

    /// 与任务页「今日」及桌面待办小组件保持同口径：今日到期 + 逾期未完成，按 id 去重。
    private func fetchTodayRemainingTaskCount(in context: NSManagedObjectContext) -> Int {
        var seen = Set<UUID>()
        let combined = TodoCompletionCore.getTodayTasks(in: context) + TodoCompletionCore.getOverdueTasks(in: context)
        return combined.filter { seen.insert($0.id).inserted }.count
    }
}

/// UISceneDelegate 最小实现：专门承接桌面长按快捷操作的冷启动与热启动回调。
/// SwiftUI App 本身没有 performActionFor shortcutItem 入口，通过 UIApplicationDelegate
/// 的 configurationForConnecting 注入本代理即可完整覆盖冷/热两种拉起路径。
final class HoloSceneDelegate: NSObject, UIWindowSceneDelegate {

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let shortcutItem = connectionOptions.shortcutItem {
            Task { @MainActor in
                HoloHomeScreenQuickActionService.shared.handle(shortcutItem)
            }
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor in
            let handled = HoloHomeScreenQuickActionService.shared.handle(shortcutItem)
            completionHandler(handled)
        }
    }
}
#endif
