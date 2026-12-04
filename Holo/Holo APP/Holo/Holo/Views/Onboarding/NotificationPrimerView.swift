//
//  NotificationPrimerView.swift
//  Holo
//
//  通知权限「说明页」：建完第一个打卡习惯后、系统询问之前的一屏。
//  只回答三件事——会发什么、什么时候发、能不能关；不堆功能介绍。
//  排印遵循设计规范「反 AI 味减法红线」：无卡、无装饰图标、衬线标题、一页一橙。
//  由 App 根视图用置顶弹层呈现（见 HoloApp 的 notificationPermission.primerRequest）。
//

import SwiftUI

struct NotificationPrimerView: View {

    let request: NotificationPrimerRequest
    let onAccept: () -> Void
    let onDecline: () -> Void

    var body: some View {
        // 置顶弹层在 iPhone 上是整页卡片：文案留在上三分之一，按钮沉底，中间自然留白
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: HoloSpacing.xxl)

            Text("\(request.timeText)\n提醒你打卡？")
                .font(.holoEditorialSerifFixed(size: 30, bold: true))
                .foregroundColor(.holoToolText)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            HoloHairlineDivider()
                .padding(.vertical, HoloSpacing.lg)

            Text("只发打卡提醒，今天都完成了就不打扰。每周四晚上还会有一封本周回顾。随时可以在设置里关掉。")
                .font(.holoBody)
                .foregroundColor(.holoToolTextSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()

            VStack(spacing: HoloSpacing.xs) {
                Button(String(localized: "好，提醒我"), action: onAccept)
                    .buttonStyle(.holoPrimaryFullWidth)
                Button(String(localized: "先不用"), action: onDecline)
                    .buttonStyle(.holoGhostInk)
            }
        }
        .padding(.horizontal, HoloSpacing.xl)
        .padding(.bottom, HoloSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.holoToolBackground.ignoresSafeArea())
    }
}
