//
//  FocusLiveActivityController.swift
//  Holo
//
//  主 App 侧的 Live Activity 控制：开始 / 更新 / 结束。
//  仅 iOS 有 ActivityKit；其他平台是空实现，调用方不用分平台。
//

import Foundation
import os.log

#if os(iOS)
import ActivityKit

// 内容生成只在主 App 侧需要（依赖计时状态类型），小组件扩展只读 ContentState。
extension FocusActivityAttributes.ContentState {

    /// 由计时状态生成活动内容
    static func make(from state: FocusTimerState, now: Date) -> FocusActivityAttributes.ContentState {
        let remaining = FocusTimerCore.remainingSeconds(state, now: now)
        let end = now.addingTimeInterval(remaining)
        let total = state.phaseTotalSeconds
        return FocusActivityAttributes.ContentState(
            isRest: state.kind == .rest,
            isPaused: state.isPaused,
            themeRaw: state.theme.rawValue,
            title: state.binding.title ?? state.theme.unitName,
            startDate: end.addingTimeInterval(-total),
            endDate: end,
            pausedRemainingSeconds: Int(remaining.rounded(.up)),
            totalSeconds: Int(total)
        )
    }
}

@MainActor
final class FocusLiveActivityController: FocusActivityControlling {

    static let shared = FocusLiveActivityController()

    private let logger = Logger(subsystem: "com.holo.app", category: "FocusLiveActivity")
    private var current: Activity<FocusActivityAttributes>?

    private init() {}

    func sync(_ state: FocusTimerState?, now: Date) {
        guard let state else {
            end()
            return
        }
        let content = ActivityContent(
            state: FocusActivityAttributes.ContentState.make(from: state, now: now),
            staleDate: nil
        )
        if current == nil {
            // App 重启后接回系统里仍在显示的活动，避免重复开第二个
            current = Activity<FocusActivityAttributes>.activities.first
        }
        if let activity = current {
            Task { await activity.update(content) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            current = try Activity.request(
                attributes: FocusActivityAttributes(sessionID: state.sessionID.uuidString),
                content: content,
                pushType: nil
            )
        } catch {
            logger.error("专注 Live Activity 启动失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    private func end() {
        current = nil
        Task {
            for activity in Activity<FocusActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
#else
@MainActor
final class FocusLiveActivityController: FocusActivityControlling {
    static let shared = FocusLiveActivityController()
    private init() {}
    func sync(_ state: FocusTimerState?, now: Date) {}
}
#endif
