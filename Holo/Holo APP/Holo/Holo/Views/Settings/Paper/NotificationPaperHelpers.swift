//
//  NotificationPaperHelpers.swift
//  Holo
//
//  通知设置首页与 6 个详情页共用的纸本皮肤辅助组件（2026-12-02 R2 B4）：
//  集中存放以保持 NotificationSettingsView 体积不膨胀，回退开关关闭时自动回到旧样式。
//

import SwiftUI

/// 通知首页「允许通知」纸本权限行（取代旧橙色圆底铃铛卡）。
struct NotificationPermissionPaperRow: View {
    let isAuthorized: Bool
    let isDenied: Bool
    let onRequest: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        HoloPropertyList {
            HoloPropertyRow(title: String(localized: "允许通知"), showsChevron: false) {
                if isAuthorized {
                    Text("已在系统中开启")
                } else {
                    HStack(spacing: 12) {
                        Text(isDenied ? String(localized: "已被拒绝") : String(localized: "未开启"))
                        Button(isDenied ? String(localized: "去设置") : String(localized: "去开启")) {
                            if isDenied {
                                onOpenSettings()
                            } else {
                                onRequest()
                            }
                        }
                        .buttonStyle(.holoTextLink)
                    }
                }
            }
        }
    }
}

/// 通知详情页纸本开关行：属性行 + 暖墨开关 + 可选细线框 PLUS 印记。
struct NotificationDetailTogglePaperRow: View {
    let title: String
    var plusBadge: Bool = false
    let isOn: Binding<Bool>
    var disabled: Bool = false

    var body: some View {
        HoloPropertyRow(title: title, tone: disabled ? .dimmed : .normal, showsChevron: false) {
            HStack(spacing: 10) {
                if plusBadge {
                    HoloInlineStamp(text: "PLUS", tone: .neutral)
                }
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(.holoPaper)
                    .disabled(disabled)
                    .accessibilityLabel(Text(title))
            }
        }
    }
}

/// 通知详情页纸本时间行：可选前缀（如「周一」）+ 30 分钟步进器（点数字弹中文滚轮）。
struct NotificationDetailTimePaperRow: View {
    let title: String
    var prefix: String? = nil
    let time: Binding<Date>
    var disabled: Bool = false
    var onChange: () -> Void = {}

    var body: some View {
        HoloPropertyRow(title: title, showsChevron: false) {
            HStack(spacing: 8) {
                if let prefix {
                    Text(prefix)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.holoInkSoft)
                        .fixedSize(horizontal: true, vertical: false)
                }
                HoloTimeStepper(date: time, disabled: disabled, onChange: onChange)
            }
        }
    }
}

/// 通知详情页纸本统一外壳（2026-12-03）：
/// 统一紧凑页头 HoloPageHeader + 隐藏系统导航栏 + 边缘右滑返回，彻底消除推入掉帧与灰卡容器。
struct NotificationDetailPaperScaffold<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(title: title, style: .compact, onBack: { dismiss() }, topInset: 8)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    content
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 12)
                .padding(.bottom, 34)
                .holoContentColumn(paintsBackground: false)
            }
            .clipped()
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        #if os(macOS)
        // Mac：已有带返回的纸本页头，只隐藏推入时长出的系统窗口工具栏与系统返回（否则盖住模块顶栏）
        .toolbar(.hidden, for: .windowToolbar)
        .navigationBarBackButtonHidden(true)
        #endif
        .swipeBackToDismiss(ignoreNavigationStack: true) { dismiss() }
    }
}

/// 通知详情页纸本预览按钮：下划线文字链接，无橙色底、无小飞机图标。
struct NotificationPreviewPaperButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        HStack {
            Button(title, action: action)
                .buttonStyle(.holoTextLink)
            Spacer()
        }
        .padding(.top, 4)
    }
}
