//
//  HoloAIUserSettingsPaperContent.swift
//  Holo
//
//  HoloAI 设置页纸本版（2026-12-20 方案 B · 形态二：底部纸本演示卡）：
//  总开关「开启 HoloAI」 + 核心理解与对话（2 项） + 各界面 AI 服务（6 项） + 隐私与边界（2 项）。
//  点击任意模块行左半区弹出底部纸本演示卡（微缩界面动效 + 开/关实时对比）；右侧暖墨开关直接切换。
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
    var categoryLearnedMappingSheet: () -> AnyView = { AnyView(EmptyView()) }
    var receiptBookingSettingsSheet: () -> AnyView = { AnyView(EmptyView()) }
    var loadExcludedTagCount: () -> Int = { 0 }
    var isPushed: Bool = false
    var showsBackButton: Bool = true

    private enum HoloAISettingsRoute: Hashable {
        case profile
    }

    private enum HoloAISettingsSheet: Identifiable {
        case demo(HoloAIModuleID)
        case thoughtOrganization
        case thoughtAIScope
        case categoryMappings
        case captureSettings
        case privacyPolicy
        #if DEBUG
        case developerAISettings
        #endif

        var id: String {
            switch self {
            case .demo(let module): return "demo.\(module.rawValue)"
            case .thoughtOrganization: return "thoughtOrganization"
            case .thoughtAIScope: return "thoughtAIScope"
            case .categoryMappings: return "categoryMappings"
            case .captureSettings: return "captureSettings"
            case .privacyPolicy: return "privacyPolicy"
            #if DEBUG
            case .developerAISettings: return "developerAISettings"
            #endif
            }
        }
    }

    @ObservedObject private var coordinator = HoloAIModuleCoordinator.shared
    @ObservedObject private var consent = HoloAIDataProcessingConsent.shared

    @State private var destination: HoloAISettingsRoute?
    @State private var activeSheet: HoloAISettingsSheet?
    @State private var showsCloudProcessingDetails = false
    @State private var showsResetDiscoveryConfirm = false
    @State private var excludedTagCount: Int = 0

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
                        .foregroundStyle(Color.holoInkSoft)
                        .lineSpacing(8)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.holoToolAction)
                            .frame(width: 4.5, height: 4.5)
                            .accessibilityHidden(true)
                        Text("点击任意一行可弹出演示卡，直观查看开启与关闭的实际差异")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoInkSoft.opacity(0.9))
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 16)

                    masterToggleSection

                    sectionHeader(
                        title: String(localized: "核心理解与对话"),
                        trailing: coordinator.isMasterEnabled
                            ? String(localized: "已开 \(coordinator.enabledModuleCount)/\(HoloAIModuleID.allCases.count)")
                            : String(localized: "已暂停"),
                        topPadding: 24
                    )
                    HoloPropertyList {
                        ForEach(HoloAIModuleID.coreModules) { module in
                            moduleRow(module)
                        }
                    }

                    HoloSectionLabel(text: String(localized: "各界面 AI 服务"))
                        .padding(.top, 24)
                    HoloPropertyList {
                        ForEach(HoloAIModuleID.featureModules) { module in
                            moduleRow(module)
                        }
                    }

                    HoloFootnote(text: String(localized: "周/月回放提醒统一在「通知设置」管理，不在此重复占位。"))
                        .padding(.top, 10)

                    HoloSectionLabel(text: String(localized: "隐私与边界"))
                        .padding(.top, 26)
                    HoloPropertyList {
                        HoloPropertyRow(
                            title: String(localized: "不参与 AI 的想法"),
                            value: excludedTagCount > 0
                                ? String(localized: "\(excludedTagCount) 个标签")
                                : String(localized: "未排除"),
                            subtitle: String(localized: "按标签排除私密内容，适用于全部 AI 处理"),
                            action: { activeSheet = .thoughtAIScope }
                        )
                        .accessibilityIdentifier("settings.holoai.privacy.aiScope")

                        cloudProcessingRow

                        #if DEBUG
                        HoloPropertyRow(
                            title: "开发者 AI 设置",
                            tone: .dimmed,
                            action: { activeSheet = .developerAISettings }
                        )
                        .accessibilityIdentifier("settings.holoai.debug.aiSettings")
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
        .navigationDestination(item: $destination) { destination in
            switch destination {
            case .profile:
                HoloProfileEditorView(isPushed: true)
            }
        }
        .sheet(item: $activeSheet, onDismiss: {
            excludedTagCount = loadExcludedTagCount()
        }) { sheet in
            sheetContent(for: sheet)
        }
        .holoBottomConfirm(
            isPresented: $showsResetDiscoveryConfirm,
            title: String(localized: "重置不感兴趣偏好？"),
            message: String(localized: "清除你标记过的「不太准确」和「不想看这类」。不影响你的任何记录。"),
            confirmTitle: String(localized: "重置")
        ) {
            Task {
                await discoveryService.resetFeedbackSuppression()
                HoloToastCenter.shared.show(String(localized: "已重置不感兴趣偏好"), type: .success)
            }
        }
        .onAppear {
            excludedTagCount = loadExcludedTagCount()
            if consent.isGranted {
                coordinator.applyDefaultEnablementOnConsentIfNeeded(discoveryService: discoveryService)
            }
        }
    }

    // MARK: - 总开关

    private var masterToggleSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloHairlineDivider(isStrong: true)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("开启 HoloAI")
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundStyle(Color.holoInkDeep)
                    Text("总开关；关闭后全部 AI 服务暂停，不影响本地记录。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkSoft)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { consent.isGranted },
                    set: { enabled in
                        coordinator.setMasterEnabled(enabled, discoveryService: discoveryService)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.holoPaper)
                .accessibilityLabel(Text("开启 HoloAI"))
                .accessibilityIdentifier("settings.holoai.master.toggle")
            }
            .padding(.vertical, 12)
            HoloHairlineDivider(isStrong: true)

            if !consent.isGranted {
                Text("已关闭 HoloAI 总开关，下方全部 \(HoloAIModuleID.allCases.count) 个模块的 AI 服务均已暂停；你的原始记录不会被删除。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolAction)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
    }

    // MARK: - 分组标题（带右侧计数）

    private func sectionHeader(title: String, trailing: String, topPadding: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.8)
                .foregroundStyle(Color.holoInkSoft)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Text(trailing)
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Color.holoInkSoft)
        }
        .padding(.top, topPadding)
        .padding(.bottom, 8)
    }

    // MARK: - 模块开关行

    private func moduleRow(_ module: HoloAIModuleID) -> some View {
        let masterOn = coordinator.isMasterEnabled
        let isOn = coordinator.isModuleEnabled(module)

        return HStack(spacing: 10) {
            Button {
                activeSheet = .demo(module)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(module.title)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.holoInkDeep)
                            .lineLimit(1)
                        if let stamp = module.moduleStamp {
                            HoloInlineStamp(text: stamp, tone: .neutral, fontSize: 10)
                        }
                    }
                    Text(module.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkSoft)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("点此看演示 ›")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.holoInkSoft.opacity(0.85))
                        .padding(.top, 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .opacity(masterOn ? 1 : 0.5)
            .accessibilityIdentifier("settings.holoai.module.demo.\(module.rawValue)")

            Toggle("", isOn: Binding(
                get: { isOn },
                set: { newValue in
                    coordinator.setModule(module, enabled: newValue, discoveryService: discoveryService)
                }
            ))
            .labelsHidden()
            .toggleStyle(.holoPaper)
            .disabled(!masterOn)
            .accessibilityLabel(Text(module.title))
            .accessibilityIdentifier("settings.holoai.module.toggle.\(module.rawValue)")
        }
        .padding(.vertical, 10)
        .frame(minHeight: 62)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
        }
    }

    // MARK: - 弹层内容

    @ViewBuilder
    private func sheetContent(for sheet: HoloAISettingsSheet) -> some View {
        switch sheet {
        case .demo(let module):
            HoloAIModuleDemoSheet(
                module: module,
                isMasterEnabled: coordinator.isMasterEnabled,
                isModuleEnabled: coordinator.isModuleEnabled(module),
                onToggle: { newValue in
                    coordinator.setModule(module, enabled: newValue, discoveryService: discoveryService)
                },
                onClose: { activeSheet = nil },
                onOpenProfile: {
                    runAfterClosingSheet { destination = .profile }
                },
                onOpenMemoryGallery: {
                    runAfterClosingSheet { onOpenMemoryGallery() }
                },
                onResetDiscoveryFeedback: {
                    runAfterClosingSheet { showsResetDiscoveryConfirm = true }
                },
                onOpenThoughtManagement: {
                    runAfterClosingSheet { activeSheet = .thoughtOrganization }
                },
                onOpenCategoryMappings: {
                    runAfterClosingSheet { activeSheet = .categoryMappings }
                },
                onOpenCaptureSettings: {
                    runAfterClosingSheet { activeSheet = .captureSettings }
                }
            )
        case .thoughtOrganization:
            thoughtOrganizationSheet()
                .holoMacSheetIfNeeded()
        case .thoughtAIScope:
            thoughtAIScopeSheet()
                .holoMacSheetIfNeeded()
        case .categoryMappings:
            categoryLearnedMappingSheet()
                .holoMacSheetIfNeeded()
        case .captureSettings:
            receiptBookingSettingsSheet()
                .holoMacSheetIfNeeded()
        case .privacyPolicy:
            LegalDocumentSheet(documentType: .privacyPolicy)
        #if DEBUG
        case .developerAISettings:
            NavigationStack {
                AISettingsView()
            }
        #endif
        }
    }

    private func runAfterClosingSheet(_ action: @escaping () -> Void) {
        activeSheet = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            action()
        }
    }

    // MARK: - AI 如何处理我的数据

    private var cloudProcessingRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(HoloAnimation.quick) {
                    showsCloudProcessingDetails.toggle()
                }
            } label: {
                HoloPropertyRow(
                    title: String(localized: "AI 如何处理我的数据"),
                    subtitle: String(localized: "用白话看清哪些内容会经云端处理"),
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
                VStack(alignment: .leading, spacing: 11) {
                    cloudBullet(
                        title: String(localized: "你主动发起时"),
                        detail: String(localized: "对话、深度分析、识图与语音转文字，会把必要片段经 Holo 后端交给第三方 AI 或语音服务处理。")
                    )
                    cloudBullet(
                        title: String(localized: "自动整理开启时"),
                        detail: String(localized: "只处理你打开的模块所需的内容，被排除标签的想法全程不可见。")
                    )
                    cloudBullet(
                        title: String(localized: "随时可停"),
                        detail: String(localized: "关闭总开关或单项开关后立即停止新的外部处理，你的原始记录不会被删除。")
                    )
                    Button(String(localized: "查看隐私政策")) {
                        activeSheet = .privacyPolicy
                    }
                    .buttonStyle(.holoTextLink)
                }
                .padding(.vertical, 12)
                .padding(.leading, 2)
            }
        }
    }

    private func cloudBullet(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.holoInkDeep)
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.holoInkSoft)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension View {
    @ViewBuilder
    func holoMacSheetIfNeeded() -> some View {
        #if os(macOS)
        self.holoMacSheetContainer(minWidth: 480, idealWidth: 540, minHeight: 480, idealHeight: 560)
        #else
        self
        #endif
    }
}
