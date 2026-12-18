//
//  HoloAIUserSettingsPaperContent.swift
//  Holo
//
//  HoloAI 设置页纸本版（2026-12-02 R2 B6）：引导句 + 主条目 + 关于你 / 自动处理 / 数据与隐私 三组属性行。
//  从聊天弹层和系统设置共用同一套子页导航。
//

import SwiftUI

struct HoloAIUserSettingsPaperContent: View {
    @Environment(\.dismiss) private var dismiss
    let discoveryState: DiscoverySettingsDetailState
    let discoveryService: any DiscoveryService
    let onOpenMemoryGallery: () -> Void
    let memoryDestination: () -> AnyView
    let thoughtOrganizationSheet: () -> AnyView
    let thoughtAIScopeSheet: () -> AnyView
    var isPushed: Bool = false
    var showsBackButton: Bool = true

    private enum Destination: Hashable {
        case discovery
        case profile
        case memory
        case replay
        case consent
    }

    @ObservedObject private var consent = HoloAIDataProcessingConsent.shared
    @ObservedObject private var insightSettings = MemoryInsightScheduleSettings.shared
    @AppStorage(ThoughtSemanticFeatureFlags.automaticKey) private var thoughtOrganizeAutomatic = ThoughtSemanticFeatureFlags.automaticEnabled

    @State private var destination: Destination?
    @State private var showsThoughtOrganization = false
    @State private var showsCloudProcessingDetails = false
    @State private var showsThoughtAIScope = false
    #if DEBUG
    @State private var showsDeveloperAISettings = false
    #endif

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(
                title: String(localized: "HoloAI 设置"),
                style: .compact,
                onBack: showsBackButton ? { dismiss() } : nil,
                backSystemName: isPushed ? "chevron.left" : "xmark",
                backAccessibilityId: isPushed ? "page.back" : "settings.holoai.close",
                backAccessibilityLabel: String(localized: isPushed ? "返回" : "关闭"),
                topInset: 8
            )

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("让 Holo 以你选择的方式理解你。")
                        .font(.holoEditorialSerifFixed(size: 15))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineSpacing(8)

                    HoloPropertyList {
                        HoloPropertyRow(
                            title: "一个发现",
                            subtitle: DiscoverySettingsCopy.summaryText(for: discoveryState),
                            action: { destination = .discovery }
                        )
                        .accessibilityIdentifier("settings.holoai.main.discovery")
                    }
                    .padding(.top, 16)

                    HoloSectionLabel(text: "关于你")
                        .padding(.top, 26)
                    HoloPropertyList {
                        HoloPropertyRow(
                            title: "个人档案", subtitle: "你的角色与偏好",
                            action: { destination = .profile }
                        )
                        .accessibilityIdentifier("settings.holoai.about.profile")

                        HoloPropertyRow(
                            title: "长期记忆", subtitle: "记忆开关与内容管理",
                            action: { destination = .memory }
                        )
                        .accessibilityIdentifier("settings.holoai.about.memory")
                    }

                    HoloSectionLabel(text: "自动处理")
                        .padding(.top, 26)
                    HoloPropertyList {
                        Button {
                            showsThoughtOrganization = true
                        } label: {
                            HoloPropertyRow(
                                title: "想法设置",
                                subtitle: thoughtOrganizeAutomatic ? "已开启 · 主题归类与相关笔记" : "已关闭"
                            )
                        }
                        .buttonStyle(HoloPressStyle())
                        .accessibilityIdentifier("settings.holoai.auto.organize")

                        HoloPropertyRow(
                            title: "周期回放", subtitle: replaySummary,
                            action: { destination = .replay }
                        )
                        .accessibilityIdentifier("settings.holoai.auto.replay")
                    }
                    if !consent.isGranted {
                        HoloFootnote(text: "未授予数据处理授权：自动处理处于暂停状态，不会在后台运行。")
                            .padding(.top, 10)
                    }

                    HoloSectionLabel(text: "数据与隐私")
                        .padding(.top, 26)
                    HoloPropertyList {
                        HoloPropertyRow(
                            title: "数据处理授权",
                            subtitle: consent.isGranted ? "已授权，可随时撤回" : "未授权，AI 功能暂停",
                            action: { destination = .consent }
                        )
                        .accessibilityIdentifier("settings.holoai.privacy.consent")

                        Button {
                            showsThoughtAIScope = true
                        } label: {
                            HoloPropertyRow(title: "不参与 AI 的想法", subtitle: "按标签排除，适用于全部 AI 处理")
                        }
                        .buttonStyle(HoloPressStyle())
                        .accessibilityIdentifier("settings.holoai.privacy.aiScope")

                        cloudProcessingRow

                        #if DEBUG
                        Button {
                            showsDeveloperAISettings = true
                        } label: {
                            HoloPropertyRow(title: "开发者 AI 设置", tone: .dimmed)
                        }
                        .buttonStyle(HoloPressStyle())
                        .accessibilityIdentifier("settings.holoai.debug.aiSettings")
                        .sheet(isPresented: $showsDeveloperAISettings) {
                            NavigationStack {
                                AISettingsView()
                            }
                        }
                        #endif
                    }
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
        .swipeBackToDismiss(isEnabled: showsBackButton && destination == nil, ignoreNavigationStack: isPushed) { dismiss() }
        // 本页也会由设置通过绑定推入。子页沿用绑定式导航，避免在已推入的视图上追加路径值。
        .navigationDestination(item: $destination) { destination in
            switch destination {
            case .discovery:
                DiscoverySettingsView(state: discoveryState, service: discoveryService)
            case .profile:
                HoloProfileEditorView(isPushed: true)
            case .memory:
                memoryDestination()
            case .replay:
                HoloAIReplayPaperPage(consent: consent, insightSettings: insightSettings)
            case .consent:
                AIDataProcessingConsentView(isPushed: true)
            }
        }
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding) { sheet in
            Group {
                switch sheet {
                case .thoughtOrganization:
                    thoughtOrganizationSheet()
                case .thoughtAIScope:
                    thoughtAIScopeSheet()
                }
            }
            .holoMacSheetContainer(minWidth: 480, idealWidth: 540, minHeight: 480, idealHeight: 560)
        }
        #else
        .sheet(isPresented: $showsThoughtOrganization) {
            thoughtOrganizationSheet()
        }
        .sheet(isPresented: $showsThoughtAIScope) {
            thoughtAIScopeSheet()
        }
        #endif
    }

    #if os(macOS)
    private enum MacPaperAISheet: String, Identifiable {
        case thoughtOrganization
        case thoughtAIScope
        var id: String { rawValue }
    }

    private var macUnifiedSheetBinding: Binding<MacPaperAISheet?> {
        Binding(
            get: {
                if showsThoughtOrganization { return .thoughtOrganization }
                if showsThoughtAIScope { return .thoughtAIScope }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showsThoughtOrganization { showsThoughtOrganization = false; return }
                if showsThoughtAIScope { showsThoughtAIScope = false; return }
            }
        )
    }
    #endif

    private var replaySummary: String {
        var parts: [String] = []
        if insightSettings.weeklyAutoGenerationEnabled { parts.append("每周观察") }
        if insightSettings.backgroundAutoGenerationEnabled { parts.append("日/月回放") }
        if insightSettings.weeklyReminderEnabled || insightSettings.monthlyReminderEnabled { parts.append("提醒") }
        return parts.isEmpty ? "未开启自动生成" : parts.joined(separator: " · ")
    }

    // MARK: - 云端处理说明

    private var cloudProcessingRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(HoloAnimation.quick) {
                    showsCloudProcessingDetails.toggle()
                }
            } label: {
                HoloPropertyRow(
                    title: "云端处理说明",
                    subtitle: "查看 AI 会处理哪些内容",
                    showsChevron: false
                ) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Color.holoInkSoft)
                        .rotationEffect(.degrees(showsCloudProcessingDetails ? 90 : 0))
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(HoloPressStyle())
            .accessibilityIdentifier("settings.holoai.privacy.cloudNote")

            if showsCloudProcessingDetails {
                VStack(alignment: .leading, spacing: 12) {
                    cloudBullet(
                        title: "主动分析（你发起）",
                        detail: "对话、深度分析和周期回放会将你的问题及本次回答所需的必要记录片段，经 Holo 后端交给第三方 AI 或语音服务处理。"
                    )
                    cloudBullet(
                        title: "自动处理（按你的设置）",
                        detail: "想法智能整理、一个发现与周期回放按各自开关运行，只处理所需的必要内容；一个发现还受你选择的数据范围约束。"
                    )
                    cloudBullet(
                        title: "共同的边界",
                        detail: "撤回数据处理授权后，停止新的外部处理，一个发现随之关闭。你的原始记录不会被删除。"
                    )
                }
                .padding(.vertical, 12)
                .padding(.leading, 2)
            }
        }
    }

    private func cloudBullet(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.holoInkDeep)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 周期回放子页（带统一紧凑页头 HoloPageHeader 与边缘右滑返回）
private struct HoloAIReplayPaperPage: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var consent: HoloAIDataProcessingConsent
    @ObservedObject var insightSettings: MemoryInsightScheduleSettings

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(title: String(localized: "周期回放"), style: .compact, onBack: { dismiss() }, topInset: 8)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HoloSectionLabel(text: "自动生成")
                        .padding(.top, 8)
                    HoloPropertyList {
                        replayToggleRow(
                            title: "自动生成每周观察",
                            subtitle: "整理上周记录中的变化与联系",
                            isOn: $insightSettings.weeklyAutoGenerationEnabled,
                            axID: "settings.holoai.replay.weeklyObservation"
                        )
                        replayToggleRow(
                            title: "自动生成日/月回放",
                            subtitle: "后台整理日/月回放，未完成时在打开 Holo 后补充",
                            isOn: $insightSettings.backgroundAutoGenerationEnabled,
                            axID: "settings.holoai.replay.autoGeneration"
                        )
                    }

                    HoloSectionLabel(text: "提醒")
                        .padding(.top, 26)
                    HoloPropertyList {
                        replayToggleRow(
                            title: "每周提醒我生成周回放",
                            subtitle: insightSettings.weeklyReminderEnabled
                                ? "每周\(insightSettings.weeklyReminderWeekdayName) \(String(format: "%02d", insightSettings.weeklyReminderHour)):00"
                                : "默认关闭",
                            isOn: $insightSettings.weeklyReminderEnabled,
                            axID: "settings.holoai.replay.weeklyReminder"
                        )
                        replayToggleRow(
                            title: "每月提醒我生成月回放",
                            subtitle: insightSettings.monthlyReminderEnabled
                                ? "每月\(insightSettings.monthlyReminderDay)日 \(String(format: "%02d", insightSettings.monthlyReminderHour)):00"
                                : "默认关闭",
                            isOn: $insightSettings.monthlyReminderEnabled,
                            axID: "settings.holoai.replay.monthlyReminder"
                        )
                    }

                    if !consent.isGranted {
                        HoloFootnote(text: "AI 数据授权已关闭，自动生成暂停。可在「设置 → 隐私与安全 → AI 数据授权」中开启。")
                            .padding(.top, 10)
                    }
                    HoloFootnote(text: "提醒与自动生成分别控制。提醒时间可在「通知设置」中调整。")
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
        .swipeBackToDismiss(ignoreNavigationStack: true) { dismiss() }
    }

    private func replayToggleRow(title: String, subtitle: String, isOn: Binding<Bool>, axID: String) -> some View {
        HoloPropertyRow(title: title, subtitle: subtitle, showsChevron: false) {
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.holoPaper)
                .disabled(!consent.isGranted)
                .opacity(consent.isGranted ? 1 : 0.5)
                .accessibilityLabel(Text(title))
        }
        .accessibilityIdentifier(axID)
    }
}
