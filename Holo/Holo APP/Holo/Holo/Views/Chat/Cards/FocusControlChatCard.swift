//
//  FocusControlChatCard.swift
//  Holo
//
//  HoloAI 对话内嵌专注控制卡（方向 A，1:1 对齐 2026-12-17 交互原型）。
//  核心特性：
//  1. 按 sessionToken 实时绑定 FocusEngine.shared，精准区分「当前进行中」与「历史已结束」，绝不假倒计时。
//  2. 支持就地暂停/继续、进入休息、结束本次、再来一轮，以及一键拉起全屏专注页（.focusFlow）。
//  3. 严格遵循纸本编辑部美学：0.5pt 细描边、无裸阴影、无圆体、无 sparkles、一页一橙。
//

import SwiftUI

struct FocusControlChatCard: View {
    let payload: ChatAgentFocusCardPayload

    @ObservedObject private var engine = FocusEngine.shared
    @State private var focusRequest: FocusStartRequest?

    private var isLiveSession: Bool {
        if case .running(let state) = engine.stage {
            return state.sessionID.uuidString == payload.sessionToken
        }
        return false
    }

    private var isJustFinishedSession: Bool {
        if case .focusFinished(let snap, _) = engine.stage {
            return snap.id.uuidString == payload.sessionToken
        }
        return false
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 11) {
                headerRow
                timerAndBindingRow(now: now)
                progressBar(now: now)
                actionRow
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 14)
            .background(Color.holoToolSurface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
            }
        }
        .focusFlow(request: $focusRequest)
    }

    // MARK: - 顶部状态栏

    private var headerRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 7, height: 7)

            Text(statusHeaderText)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(Color.holoToolTextSecondary)

            Spacer(minLength: 8)

            if isLiveSession || isJustFinishedSession {
                Button {
                    HapticManager.selection()
                    openFullScreenFocus()
                } label: {
                    HStack(spacing: 2) {
                        Text(String(localized: "全屏专注"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 倒计时与绑定对象

    private func timerAndBindingRow(now: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(formattedClock(now: now))
                .font(.system(size: 32, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(Color.holoToolText)
                .lineLimit(1)

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(payload.displayBindingTitle)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)

                Text(bindingSubtitleText)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - 极细进度线

    private func progressBar(now: Date) -> some View {
        GeometryReader { geo in
            let ratio = progressRatio(now: now)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.holoToolBorder)
                Capsule()
                    .fill(progressFillColor)
                    .frame(width: max(4, geo.size.width * ratio))
            }
        }
        .frame(height: 2)
    }

    // MARK: - 底部操作行

    @ViewBuilder
    private var actionRow: some View {
        if case .running(let state) = engine.stage,
           state.sessionID.uuidString == payload.sessionToken {
            HStack(spacing: 8) {
                if state.kind == .rest {
                    Button {
                        HapticManager.selection()
                        engine.finishAll()
                        restartSameFocus()
                    } label: {
                        Text(String(localized: "跳过休息，继续下一轮"))
                    }
                    .buttonStyle(.holoSecondary)
                } else if state.isPaused {
                    Button {
                        HapticManager.selection()
                        engine.resume()
                    } label: {
                        Text(String(localized: "继续专注"))
                    }
                    .buttonStyle(.holoPrimary)
                } else {
                    Button {
                        HapticManager.selection()
                        engine.pause()
                    } label: {
                        Text(String(localized: "暂停"))
                    }
                    .buttonStyle(.holoPrimary)

                    if payload.restMinutes > 0 {
                        Button {
                            HapticManager.selection()
                            engine.beginRest()
                        } label: {
                            Text(String(localized: "去休息"))
                        }
                        .buttonStyle(.holoSecondary)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    HapticManager.selection()
                    engine.giveUp()
                } label: {
                    Text(String(localized: "结束"))
                }
                .buttonStyle(.holoGhostInk)
            }
        } else {
            HStack(spacing: 8) {
                Text(String(localized: "本次专注已结束"))
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(Color.holoToolSuccess)

                Spacer(minLength: 4)

                Button {
                    HapticManager.selection()
                    restartSameFocus()
                } label: {
                    Text(String(localized: "再来一轮"))
                }
                .buttonStyle(.holoSecondary)
            }
        }
    }

    // MARK: - 状态与计算辅助

    private var statusDotColor: Color {
        if case .running(let state) = engine.stage,
           state.sessionID.uuidString == payload.sessionToken {
            if state.kind == .rest { return .holoToolSuccess }
            return state.isPaused ? .holoToolWarning : .holoToolAction
        }
        return .holoToolTextSecondary
    }

    private var progressFillColor: Color {
        if case .running(let state) = engine.stage,
           state.sessionID.uuidString == payload.sessionToken {
            if state.kind == .rest { return .holoToolSuccess }
            return state.isPaused ? .holoToolTextSecondary : .holoToolAction
        }
        return .holoToolSuccess
    }

    private var statusHeaderText: String {
        if case .running(let state) = engine.stage,
           state.sessionID.uuidString == payload.sessionToken {
            if state.kind == .rest {
                return String(localized: "休息中 · \(payload.restMinutes) 分钟")
            }
            return state.isPaused
                ? String(localized: "已暂停 · \(payload.themeDisplayName)")
                : String(localized: "专注中 · \(payload.themeDisplayName)")
        }
        return String(localized: "已结束 · \(payload.themeDisplayName)")
    }

    private var bindingSubtitleText: String {
        switch payload.bindingKind {
        case "task": return String(localized: "绑定任务 · \(payload.plannedMinutes) 分钟")
        case "habit": return String(localized: "绑定习惯 · \(payload.plannedMinutes) 分钟")
        default: return String(localized: "自由专注 · \(payload.plannedMinutes) 分钟")
        }
    }

    private func formattedClock(now: Date) -> String {
        if isLiveSession {
            let rem = max(0, Int(ceil(engine.remainingSeconds(now: now))))
            return String(format: "%02d:%02d", rem / 60, rem % 60)
        }
        return String(format: "%02d:00", payload.plannedMinutes)
    }

    private func progressRatio(now: Date) -> CGFloat {
        if case .running(let state) = engine.stage,
           state.sessionID.uuidString == payload.sessionToken {
            let total = max(1, state.phaseTotalSeconds)
            let rem = max(0, engine.remainingSeconds(now: now))
            return CGFloat(min(1, max(0.02, (total - rem) / total)))
        }
        return 1.0
    }

    private func makeBinding() -> FocusBinding {
        switch payload.bindingKind {
        case "task":
            if let idStr = payload.bindingId, let id = UUID(uuidString: idStr) {
                return .task(id: id, title: payload.displayBindingTitle)
            }
            return .none
        case "habit":
            if let idStr = payload.bindingId, let id = UUID(uuidString: idStr) {
                return .habit(id: id, title: payload.displayBindingTitle)
            }
            return .none
        default:
            return .none
        }
    }

    private func openFullScreenFocus() {
        focusRequest = FocusStartRequest(binding: makeBinding(), startsImmediately: true)
    }

    private func restartSameFocus() {
        engine.plannedMinutes = payload.plannedMinutes
        engine.restMinutes = payload.restMinutes
        engine.theme = FocusTheme.resolve(payload.themeRaw)
        engine.start(binding: makeBinding())
        openFullScreenFocus()
    }
}
