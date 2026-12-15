//
//  PersonalMemorySettingsPaperView.swift
//  Holo
//
//  「长期记忆」纸本版（2026-12-02 对齐统一页头 HoloPageHeader 与暖墨纸感控件）。
//  推入使用，不自带 NavigationStack，边缘右滑自然返回上一页。
//

import SwiftUI

struct PersonalMemorySettingsPaperView: View {
    @Environment(\.dismiss) private var dismiss
    var showsBackButton = true
    @ObservedObject private var memorySettings = HoloMemorySettings.shared
    let onOpenMemoryGallery: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(title: String(localized: "长期记忆"), style: .compact, onBack: showsBackButton ? { dismiss() } : nil, topInset: 8)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HoloPropertyList {
                        HoloPropertyRow(
                            title: String(localized: "自动形成记忆"),
                            subtitle: memorySettings.automaticMemoryEnabled
                                ? String(localized: "从你的数据变化中整理值得记住的内容")
                                : String(localized: "关闭后不再形成新记忆"),
                            showsChevron: false
                        ) {
                            Toggle("", isOn: $memorySettings.automaticMemoryEnabled)
                                .labelsHidden()
                                .toggleStyle(.holoPaper)
                                .accessibilityLabel(Text("自动形成记忆"))
                        }

                        HoloPropertyRow(
                            title: String(localized: "记忆辅助回答"),
                            subtitle: memorySettings.memoryAssistedAnsweringEnabled
                                ? String(localized: "HoloAI 会结合已记住的信息理解你")
                                : String(localized: "关闭后回答不会读取已有记忆"),
                            showsChevron: false
                        ) {
                            Toggle("", isOn: $memorySettings.memoryAssistedAnsweringEnabled)
                                .labelsHidden()
                                .toggleStyle(.holoPaper)
                                .accessibilityLabel(Text("记忆辅助回答"))
                        }
                    }

                    HoloFootnote(text: String(localized: "关闭开关不会删除已有记忆，你仍可随时查看或管理。"))
                        .padding(.top, 10)

                    HoloSectionLabel(text: String(localized: "记忆内容"))
                        .padding(.top, 26)

                    HoloPropertyList {
                        HoloPropertyRow(
                            title: String(localized: "进入记忆长廊"),
                            subtitle: String(localized: "统一查看、纠正或删除 Holo 记住的内容"),
                            action: onOpenMemoryGallery
                        )
                    }

                    HoloFootnote(text: String(localized: "普通记忆可随你的 iCloud 在设备间同步；健康相关记忆只保存在本机。"))
                        .padding(.top, 10)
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
        .swipeBackToDismiss(isEnabled: showsBackButton, ignoreNavigationStack: true) { dismiss() }
    }
}
