//
//  HabitFocusPlayButton.swift
//  Holo
//
//  习惯行里「时长型习惯」的专注智能按钮（做法参考 Habitify：行右侧只有一个主按钮，随习惯类型变形）。
//  - 空闲：「▶ 25′」，点一下按上次的设置直接开始（预绑定该习惯）
//  - 正在专注这个习惯：墨色「● 21:39」，点一下回到专注页
//  - 正在专注别的：▶ 变淡，点一下回到那次专注（同一时间只有一个专注）
//  单独成视图是为了让引擎的刷新只落在这颗按钮上，不拖累整张习惯列表。
//

import SwiftUI

struct HabitFocusPlayButton: View {
    let binding: FocusBinding
    /// true = 已有记录时的紧凑圆形样式（旁边还要放「再记录」）
    var compact = false
    let onQuickStart: (FocusBinding) -> Void

    @ObservedObject private var engine = FocusEngine.shared

    private var isThisHabit: Bool {
        engine.timerState.map { $0.binding.isSameTarget(as: binding) } ?? false
    }

    var body: some View {
        Button(action: tap) { label }
            .buttonStyle(HoloPressStyle())
            .accessibilityLabel(Text(accessibilityText))
            .accessibilityIdentifier("habit.focus.play.\(binding.id?.uuidString ?? "")")
    }

    @ViewBuilder private var label: some View {
        if isThisHabit, let state = engine.timerState {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                HStack(spacing: 5) {
                    Circle().fill(Color.holoPrimary).frame(width: 6, height: 6)
                    Text(FocusFormat.clock(seconds: FocusTimerCore.remainingSeconds(state, now: timeline.date)))
                        .font(.holoHeroNumber(size: 14))
                        .monospacedDigit()
                }
                .foregroundColor(.holoToolBackground)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Capsule().fill(Color.holoToolText))
            }
        } else if compact {
            Image(systemName: "play.fill")
                .holoIconSize(.xs)
                .foregroundColor(.holoToolBackground)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.holoToolText))
                .opacity(engine.isActive ? 0.4 : 1)
        } else {
            HStack(spacing: 5) {
                Image(systemName: "play.fill").holoIconSize(.xs)
                Text("\(engine.plannedMinutes)′").font(.system(size: 14, weight: .semibold)).monospacedDigit()
            }
            .foregroundColor(.holoToolBackground)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(Capsule().fill(Color.holoToolText))
            .opacity(engine.isActive ? 0.4 : 1)
        }
    }

    private func tap() {
        if engine.isActive {
            NotificationCenter.default.post(name: .focusOpenSessionRequested, object: nil)
        } else {
            onQuickStart(binding)
        }
    }

    private var accessibilityText: String {
        if isThisHabit { return String(localized: "回到专注") }
        return String(localized: "开始专注：\(binding.title ?? "")")
    }
}
