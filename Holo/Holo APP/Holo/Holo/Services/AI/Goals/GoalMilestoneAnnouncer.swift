//
//  GoalMilestoneAnnouncer.swift
//  Holo
//
//  记录时的进展提示（首批 S4）：统一监听习惯 / 账本数据变化，而不是在每个记录入口各加一份
//  （磁贴、记录弹层、Today 看板、AI 对话都会记数值）。变化后防抖 0.5 秒，逐个检查以习惯或账本为
//  进度数据的进行中目标，按强度决定是否在顶部出一条轻提示（HoloToastCenter，两秒自动消失、不挡操作）。
//  - 储蓄目标只说关键时刻（攒到整万、过半、达成），「每次」档也不会在每笔记账时说话
//  - 补录 / 删除 / 编辑旧记录：最新观测时间没有前进，不说
//  - 状态只存本机（UserDefaults），首次见到某目标只建状态不说话
//

import Combine
import CoreData
import Foundation
import OSLog

@MainActor
final class GoalMilestoneAnnouncer {

    static let shared = GoalMilestoneAnnouncer()

    private enum TriggerDomain: Hashable {
        case habit, finance, goal
    }

    private let logger = Logger(subsystem: "com.holo.app", category: "GoalMilestoneAnnouncer")
    private var cancellables: Set<AnyCancellable> = []
    private var pendingDomains: Set<TriggerDomain> = []
    private var pendingHabitIDs: Set<UUID> = []
    private var requiresAllHabits = false
    private var debounceTask: Task<Void, Never>?
    private static let debounceDelay: Duration = .milliseconds(1800)
    private let defaults: UserDefaults
    private static let stateKeyPrefix = "holo.goal.milestoneState."

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func startObserving() {
        guard cancellables.isEmpty else { return }
        // 目标变化也要听：新建目标那一刻就记下起始状态（不说话），否则建完后的第一条记录会被当成「首次见到」而静默。
        // 延迟 1.8s 合并评估：避让习惯 1.6s 光归处动效窗，且仅评估命中的目标域，避免无关目标重算。
        NotificationCenter.default.publisher(for: .habitDataDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                guard let self else { return }
                self.pendingDomains.insert(.habit)
                if let habitID = note.object as? UUID {
                    self.pendingHabitIDs.insert(habitID)
                } else {
                    self.requiresAllHabits = true
                }
                self.scheduleEvaluation()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .financeDataDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.pendingDomains.insert(.finance)
                self?.scheduleEvaluation()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .goalDataDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.pendingDomains.insert(.goal)
                self?.scheduleEvaluation()
            }
            .store(in: &cancellables)
    }

    private func scheduleEvaluation() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.debounceDelay)
            // 主线程治理（2026-12-06）：延时之后再等用户手停下来，避免评估撞进动画与滑动
            await HoloInteractionGate.shared.waitUntilIdle()
            guard !Task.isCancelled, let self else { return }
            let domains = self.pendingDomains
            let habitIDs = self.pendingHabitIDs
            let allHabits = self.requiresAllHabits
            self.pendingDomains.removeAll()
            self.pendingHabitIDs.removeAll()
            self.requiresAllHabits = false
            self.evaluateAll(domains: domains, habitIDs: habitIDs, allHabits: allHabits)
        }
    }

    private func evaluateAll(
        now: Date = Date(),
        domains: Set<TriggerDomain>,
        habitIDs: Set<UUID>,
        allHabits: Bool
    ) {
        GoalRepository.shared.loadIfNeeded()
        let activeGoals = GoalRepository.shared.goals.filter {
            !$0.isInvalidated && $0.deletedAt == nil && $0.goalStatus == .active
        }
        guard !activeGoals.isEmpty else { return }

        var messages: [String] = []
        for goal in activeGoals {
            if let message = evaluate(goal: goal, now: now, domains: domains, habitIDs: habitIDs, allHabits: allHabits) {
                messages.append(message)
            }
        }
        // 一次数据变化最多说一句（多个目标同时触发时取第一个，避免连环提示）
        if let first = messages.first {
            HoloToastCenter.shared.show(first, type: .success)
        }
    }

    private func evaluate(
        goal: Goal,
        now: Date,
        domains: Set<TriggerDomain>,
        habitIDs: Set<UUID>,
        allHabits: Bool
    ) -> String? {
        guard let context = goal.managedObjectContext else { return nil }
        let configuration = GoalPlanResolver.resultConfiguration(goal: goal, in: context)
        guard let source = configuration.source, source.sourceType == .habit || source.sourceType == .ledger else { return nil }
        if !domains.contains(.goal) {
            switch source.sourceType {
            case .habit:
                guard domains.contains(.habit),
                      allHabits || source.sourceID.map({ habitIDs.contains($0) }) == true else {
                    return nil
                }
            case .ledger:
                guard domains.contains(.finance) else { return nil }
            default:
                return nil
            }
        }
        let result = GoalEvaluationSnapshotBuilder.makeDefault()
            .resultObservation(goal: goal, source: source, reviewDays: configuration.reviewDays, now: now)
        guard result.status == .observed,
              let value = result.value ?? result.moneyValue.map({ NSDecimalNumber(decimal: $0).doubleValue }),
              let target = result.targetValue else { return nil }

        let isMoney = source.sourceType == .ledger
        let kind: GoalMilestoneSourceKind = isMoney ? .saving : (source.aggregation == .sum ? .sum : .measure)
        let baseline = result.baselineValue ?? (kind == .measure ? value : 0)
        let isDecreasing = source.comparison == .trendDown || target < baseline
        let streak = habitStreak(source: source)
        let observation = GoalMilestoneObservation(
            value: value, observedAt: result.observedAt ?? now, baseline: baseline, target: target,
            isDecreasing: isDecreasing, kind: kind, streak: streak
        )
        let previous = loadState(goalID: goal.id)
        let detected = GoalMilestoneDetector.detect(previous: previous, now: observation, today: now)
        saveState(detected.state, goalID: goal.id)

        let level = GoalProgressHintLevel.level(for: goal.id, defaults: defaults)
        guard level != .quiet else { return nil }
        if let milestone = detected.milestone {
            return GoalMilestoneDetector.text(for: milestone, unit: result.unit, isMoney: isMoney, isDecreasing: isDecreasing)
        }
        guard level == .every, !isMoney, let previous,
              observation.observedAt > previous.lastObservedAt,
              now.timeIntervalSince(observation.observedAt) <= GoalMilestoneDetector.recentWindow else { return nil }
        return GoalMilestoneDetector.everyText(value: value, target: target, unit: result.unit,
                                               isDecreasing: isDecreasing, isSum: kind == .sum)
    }

    private func habitStreak(source: GoalPlanResultSourceV2) -> Int {
        guard source.sourceType == .habit, let habitID = source.sourceID,
              let habit = HabitRepository.shared.findHabit(by: habitID) else { return 0 }
        return HabitRepository.shared.calculateStreakInfo(for: habit).value
    }

    // MARK: - 本机状态

    private func loadState(goalID: UUID) -> GoalMilestoneState? {
        guard let data = defaults.data(forKey: Self.stateKeyPrefix + goalID.uuidString) else { return nil }
        do {
            return try JSONDecoder().decode(GoalMilestoneState.self, from: data)
        } catch {
            logger.error("目标关键时刻状态解码失败，重建: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func saveState(_ state: GoalMilestoneState, goalID: UUID) {
        do {
            defaults.set(try JSONEncoder().encode(state), forKey: Self.stateKeyPrefix + goalID.uuidString)
        } catch {
            logger.error("目标关键时刻状态保存失败: \(String(describing: error), privacy: .public)")
        }
    }
}
