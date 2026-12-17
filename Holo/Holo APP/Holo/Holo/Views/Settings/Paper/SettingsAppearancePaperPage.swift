//
//  SettingsAppearancePaperPage.swift
//  Holo
//
//  外观子页纸本版（2026-12-02 R2 B3）：三张迷你页面 + 纸张两开关 + 24 小时纸色色带 + 首页风格三选一。
//  推入使用；外观切换立即生效（preferredColorScheme 由宿主 SettingsView 统一挂载）。
//

import SwiftUI

struct SettingsAppearancePaperPage: View {

    private static var daylightPaperSubtitle: String? {
        #if os(macOS)
        return nil
        #else
        return String(localized: "早晨更亮，夜里更暖。只影响首页和我的积累。")
        #endif
    }
    var showsBackButton: Bool = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var darkModeManager = DarkModeManager.shared
    @ObservedObject private var homeTemplateManager = HomeTemplateManager.shared
    @AppStorage(HoloPaperSettings.daylightKey) private var daylightPaperEnabled = true
    @AppStorage(HoloPaperSettings.agingKey) private var memoryAgingEnabled = true

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            HoloPageHeader(
                title: String(localized: "外观"),
                style: showsBackButton ? .compact : .large,
                onBack: showsBackButton ? { dismiss() } : nil,
                topInset: 8
            )
            #else
            HoloPageHeader(title: String(localized: "外观"), style: .compact, onBack: showsBackButton ? { dismiss() } : nil, topInset: 8)
            #endif
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 12) {
                        ForEach(DarkModeSetting.allCases, id: \.self) { setting in
                            HoloAppearanceSwatch(
                                setting: setting,
                                isSelected: setting == darkModeManager.currentSetting
                            ) {
                                darkModeManager.updateSetting(setting)
                            }
                        }
                    }
                    .padding(.top, 16)

                    HoloFootnote(text: String(localized: "跟随系统会在系统切换时自动变化。"))
                        .padding(.top, 10)

                    HoloSectionLabel(text: String(localized: "纸张"))
                        .padding(.top, 26)
                    HoloPropertyList {
                        #if !os(macOS)
                        paperToggleRow(
                            title: String(localized: "随时间变换纸色"),
                            subtitle: Self.daylightPaperSubtitle,
                            isOn: $daylightPaperEnabled
                        )
                        #endif
                        paperToggleRow(
                            title: String(localized: "旧记忆慢慢泛黄"),
                            subtitle: String(localized: "记忆长廊里越早的日子，纸色越旧。"),
                            isOn: $memoryAgingEnabled
                        )
                    }

                    // macOS：Mac 版没有手机那个首页，「首页风格」没有对象
                    #if !os(macOS)
                    HoloSectionLabel(text: String(localized: "首页风格"))
                        .padding(.top, 26)
                    HoloPropertyList {
                        ForEach(Array(HomeTemplateStyle.allCases.enumerated()), id: \.element.id) { _, style in
                            homeTemplateRow(style)
                        }
                    }
                    #endif
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 12)
                .padding(.bottom, 34)
                // 开关纸色时，色带淡入淡出、下方板块顺势让位，不硬跳
                .animation(HoloAnimation.resolved(HoloAnimation.standard, reduceMotion: reduceMotion), value: daylightPaperEnabled)
                .holoContentColumn(paintsBackground: false)
            }
            .clipped()
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .swipeBackToDismiss(isEnabled: showsBackButton, ignoreNavigationStack: true) { dismiss() }
    }

    private func paperToggleRow(title: String, subtitle: String?, isOn: Binding<Bool>) -> some View {
        HoloPropertyRow(title: title, subtitle: subtitle, showsChevron: false) {
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.holoPaper)
                .accessibilityLabel(Text(title))
        }
    }

    private func homeTemplateRow(_ style: HomeTemplateStyle) -> some View {
        let isSelected = style == homeTemplateManager.currentStyle
        return Button {
            homeTemplateManager.updateStyle(style)
        } label: {
            HStack(spacing: HoloSpacing.md) {
                // 缩略图保持中性底（不传选中态，避免旧版橙色选中描边进入纸本页）；已选由行右对勾表达
                SettingsAppearancePage.homeTemplateThumbnail(style, isSelected: false)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(style.displayName)
                            .font(.system(size: 16.5, weight: .medium))
                            .foregroundStyle(Color.holoInkDeep)
                        if style == .moonPhase {
                            Text(String(localized: "默认"))
                                .font(.system(size: 10.5, weight: .regular))
                                .foregroundStyle(Color.holoInkSoft)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .stroke(Color.holoRuleStrong, lineWidth: 0.5)
                                )
                        }
                    }
                    Text(style.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkSoft)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(Color.holoInkDeep)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: HoloPaperMetrics.propertyRowTwoLineHeight + 4)
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
            }
        }
        .buttonStyle(HoloPressStyle())
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
