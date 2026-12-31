//
//  HabitCheckInChatCard.swift
//  Holo
//
//  习惯打卡回执行 —— 2026-12-20 统一接入 ChatSlimReceiptRow，
//  与同轮记账/任务无卡发丝线回执严格对齐（色点 + 14.5pt 标题 + 苔绿勾）。
//

import SwiftUI

struct HabitCheckInChatCard: View {

    let data: HabitCheckInCardData
    var showsTopDivider: Bool = true
    var onTap: (() -> Void)? = nil

    private var confirmedSignals: [HoloStatusSignal] {
        guard data.completed, let streak = data.streak, streak >= 2 else { return [] }
        return [
            HoloStatusSignal(
                id: "streak",
                priority: .p1Active,
                tone: .success,
                iconName: "flame.fill",
                text: String(localized: "连打 \(streak) 天")
            )
        ]
    }

    var body: some View {
        let streakText = (data.completed && (data.streak ?? 0) >= 2)
            ? String(localized: "连续 \(data.streak ?? 0) 天")
            : nil
        ChatSlimReceiptRow(
            dotColor: data.completed ? .holoToolSuccess : .holoToolTextSecondary,
            iconName: data.completed ? "checkmark.circle" : "arrow.uturn.backward.circle",
            iconTint: data.completed ? .holoToolSuccess : .holoToolTextSecondary,
            title: data.habitName,
            footerLeadingText: data.completed ? String(localized: "已打卡") : String(localized: "已取消打卡"),
            footerTrailingText: streakText,
            trailingText: data.recordedValue ?? (data.completed ? String(localized: "已完成") : String(localized: "已取消")),
            trailingColor: data.completed ? .holoToolSuccess : .holoToolTextSecondary,
            trailingIsMonospaced: data.recordedValue != nil,
            showsCheckmark: false,
            showsTopDivider: showsTopDivider,
            showsBottomDivider: true,
            onTap: onTap
        )
    }
}
