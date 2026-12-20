//
//  WeightChatCard.swift
//  Holo
//
//  体重记录回执行 —— 2026-12-20 统一接入 ChatSlimReceiptRow，
//  与同轮记账/任务无卡发丝线回执严格对齐。
//

import SwiftUI

struct WeightChatCard: View {

    let data: WeightCardData
    var showsTopDivider: Bool = true
    var onTap: (() -> Void)? = nil

    var body: some View {
        ChatSlimReceiptRow(
            dotColor: .holoToolSuccess,
            title: String(localized: "体重记录"),
            subtitle: String(localized: "健康 · 已入账"),
            trailingText: "\(data.weight) \(data.unit)",
            trailingColor: .holoToolText,
            trailingIsMonospaced: true,
            showsCheckmark: true,
            showsTopDivider: showsTopDivider,
            showsBottomDivider: true,
            onTap: onTap
        )
    }
}
