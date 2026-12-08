//
//  FocusEngine.swift
//  Holo
//
//  专注引擎（单例，主线程）：把纯逻辑的 FocusTimerCore 接到真实世界——
//  持久化运行中状态（App 被杀可恢复）、到点本地通知兜底、完成/放下写库、驱动 UI。
//  计时一律按绝对时间推算，UI 的每秒刷新只是「读表」，不是「走表」。
//

import Foundation
import Combine
import UserNotifications
import os.log

/// 阶段结束提醒（本地通知）。抽成协议，单测里用空实现，避免触碰系统通知中心。
@MainActor
protocol FocusPhaseNotifying {
    func schedule(id: String, title: String, body: String, at date: Date, now: Date)
    func cancel(id: String)
}

/// 锁屏 Live Activity / 灵动岛控制。state 为 nil = 结束活动。
@MainActor
protocol FocusActivityControlling: AnyObject {
    func sync(_ state: FocusTimerState?, now: Date)
}

/// 真实的本地通知实现
@MainActor
struct FocusLocalNotifier: FocusPhaseNotifying {
    private let logger = Logger(subsystem: "com.holo.app", category: "FocusNotifier")

    func schedule(id: String, title: String, body: String, at date: Date, now: Date) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: id,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSince(now)), repeats: false)
        )
        let logger = logger
        UNUserNotificationCenter.current().add(request) { error in
            if let error { logger.error("专注到点通知排程失败：\(error.localizedDescription, privacy: .public)") }
        }
    }

    func cancel(id: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }
}

@MainActor
final class FocusEngine: ObservableObject {

    static let shared: FocusEngine = FocusEngine.makeShared()

    private static func makeShared() -> FocusEngine {
        let engine = FocusEngine()
        engine.installRemoteCommandHandler()
        return engine
    }

    /// 引擎阶段
    enum FocusStage: Equatable {
        case idle
        /// 专注或休息进行中（含暂停）
        case running(FocusTimerState)
        /// 专注刚完成，等用户在结算页选择（休息 / 再来一个 / 结束）
        case focusFinished(FocusSessionSnapshot, restSeconds: Int)
        /// 休息结束，等用户选择
        case restFinished
    }

    // MARK: - 发布状态

    @Published private(set) var stage: FocusStage = .idle
    /// 用户偏好（开始弹层默认沿用上次）
    @Published var theme: FocusTheme { didSet { defaults.set(theme.rawValue, forKey: Keys.theme) } }
    @Published var plannedMinutes: Int { didSet { defaults.set(plannedMinutes, forKey: Keys.minutes) } }
    @Published var restMinutes: Int { didSet { defaults.set(restMinutes, forKey: Keys.rest) } }
    @Published var dailyGoal: Int { didSet { defaults.set(dailyGoal, forKey: Keys.goal) } }

    // MARK: - 依赖

    private let defaults: UserDefaults
    private let repository: () -> FocusSessionRepository
    private let notifier: FocusPhaseNotifying
    private let activity: FocusActivityControlling?
    private let logger = Logger(subsystem: "com.holo.app", category: "FocusEngine")
    private var ticker: Timer?

    private enum Keys {
        static let state = "holo.focus.timerState.v1"
        static let theme = "holo.focus.theme"
        static let minutes = "holo.focus.minutes"
        static let rest = "holo.focus.restMinutes"
        static let goal = "holo.focus.dailyGoal"
    }

    // MARK: - 初始化（零 I/O：只读 UserDefaults 与解码一小段 JSON）

    init(
        defaults: UserDefaults = .standard,
        repository: (() -> FocusSessionRepository)? = nil,
        notifier: FocusPhaseNotifying? = nil,
        activity: FocusActivityControlling? = nil,
        enablesLiveActivity: Bool = true
    ) {
        self.defaults = defaults
        self.repository = repository ?? { FocusSessionRepository.shared }
        // 默认值放在体内解析：默认实参在非隔离上下文求值，碰不了主线程隔离的类型
        self.notifier = notifier ?? FocusLocalNotifier()
        self.activity = activity ?? (enablesLiveActivity ? FocusLiveActivityController.shared : nil)
        theme = FocusTheme.resolve(defaults.string(forKey: Keys.theme))
        let m = defaults.integer(forKey: Keys.minutes)
        plannedMinutes = m > 0 ? m : 25
        restMinutes = defaults.object(forKey: Keys.rest) == nil ? 5 : defaults.integer(forKey: Keys.rest)
        let g = defaults.integer(forKey: Keys.goal)
        dailyGoal = g > 0 ? g : 4
        restoreIfNeeded(now: Date())
    }

    /// 接收锁屏 / 灵动岛按钮发来的指令（LiveActivityIntent 在主 App 进程里执行）。
    /// 只有单例需要安装；App 启动时触碰 `FocusEngine.shared` 即完成安装。
    func installRemoteCommandHandler() {
        FocusRemoteCommandBus.handler = { [weak self] command in self?.handle(command) }
    }

    func handle(_ command: FocusRemoteCommand, now: Date = Date()) {
        switch command {
        case .togglePause:
            if timerState?.isPaused == true { resume(now: now) } else { pause(now: now) }
        case .giveUp:
            giveUp(now: now)
        }
    }

    // MARK: - 读数（UI 用）

    var isActive: Bool {
        if case .running = stage { return true }
        return false
    }

    var timerState: FocusTimerState? {
        if case .running(let s) = stage { return s }
        return nil
    }

    func remainingSeconds(now: Date = Date()) -> Double {
        guard let s = timerState else { return 0 }
        return FocusTimerCore.remainingSeconds(s, now: now)
    }

    func progress(now: Date = Date()) -> Double {
        guard let s = timerState else { return 0 }
        return FocusTimerCore.progress(s, now: now)
    }

    // MARK: - 动作

    func start(binding: FocusBinding, now: Date = Date()) {
        guard !isActive else { return }
        let state = FocusTimerCore.start(
            theme: theme, binding: binding,
            plannedMinutes: plannedMinutes, restMinutes: restMinutes, now: now
        )
        apply(.running(state), now: now)
    }

    func pause(now: Date = Date()) {
        guard case .running(let s) = stage else { return }
        apply(.running(FocusTimerCore.pause(s, now: now)), now: now)
    }

    func resume(now: Date = Date()) {
        guard case .running(let s) = stage else { return }
        apply(.running(FocusTimerCore.resume(s, now: now)), now: now)
    }

    /// 放下：专注阶段记一次「放下」，休息阶段直接结束休息
    func giveUp(now: Date = Date()) {
        guard case .running(let s) = stage else { return }
        if s.kind == .focus {
            record(FocusTimerCore.makeSnapshot(s, completed: false, now: now), endedAt: now)
        }
        apply(.idle, now: now)
    }

    /// 专注完成后进入休息
    func beginRest(now: Date = Date()) {
        guard case .focusFinished = stage, let s = pendingRestState else { return }
        apply(.running(FocusTimerCore.beginRest(s, now: now)), now: now)
    }

    /// 结算页「结束」/ 休息结束页「结束」
    func finishAll(now: Date = Date()) {
        pendingRestState = nil
        apply(.idle, now: now)
    }

    /// 刷新：App 回前台、每秒 tick 都走这里。阶段到点则自动转移。
    func refresh(now: Date = Date()) {
        guard case .running(let s) = stage, !s.isPaused, FocusTimerCore.isPhaseFinished(s, now: now) else { return }
        if s.kind == .focus {
            // 到点的真实时刻 = 现在 - 超出计划的秒数（App 在后台时可能晚于到点才被唤醒）
            let overshoot = max(0, (s.accumulatedSeconds + (s.runningSince.map { now.timeIntervalSince($0) } ?? 0)) - s.phaseTotalSeconds)
            let snap = FocusTimerCore.makeSnapshot(s, completed: true, now: now)
            record(snap, endedAt: now.addingTimeInterval(-overshoot))
            // 完成的专注：时长累计进关联任务的实际耗时（习惯打卡由用户在结算页确认，不自动打）
            if snap.binding.kind == .task, let taskID = snap.binding.id {
                FocusIntegration.addTaskDuration(id: taskID, minutes: snap.plannedSeconds / 60)
            }
            pendingRestState = s
            HapticManager.success()
            apply(.focusFinished(snap, restSeconds: s.restSeconds), now: now)
        } else {
            pendingRestState = nil
            apply(.restFinished, now: now)
        }
    }

    // MARK: - 内部

    /// 专注完成时的计时状态（休息阶段由它派生）
    private var pendingRestState: FocusTimerState?

    private func apply(_ next: FocusStage, now: Date) {
        stage = next
        persist()
        scheduleTicker()
        rescheduleNotification(now: now)
        activity?.sync(timerState, now: now)
    }

    private func record(_ snapshot: FocusSessionSnapshot, endedAt: Date) {
        do {
            try repository().save(snapshot, endedAt: endedAt)
        } catch {
            logger.error("专注记录写入失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: 持久化与恢复

    private func persist() {
        if case .running(let s) = stage, let data = try? JSONEncoder().encode(s) {
            defaults.set(data, forKey: Keys.state)
        } else {
            defaults.removeObject(forKey: Keys.state)
        }
    }

    private func restoreIfNeeded(now: Date) {
        guard let data = defaults.data(forKey: Keys.state),
              let s = try? JSONDecoder().decode(FocusTimerState.self, from: data) else { return }
        stage = .running(s)
        scheduleTicker()
        refresh(now: now)
        // 仍在进行：接回锁屏 / 灵动岛（用户从多任务界面划掉 App 会让系统结束活动），并重排到点通知
        if isActive {
            rescheduleNotification(now: now)
            activity?.sync(timerState, now: now)
        }
    }

    // MARK: 每秒读表

    private func scheduleTicker() {
        ticker?.invalidate()
        ticker = nil
        guard isActive else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            let owner = self
            Task { @MainActor in owner?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func tick() {
        refresh(now: Date())
        // 让依赖「剩余时间」的视图重绘：状态值没变时手动通知
        objectWillChange.send()
    }

    // MARK: 到点本地通知（兜底：退后台、锁屏时也能提醒）

    private static let notificationID = "holo.focus.phaseEnd"

    private func rescheduleNotification(now: Date) {
        notifier.cancel(id: Self.notificationID)
        guard case .running(let s) = stage, let end = FocusTimerCore.phaseEndDate(s, now: now) else { return }
        let title = s.kind == .focus ? s.theme.doneTitle : String(localized: "休息结束")
        let body = s.kind == .focus
            ? (s.binding.title ?? String(localized: "这一次专注完成了"))
            : String(localized: "要接着来一个吗？")
        notifier.schedule(id: Self.notificationID, title: title, body: body, at: end, now: now)
    }
}
