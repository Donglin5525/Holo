//
//  HoloTodayViewModel.swift
//  Holo
//
//  「今天」统一 ViewModel（今日看板 Matter 化方案 §6.3）
//
//  - 单一快照状态源：首页入口按钮与 Today 页共用同一实例，不各查一遍数据；
//  - 监听各域数据变化通知，100ms 合并窗口去抖，一次数据变化最多一次 snapshot refresh；
//  - 保留最后成功快照作为局部降级；
//  - 所有写动作调用现有 repository/coordinator，以真实回执刷新；
//  - 动画状态不驱动 Core Data 重查。
//

import Foundation
import SwiftUI
#if canImport(UIKit)
#else
import AppKit
#endif
import Combine

@MainActor
final class HoloTodayViewModel: ObservableObject {

    /// 视图状态：加载中（骨架）/ 已就绪（快照）。
    enum ViewState: Equatable {
        case loading
        case ready(HoloTodaySnapshot)
        // Equatable 不比较时间戳瞬变：ready 按 snapshot 相等判定。
    }

    @Published private(set) var state: ViewState = .loading

    /// 最近一次成功快照（局部降级与回滚验证用）。
    private(set) var lastSnapshot: HoloTodaySnapshot?

    /// 本会话「稍后」的候选键（仅会话级降级，不持久化、不永久压制）。
    @Published private(set) var postponedKeys: Set<String> = []
    /// 基于共用理解底座生成的「今日建议」（每日首开缓存 1 次 / 显式重排 / 离线兜底）。
    @Published private(set) var dailyBrief: HoloTodayBriefRecord?
    @Published private(set) var isLoadingBrief: Bool = false

    private var refreshTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var isPresentationVisible = true
    private var needsRefreshWhileHidden = false
    /// 测试可观测：记录实际执行构建快照的次数
    private(set) var refreshExecutionCountForTesting = 0

    /// 100ms 合并窗口：一次动作触发的多域通知折叠为一次 refresh。
    private let debounceInterval: UInt64 = 100_000_000

    init() {
        observeDataChanges()
    }

    // MARK: - 加载

    /// 首次打开：等 Core Data ready 后构建快照。
    func loadIfNeeded() async {
        guard case .loading = state else { return }
        await CoreDataStack.shared.waitUntilReady()
        // macOS 冷启动直接进「今天」时，Todo / Habit 仓库可能尚未被各自模块初始化；
        // 必须在快照构建前显式 setup，避免 activeHabits 等内存缓存为空（R02-02）
        TodoRepository.shared.setup()
        HabitRepository.shared.setup()
            #if DEBUG && targetEnvironment(simulator)
            GoalProgressUITestSeeder.seedIfNeeded()
            GoalPaceUITestSeeder.seedIfNeeded()
            #endif
        #if DEBUG
        TodayReliefUITestSeeder.seedIfNeeded()
        TodayJudgmentUITestSeeder.seedIfNeeded()
        await TodayJudgmentUITestSeeder.seedSpendingIfNeeded()
        #endif
        TodoRepository.shared.seedDailyRitualsForToday()
        await refreshNow()
    }

    /// 立即重建快照（去抖任务取消，防止旧任务晚归覆盖）。
    func refreshNow() async {
        debounceTask?.cancel()
        refreshTask?.cancel()
        needsRefreshWhileHidden = false
        refreshExecutionCountForTesting += 1
        let reference = Date()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            let snapshot = await HoloTodaySnapshotBuilder.build(referenceTime: reference)
            guard !Task.isCancelled else { return }
            self.lastSnapshot = snapshot
            // 稍后降级在 resolver 层生效：重解析焦点（不重新查库）。
            self.state = .ready(self.applyPostpone(to: snapshot))
        }
        await refreshTask?.value
    }

    // MARK: - 每日编排与反馈闭环

    func loadDailyBriefIfNeeded(force: Bool = false, userNote: String? = nil) async {
        guard HoloAIDataProcessingConsent.shared.isGranted && HoloAIModuleSettings.isTodayBriefEnabled else {
            dailyBrief = nil
            return
        }
        guard !isLoadingBrief else { return }
        if !force,
           let existing = dailyBrief,
           existing.dayKey == HoloShortTermEventLedger.dayKey(for: Date()),
           (userNote?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            return
        }
        isLoadingBrief = true
        defer { isLoadingBrief = false }
        let result = await HoloTodayBriefService.shared.loadOrGenerate(
            userNote: userNote,
            forceRefresh: force
        )
        dailyBrief = result.record
    }

    func skipBriefItemToday(_ item: HoloTodayBriefActionItem) {
        let itemKey = item.habitID.map { "habit:\($0)" }
            ?? item.taskID.map { "task:\($0)" }
            ?? item.id
        HoloTodayBriefService.shared.skipItemToday(itemKey: itemKey)
        if var current = dailyBrief {
            current.payload.items.removeAll { $0.id == item.id }
            dailyBrief = current
        }
    }

    /// 判断短句纠错：执行后把该实体的短句与建议条目一并从当前显示中摘掉（缓存已由服务层同步修剪）。
    func applyClaimFeedback(
        _ claim: HoloTodayBriefClaim,
        reason: HoloTodayClaimFeedbackReason
    ) -> HoloTodayClaimFeedbackOutcome {
        let outcome = HoloTodayBriefClaimFeedback.apply(
            reason, claim: claim, entityName: claim.entityName ?? "这件事")
        if var current = dailyBrief {
            let key = claim.fact.lowercased()
            current.payload.claims.removeAll { $0.fact.lowercased() == key }
            current.payload.items.removeAll { item in
                (item.habitID.map { "habit:\($0)".lowercased() == key } ?? false)
                    || (item.taskID.map { "task:\($0)".lowercased() == key } ?? false)
            }
            dailyBrief = current
        }
        return outcome
    }

    func markBriefItemNotApplicable(_ item: HoloTodayBriefActionItem) {
        let ruleKey = "today_rule_\(item.id)"
        HoloTodayBriefService.shared.markItemNotApplicable(
            key: ruleKey,
            statement: item.title,
            reason: item.reason,
            itemKeyToRemove: item.id
        )
        if var current = dailyBrief {
            current.payload.items.removeAll { $0.id == item.id }
            dailyBrief = current
        }
    }

    @discardableResult
    func submitQuickCapture(_ rawText: String) -> String? {
        let feedback = HoloTodayQuickCaptureRouter.capture(rawText)
        if feedback != nil {
            Task { await refreshNow() }
        }
        return feedback
    }

    // MARK: - 稍后

    /// 用户对当前主行动点「稍后」：本会话内该候选降级，重解析出次优。
    func postponeFocus() {
        guard case .ready(let snapshot) = state, let focus = snapshot.primaryFocus else { return }
        let key: String
        switch focus.action {
        case .openTask(let id):
            key = HoloTodayFocusResolver.postponeKey(for: .task(id))
        case .createTaskFromOpenLoop(let matterID, let loopID):
            key = HoloTodayFocusResolver.postponeKey(for: .matterLoop(matterID: matterID, loopID: loopID))
        case .openSchedule(let id):
            key = HoloTodayFocusResolver.postponeKey(for: .schedule(id))
        case .openMatter, .discussMatter, .none:
            return
        }
        postponedKeys.insert(key)
        guard let fresh = lastSnapshot else { return }
        state = .ready(applyPostpone(to: fresh))
    }

    /// 用会话级稍后键重解析焦点（不重查库，纯内存；复用快照冻结的完整候选输入）。
    /// 不再从 agenda 反推候选——那会丢 Matter/优先级、日程 endAt 被补成 1 小时（§9.3）。
    private func applyPostpone(to snapshot: HoloTodaySnapshot) -> HoloTodaySnapshot {
        guard !postponedKeys.isEmpty else { return snapshot }
        var input = snapshot.focusInput
        input.postponedKeys = postponedKeys
        let focus = HoloTodayFocusResolver.resolve(input: input)
        return HoloTodaySnapshot(
            referenceTime: snapshot.referenceTime,
            dayStart: snapshot.dayStart,
            dayEnd: snapshot.dayEnd,
            timeZoneIdentifier: snapshot.timeZoneIdentifier,
            generatedAt: snapshot.generatedAt,
            freshness: snapshot.freshness,
            primaryFocus: focus,
            matters: snapshot.matters,
            agenda: snapshot.agenda,
            routine: snapshot.routine,
            overview: snapshot.overview,
            sectionStates: snapshot.sectionStates,
            plan: snapshot.plan,
            focusInput: input
        )
    }

    // MARK: - 事件监听

    private func observeDataChanges() {
        let names = [
            Notification.Name.todoDataDidChange,
            Notification.Name.habitDataDidChange,
            Notification.Name.financeDataDidChange,
            Notification.Name.holoTaskChange,
            // 日计划写入成功（采用/手动调整/撤销）→ Today 立即反映（§9.3）
            Notification.Name.holoTodayPlanDidChange,
        ]
        for name in names {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.scheduleDebouncedRefresh()
                }
                .store(in: &cancellables)
        }
        // Matter 仓库变化（激活/补链/生命周期）。
        HoloMatterRepository.shared.$changeToken
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleDebouncedRefresh()
            }
            .store(in: &cancellables)
        // 前台恢复 / 显著时间变化（午夜边界）/ 时区变化：刷新 scope，
        // 跨日的会话级稍后键随 scope 失效清理（§7.1/§9.3）。
        #if canImport(UIKit)
        let activeName = UIApplication.didBecomeActiveNotification
        let significantTimeChange = UIApplication.significantTimeChangeNotification
        #else
        let activeName = NSApplication.didBecomeActiveNotification
        // macOS 无「显著时间变化」通知：用日更变化通知近似（跨午夜场景靠前台刷新兜底）
        let significantTimeChange = Notification.Name.NSCalendarDayChanged
        #endif
        let timeNames = [
            significantTimeChange,
            Notification.Name.NSSystemTimeZoneDidChange,
            activeName,
        ]
        for name in timeNames {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.invalidateSessionStateIfScopeChanged()
                    self?.scheduleDebouncedRefresh()
                }
                .store(in: &cancellables)
        }
        // HoloAI 总开关或「今天页 · 每日简报」开关变化时立刻同步显示/收起简报
        let aiToggleNames: [Notification.Name] = [
            .holoAIModuleSettingsDidChange,
            .holoAIDataProcessingConsentDidChange,
        ]
        for name in aiToggleNames {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    let allowed = HoloAIDataProcessingConsent.shared.isGranted && HoloAIModuleSettings.isTodayBriefEnabled
                    if !allowed {
                        self.dailyBrief = nil
                    } else if self.dailyBrief == nil {
                        Task { [weak self] in
                            await self?.loadDailyBriefIfNeeded()
                        }
                    }
                }
                .store(in: &cancellables)
        }
    }

    /// scope 变化（跨午夜/时区）：清掉属于旧 scope 的会话级稍后键，并刷新今日编排。
    private func invalidateSessionStateIfScopeChanged() {
        let now = Date()
        let todayKey = HoloShortTermEventLedger.dayKey(for: now)
        if let brief = dailyBrief, brief.dayKey != todayKey {
            dailyBrief = nil
            Task { [weak self] in
                await self?.loadDailyBriefIfNeeded()
            }
        }
        guard case .ready(let snapshot) = state else { return }
        let current = HoloTodayDayScope.current(now: now)
        if current.scopeKey != HoloTodayDayScope(
            referenceTime: snapshot.referenceTime,
            calendar: Calendar.current,
            timeZone: TimeZone(identifier: snapshot.timeZoneIdentifier) ?? .current
        ).scopeKey {
            postponedKeys = []
        }
    }

    func setPresentationVisible(_ visible: Bool) {
        guard visible != isPresentationVisible else { return }
        isPresentationVisible = visible
        if visible {
            if needsRefreshWhileHidden {
                needsRefreshWhileHidden = false
                scheduleDebouncedRefresh()
            }
        } else {
            debounceTask?.cancel()
            debounceTask = nil
        }
    }

    private func scheduleDebouncedRefresh() {
        guard isPresentationVisible else {
            needsRefreshWhileHidden = true
            return
        }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: self?.debounceInterval ?? 100_000_000)
            // 主线程治理（2026-12-06）：重建今日快照约 100~300ms，手指还在屏幕上时先让一让
            //（短静默窗 + 最长 1.5s 兜底，页面不会因此显得没反应）
            await HoloInteractionGate.shared.waitUntilIdle(quietInterval: 0.25, maxWait: 1.5)
            guard !Task.isCancelled else { return }
            await self?.refreshNow()
        }
    }
}