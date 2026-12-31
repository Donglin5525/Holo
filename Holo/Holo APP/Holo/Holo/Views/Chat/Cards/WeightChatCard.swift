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
            iconName: "scalemass",
            iconTint: .holoToolSuccess,
            title: String(localized: "体重记录"),
            footerLeadingText: String(localized: "健康"),
            trailingText: "\(data.weight) \(data.unit)",
            trailingColor: .holoToolText,
            trailingIsMonospaced: true,
            showsCheckmark: false,
            showsTopDivider: showsTopDivider,
            showsBottomDivider: true,
            onTap: onTap
        )
    }
}
