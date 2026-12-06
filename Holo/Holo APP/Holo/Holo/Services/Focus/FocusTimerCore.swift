//
//  FocusTimerCore.swift
//  Holo
//
//  专注计时核心（纯逻辑）。
//  按「阶段累计秒数 + 本次恢复起点的绝对时间」推算，不靠每秒自增：
//  App 退后台、被杀、锁屏都不会漂移，重新打开按当前时间重算即可。
//

import Foundation

/// 计时阶段类别：专注 / 休息
nonisolated enum FocusPhaseKind: String, Codable, Sendable {
    case focus
    case rest
}

/// 运行中的计时状态（可持久化，App 被杀后据此恢复）
nonisolated struct FocusTimerState: Codable, Equatable, Sendable {
    var sessionID: UUID
    var theme: FocusTheme
    var binding: FocusBinding
    /// 计划专注秒数
    var plannedSeconds: Int
    /// 计划休息秒数（0 = 不休息）
    var restSeconds: Int
    var kind: FocusPhaseKind
    /// 本阶段最近一次恢复的绝对时间；nil = 已暂停
    var runningSince: Date?
    /// 本阶段在 runningSince 之前已累计的秒数
    var accumulatedSeconds: Double
    /// 本次专注首次开始的时间（写入记录用）
    var sessionStartedAt: Date

    /// 本阶段总秒数
    var phaseTotalSeconds: Double {
        Double(kind == .focus ? plannedSeconds : restSeconds)
    }

    var isPaused: Bool { runningSince == nil }
}

nonisolated enum FocusTimerCore {

    // MARK: - 创建 / 转移

    static func start(
        sessionID: UUID = UUID(),
        theme: FocusTheme,
        binding: FocusBinding,
        plannedMinutes: Int,
        restMinutes: Int,
        now: Date
    ) -> FocusTimerState {
        FocusTimerState(
            sessionID: sessionID,
            theme: theme,
            binding: binding,
            plannedSeconds: max(1, plannedMinutes) * 60,
            restSeconds: max(0, restMinutes) * 60,
            kind: .focus,
            runningSince: now,
            accumulatedSeconds: 0,
            sessionStartedAt: now
        )
    }

    static func pause(_ state: FocusTimerState, now: Date) -> FocusTimerState {
        guard !state.isPaused else { return state }
        var next = state
        next.accumulatedSeconds = elapsedSeconds(state, now: now)
        next.runningSince = nil
        return next
    }

    static func resume(_ state: FocusTimerState, now: Date) -> FocusTimerState {
        guard state.isPaused else { return state }
        var next = state
        next.runningSince = now
        return next
    }

    /// 专注结束后进入休息（休息秒数为 0 时调用方不应进入休息）
    static func beginRest(_ state: FocusTimerState, now: Date) -> FocusTimerState {
        var next = state
        next.kind = .rest
        next.accumulatedSeconds = 0
        next.runningSince = now
        return next
    }

    // MARK: - 读数

    /// 本阶段已走秒数（不超过阶段总秒数）
    static func elapsedSeconds(_ state: FocusTimerState, now: Date) -> Double {
        let running = state.runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0
        return min(state.phaseTotalSeconds, state.accumulatedSeconds + running)
    }

    static func remainingSeconds(_ state: FocusTimerState, now: Date) -> Double {
        max(0, state.phaseTotalSeconds - elapsedSeconds(state, now: now))
    }

    /// 0...1
    static func progress(_ state: FocusTimerState, now: Date) -> Double {
        guard state.phaseTotalSeconds > 0 else { return 1 }
        return elapsedSeconds(state, now: now) / state.phaseTotalSeconds
    }

    static func isPhaseFinished(_ state: FocusTimerState, now: Date) -> Bool {
        remainingSeconds(state, now: now) <= 0
    }

    /// 暂停期间本阶段不会自行结束；运行中返回预计结束的绝对时间（排本地通知、Live Activity 用）
    static func phaseEndDate(_ state: FocusTimerState, now: Date) -> Date? {
        guard !state.isPaused else { return nil }
        return now.addingTimeInterval(remainingSeconds(state, now: now))
    }

    /// 专注阶段已专注的整秒数（放下时写入记录）
    static func spentFocusSeconds(_ state: FocusTimerState, now: Date) -> Int {
        guard state.kind == .focus else { return state.plannedSeconds }
        return Int(elapsedSeconds(state, now: now))
    }

    // MARK: - 记录

    /// 把计时状态转成一条会话记录（完成或放下）
    static func makeSnapshot(
        _ state: FocusTimerState,
        completed: Bool,
        now: Date
    ) -> FocusSessionSnapshot {
        FocusSessionSnapshot(
            id: state.sessionID,
            startedAt: state.sessionStartedAt,
            plannedSeconds: state.plannedSeconds,
            spentSeconds: completed ? state.plannedSeconds : spentFocusSeconds(state, now: now),
            completed: completed,
            binding: state.binding,
            theme: state.theme
        )
    }
}
