//
//  SettingsPaperPage.swift
//  Holo
//
//  设置主页纸本版（2026-12-02 R2 B1 属性行长列表）：
//  账号条 + 六组属性行 + 危险区两条纯文字。对齐全 App 统一页头 HoloPageHeader（圆底返回钮 + 宋体大标题 + 朱砂短线）。
//  所有行值来自 SettingsRowValues 纯函数；异步值先空后补，不阻塞首屏。
//

import SwiftUI
import AuthenticationServices

struct SettingsPaperPage: View {
    @ObservedObject private var darkModeManager = DarkModeManager.shared
    @ObservedObject private var authService = AppleSignInAuthService.shared
    @Environment(\.colorScheme) private var systemColorScheme

    let isPushed: Bool
    var selectedRouteId: String? = nil
    let onClose: () -> Void

    // 行值快照（由宿主 SettingsView 异步读入后传入）
    var appearanceValue: String
    var notificationValue: String
    var stickerValue: String?
    var iCloudValue: String
    var dataRecordsValue: String?
    var calendarValue: String?
    var appLockValue: String
    var aiConsentValue: String
    var thoughtScopeValue: String?
    var holoAIValue: String = ""
    var versionValue: String
    var isSignedIn: Bool
    var accountSubtitle: String
    var accountErrorText: String?
    var accountDataDeletionMessage: String?
    var accountDataDeletionFailed: Bool = false
    /// Apple 登录授权撤销未确认时显示重试入口（P1-05，与另一处设置入口共用同一套结果）
    var appleRevocationNeedsUserAction: Bool = false
    var onRetryAppleRevocation: (() -> Void)?

    @Binding var showsThoughtExcerpt: Bool

    // 路由回调
    let onOpenAppearance: () -> Void
    let onOpenStickerLibrary: () -> Void
    let onOpenNotifications: () -> Void
    let onOpenICloudSync: () -> Void
    let onOpenRecycleBin: () -> Void
    let onOpenDataManagement: () -> Void
    let onOpenFinanceTransfer: () -> Void
    let onOpenCalendar: () -> Void
    let onOpenAppLock: () -> Void
    let onOpenAIConsent: () -> Void
    let onOpenThoughtAIScope: () -> Void
    let onOpenPrivacyPolicy: () -> Void
    let onOpenHoloAISettings: () -> Void
    let onOpenThoughtSettings: () -> Void
    let onOpenHelp: () -> Void
    let onOpenFeedback: () -> Void
    let onOpenAbout: () -> Void
    var onOpenDeveloperOptions: (() -> Void)? = nil
    let onSignInCompletion: () -> Void
    let onSignOut: () -> Void
    let onDeleteAccount: () -> Void

    @AppStorage(HoloPaperSettings.daylightKey) private var daylightPaperEnabled = true
    @AppStorage(HoloPaperSettings.agingKey) private var memoryAgingEnabled = true

    private static var daylightPaperSubtitle: String? {
        #if os(macOS)
        return nil
        #else
        return String(localized: "早晨更亮，夜里更暖。只影响首页和我的积累。")
        #endif
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                accountBar
                sectionLabel("使用偏好", topPadding: 26)
                HoloPropertyList {
                    HoloPropertyRow(title: String(localized: "外观"), value: appearanceValue, action: onOpenAppearance)
                        .modifier(SettingsSplitRowHighlight(isSelected: selectedRouteId == "appearance"))
                        .accessibilityIdentifier("settings.appearance")
                    HoloPropertyRow(title: String(localized: "通知设置"), value: notificationValue, action: onOpenNotifications)
                        .modifier(SettingsSplitRowHighlight(isSelected: selectedRouteId == "notifications"))
                        .accessibilityIdentifier("settings.notifications")
                    // macOS：Mac 版隐藏「我的贴纸」入口（数据与 iCloud 同步仍完整保留）
                    #if !os(macOS)
                    HoloPropertyRow(
                        title: String(localized: "我的贴纸"),
                        value: stickerValue ?? "",
                        subtitle: nil,
                        action: onOpenStickerLibrary
                    )
                    .accessibilityHint(Text("管理、分组与复用已制作的贴纸"))
                    #endif
                }

                sectionLabel("数据与同步")
                HoloPropertyList {
                    HoloPropertyRow(title: String(localized: "iCloud 同步"), value: iCloudValue, action: onOpenICloudSync)
                        .modifier(SettingsSplitRowHighlight(isSelected: selectedRouteId == "iCloudSync"))
                    HoloPropertyRow(
                        title: String(localized: "最近删除"),
                        value: String(localized: "30 天内"),
                        action: onOpenRecycleBin
                    )
                    .accessibilityIdentifier("settings.recentlyDeleted")
                    .accessibilityHint(Text("找回 30 天内删除的记录"))
                    HoloPropertyRow(
                        title: String(localized: "数据管理"),
                        value: dataRecordsValue ?? "",
                        subtitle: nil,
                        action: onOpenDataManagement
                    )
                    .accessibilityHint(Text("记录数量、存储与缓存"))
                    HoloPropertyRow(
                        title: String(localized: "账单导入与导出"),
                        subtitle: String(localized: "批量导入或导出微信、支付宝与银行账单文件"),
                        action: onOpenFinanceTransfer
                    )
                        .accessibilityIdentifier("settings.financeTransfer")
                        .accessibilityHint(Text("微信、支付宝与银行账单"))
                    // macOS：日历接入依赖的系统权限 Mac 版尚未申请，入口先不露出
                    #if !os(macOS)
                    HoloPropertyRow(
                        title: String(localized: "日历接入"),
                        value: calendarValue ?? "",
                        subtitle: nil,
                        action: onOpenCalendar
                    )
                    .accessibilityHint(Text("系统日历与任务同步"))
                    #endif
                }

                sectionLabel("隐私与安全")
                HoloPropertyList {
                    HoloPropertyRow(title: String(localized: "应用锁"), value: appLockValue, action: onOpenAppLock)
                        .modifier(SettingsSplitRowHighlight(isSelected: selectedRouteId == "appLock"))
                        .accessibilityIdentifier("settings.appLock")
                    // macOS：Mac 版没有桌面小组件，这一项没有对象
                    #if !os(macOS)
                    HoloPropertyRow(
                        title: String(localized: "小组件显示想法原文"),
                        subtitle: String(localized: "关闭后隐藏原文，仅显示来源"),
                        showsChevron: false
                    ) {
                        Toggle("", isOn: $showsThoughtExcerpt)
                            .labelsHidden()
                            .toggleStyle(.holoPaper)
                            .accessibilityLabel(Text("小组件显示想法原文"))
                    }
                    #endif
                    HoloPropertyRow(title: String(localized: "隐私政策"), action: onOpenPrivacyPolicy)
                }

                sectionLabel("AI 与记忆")
                HoloPropertyList {
                    HoloPropertyRow(title: String(localized: "HoloAI 设置"), value: holoAIValue, action: onOpenHoloAISettings)
                        .modifier(SettingsSplitRowHighlight(isSelected: selectedRouteId == "holoAI"))
                        .accessibilityHint(Text("统一管理各模块 AI 服务、数据授权与隐私边界"))
                    HoloPropertyRow(title: String(localized: "想法设置"), action: onOpenThoughtSettings)
                        .accessibilityHint(Text("主题、标签与数据清理"))
                }

                // macOS：外观子页已承载纸张设置，主页不再重复堆一组
                #if !os(macOS)
                sectionLabel(String(localized: "纸张"))
                HoloPropertyList {
                    HoloPropertyRow(
                        title: String(localized: "随时间变换纸色"),
                        // macOS：Mac 版没有手机那个首页，副标题里「只影响首页和我的积累」不准确
                        subtitle: Self.daylightPaperSubtitle,
                        showsChevron: false
                    ) {
                        Toggle("", isOn: $daylightPaperEnabled)
                            .labelsHidden()
                            .toggleStyle(.holoPaper)
                            .accessibilityLabel(Text("随时间变换纸色"))
                    }
                    HoloPropertyRow(
                        title: String(localized: "旧记忆慢慢泛黄"),
                        subtitle: String(localized: "记忆长廊里越早的日子，纸色越旧。"),
                        showsChevron: false
                    ) {
                        Toggle("", isOn: $memoryAgingEnabled)
                            .labelsHidden()
                            .toggleStyle(.holoPaper)
                            .accessibilityLabel(Text("旧记忆慢慢泛黄"))
                    }
                }
                #endif

                sectionLabel("帮助与关于")
                HoloPropertyList {
                    HoloPropertyRow(title: String(localized: "使用帮助"), action: onOpenHelp)
                        .modifier(SettingsSplitRowHighlight(isSelected: selectedRouteId == "help"))
                    HoloPropertyRow(title: String(localized: "意见反馈"), action: onOpenFeedback)
                    HoloPropertyRow(title: String(localized: "关于 Holo"), value: versionValue, action: onOpenAbout)
                        .modifier(SettingsSplitRowHighlight(isSelected: selectedRouteId == "about"))
                }

                #if DEBUG
                sectionLabel("开发者")
                HoloPropertyList {
                    HoloPropertyRow(title: "开发者选项", subtitle: "调试与实验工具", action: onOpenDeveloperOptions)
                }
                #endif

                dangerZone
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.top, 10)
            .padding(.bottom, 34)
            .holoContentColumn(paintsBackground: false)
        }
        .clipped()
    }

    // MARK: - 账号条

    private var accountBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloHairlineDivider(isStrong: true)
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Apple 账号")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.holoInkDeep)
                    Text(isSignedIn && authService.crossDeviceLinkState.needsUserAction ? String(localized: "跨设备会员尚未同步，请重新验证 Apple 账号") : accountSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkSoft)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let accountErrorText {
                        Text(accountErrorText)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if !isSignedIn || authService.crossDeviceLinkState.needsUserAction {
                    let isDark = (darkModeManager.colorScheme ?? systemColorScheme) == .dark
                    SignInWithAppleButton(.signIn) { request in
                        AppleSignInAuthService.shared.configureSignInRequest(request)
                    } onCompletion: { result in
                        AppleSignInAuthService.shared.handleSignInCompletion(result)
                        onSignInCompletion()
                    }
                    .signInWithAppleButtonStyle(isDark ? .white : .black)
                    // ASAuthorizationAppleIDButton 的明暗样式在创建时固化，切明暗必须换 id 重建按钮
                    .id(isDark)
                    .frame(width: 140, height: 34)
                    .clipShape(Capsule())
                    .accessibilityIdentifier("settings.signInWithApple")
                }
            }
            .padding(.vertical, 14)
            HoloHairlineDivider()
        }
        .padding(.top, 4)
    }

    // MARK: - 小标题

    private func sectionLabel(_ text: String, topPadding: CGFloat = 26) -> some View {
        HoloSectionLabel(text: text)
            .padding(.top, topPadding)
    }

    // MARK: - 危险区

    private var dangerZone: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isSignedIn {
                Button(action: onSignOut) {
                    Text("退出 Apple 登录")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.holoInkDeep)
                        .frame(minHeight: HoloPaperMetrics.hitTarget, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoloPressStyle())
                .padding(.vertical, -15)
            }
            Button(action: onDeleteAccount) {
                Text("删除账号与 Holo 数据")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.holoToolError)
                    .frame(minHeight: HoloPaperMetrics.hitTarget, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .padding(.vertical, -15)
            if let accountDataDeletionMessage {
                Text(accountDataDeletionMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(accountDataDeletionFailed ? Color.holoToolError : Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if appleRevocationNeedsUserAction, let onRetryAppleRevocation {
                Button(action: onRetryAppleRevocation) {
                    Text(AccountDeletionFeedback.retryButtonTitle)
                        .font(.system(size: 15))
                        .foregroundStyle(Color.holoInkDeep)
                        .frame(minHeight: HoloPaperMetrics.hitTarget, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoloPressStyle())
                .padding(.vertical, -15)
            }
        }
        .padding(.top, 20)
    }
}

private struct SettingsSplitRowHighlight: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        #if os(macOS)
        content.holoMacSplitRowSelected(isSelected)
        #else
        content
        #endif
    }
}
