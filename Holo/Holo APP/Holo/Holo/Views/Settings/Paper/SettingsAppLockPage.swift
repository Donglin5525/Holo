//
//  SettingsAppLockPage.swift
//  Holo
//
//  应用锁独立二级页（2026-12-02 R2 B5）：开关行 + 开启后出现的「锁定时机」下划线分段。
//  开关逻辑沿用 SettingsView 的预检 + 现场验证 + 意图防回调覆盖；验证类 alert 挂在本页。
//

import SwiftUI

struct SettingsAppLockPage: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var showsBackButton = true
    @ObservedObject private var appLockSettings = AppLockSettings.shared
    @ObservedObject private var appLockManager = AppLockManager.shared

    @State private var showUnavailableAlert = false
    @State private var unavailableMessage: String?
    @State private var enablePending = false

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(title: String(localized: "应用锁"), style: .compact, onBack: showsBackButton ? { dismiss() } : nil, topInset: 8)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HoloPropertyList {
                        HoloPropertyRow(
                            title: String(localized: "应用锁"),
                            subtitle: subtitle,
                            showsChevron: false
                        ) {
                            Toggle("", isOn: appLockBinding)
                                .labelsHidden()
                                .toggleStyle(.holoPaper)
                                .accessibilityLabel(Text("应用锁"))
                        }
                    }

                    if appLockSettings.isEnabled {
                        HoloSectionLabel(text: "锁定时机")
                            .padding(.top, 26)
                        HoloUnderlineSegment(
                            items: AppLockSettings.GraceStyle.allCases.map {
                                HoloSegmentItem(tag: $0, title: $0.shortName)
                            },
                            selection: Binding(
                                get: { appLockSettings.graceStyle },
                                set: { appLockSettings.graceStyle = $0 }
                            ),
                            style: .filled
                        )
                        HoloFootnote(text: appLockSettings.graceStyle.subtitle)
                            .padding(.top, 12)
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 12)
                .padding(.bottom, 34)
                // 开关应用锁时，「锁定时机」板块展开/收起，不硬切
                .animation(HoloAnimation.resolved(HoloAnimation.standard, reduceMotion: reduceMotion), value: appLockSettings.isEnabled)
                .holoContentColumn(paintsBackground: false)
            }
            .clipped()
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .swipeBackToDismiss(isEnabled: showsBackButton, ignoreNavigationStack: true) { dismiss() }
        .alert("无法开启应用锁", isPresented: $showUnavailableAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(unavailableMessage ?? "")
        }
    }

    private var subtitle: String {
        if !appLockSettings.isEnabled {
            #if os(macOS)
            return String(localized: "打开 Holo 时验证触控 ID 或登录密码")
            #else
            return String(localized: "打开 Holo 时验证面容或设备密码")
            #endif
        }
        return String(localized: "已开启 · \(appLockSettings.graceStyle.subtitle)")
    }

    private var appLockBinding: Binding<Bool> {
        Binding(
            get: { appLockSettings.isEnabled },
            set: { wantsOn in
                enablePending = wantsOn
                guard wantsOn else {
                    appLockSettings.isEnabled = false
                    return
                }
                switch appLockManager.deviceLockReadiness() {
                case .unavailable(let message):
                    enablePending = false
                    unavailableMessage = message
                    showUnavailableAlert = true
                case .ready:
                    Task { @MainActor in
                        let confirmed = await appLockManager.validateForEnabling()
                        if confirmed, enablePending {
                            appLockSettings.isEnabled = true
                        }
                        enablePending = false
                    }
                }
            }
        )
    }
}
