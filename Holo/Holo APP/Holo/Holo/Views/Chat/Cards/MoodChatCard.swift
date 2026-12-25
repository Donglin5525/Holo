//
//  MoodChatCard.swift
//  Holo
//
//  心情记录卡片视图 —— 2026-12-20 统一轻量化为无卡发丝线回执（对齐体重/打卡）
//

import SwiftUI

struct MoodChatCard: View {

    let data: MoodCardData

    var body: some View {
        ChatSlimReceiptRow(
            dotColor: .holoToolAI,
            title: data.mood ?? String(localized: "心情记录"),
            subtitle: data.content,
            trailingText: String(localized: "已记录"),
            trailingColor: .holoToolSuccess,
            trailingIsMonospaced: false,
            showsCheckmark: true
        )
        .accessibilityLabel(String(localized: "心情卡片：\(data.mood ?? String(localized: "心情记录"))"))
    }
}
