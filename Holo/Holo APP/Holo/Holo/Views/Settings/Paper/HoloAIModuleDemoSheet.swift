//
//  HoloAIModuleDemoSheet.swift
//  Holo
//
//  HoloAI 设置「形态二 · 底部纸本演示卡」半高抽屉：
//  顶部标题与模块印记 + 大号动画演示框 + 同步暖墨开关 + 相关快捷入口。
//

import SwiftUI

struct HoloAIModuleDemoSheet: View {
    let module: HoloAIModuleID
    let isMasterEnabled: Bool
    let isModuleEnabled: Bool
    let onToggle: (Bool) -> Void
    let onClose: () -> Void

    var onOpenProfile: (() -> Void)? = nil
    var onOpenMemoryGallery: (() -> Void)? = nil
    var onResetDiscoveryFeedback: (() -> Void)? = nil
    var onOpenThoughtManagement: (() -> Void)? = nil
    var onOpenCategoryMappings: (() -> Void)? = nil
    var onOpenCaptureSettings: (() -> Void)? = nil

    private var isEffectiveEnabled: Bool {
        isMasterEnabled && isModuleEnabled
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                headerRow

                demoContainer
                    .padding(.top, 14)

                toggleRow
                    .padding(.top, 16)

                footerActions
                    .padding(.top, 12)
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.top, 18)
            .padding(.bottom, 28)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.holoToolBackground)
        #else
        .holoMacSheetContainer(minWidth: 420, idealWidth: 480, minHeight: 440, idealHeight: 520)
        #endif
    }

    // MARK: - 顶部标题行

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(module.title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.holoInkDeep)
                HStack(spacing: 6) {
                    if let stamp = module.moduleStamp {
                        HoloInlineStamp(text: stamp, tone: .neutral, fontSize: 10)
                    }
                    Text("效果演示卡")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoInkSoft)
                }
            }
            Spacer(minLength: 8)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.holoInkDeep)
                    .frame(width: 30, height: 30)
                    .background(Color.holoToolSurface, in: Circle())
                    .overlay(Circle().strokeBorder(Color.holoRule, lineWidth: HoloPaperMetrics.hairline))
                    .frame(width: HoloPaperMetrics.hitTarget, height: HoloPaperMetrics.hitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .padding(.top, -7)
            .padding(.trailing, -7)
            .accessibilityLabel(Text("关闭演示卡"))
        }
    }

    // MARK: - 大号动画演示框

    private var demoContainer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HoloAIModuleDemoStage(module: module, isEffectiveEnabled: isEffectiveEnabled)

            HoloHairlineDivider()
                .padding(.top, 12)

            HStack(alignment: .top, spacing: 8) {
                HoloInlineStamp(
                    text: isEffectiveEnabled ? String(localized: "开启后") : String(localized: "关闭后"),
                    tone: isEffectiveEnabled ? .alert : .neutral,
                    fontSize: 10
                )
                .padding(.top, 2)

                Text(statusDescription)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoInkSoft)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 10)
        }
        .padding(16)
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.holoRule, lineWidth: HoloPaperMetrics.hairline)
        )
    }

    private var statusDescription: String {
        if !isMasterEnabled {
            return String(localized: "总开关已关闭，本项暂时停用；重新开启总开关后自动恢复。")
        }
        let raw = isModuleEnabled ? module.enabledEffectCopy : module.disabledEffectCopy
        // 左侧已有「开启后 / 关闭后」细线印记，去掉句首重复前缀让文案更干净
        for prefix in ["开启后：", "关闭后："] where raw.hasPrefix(prefix) {
            return String(raw.dropFirst(prefix.count))
        }
        return raw
    }

    // MARK: - 同步开关行

    private var toggleRow: some View {
        VStack(spacing: 0) {
            HoloHairlineDivider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "启用「\(module.title)」"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.holoInkDeep)
                    Text(toggleSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoInkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { isModuleEnabled },
                    set: { newValue in onToggle(newValue) }
                ))
                .labelsHidden()
                .toggleStyle(.holoPaper)
                .disabled(!isMasterEnabled)
                .accessibilityLabel(Text(String(localized: "启用「\(module.title)」")))
                .accessibilityIdentifier("settings.holoai.demo.toggle.\(module.rawValue)")
            }
            .padding(.vertical, 12)
            .opacity(isMasterEnabled ? 1 : 0.45)
            HoloHairlineDivider()
        }
    }

    private var toggleSubtitle: String {
        if !isMasterEnabled {
            return String(localized: "请先在上一页开启 HoloAI 总开关")
        }
        return isEffectiveEnabled
            ? String(localized: "当前已开启，拨动可预览关闭后的界面")
            : String(localized: "当前已关闭，拨动可预览开启后的效果")
    }

    // MARK: - 底部快捷入口

    @ViewBuilder
    private var footerActions: some View {
        switch module {
        case .memory:
            HStack(spacing: 18) {
                if let onOpenProfile {
                    Button(String(localized: "个人档案 ›"), action: onOpenProfile)
                        .buttonStyle(.holoTextLink)
                }
                if let onOpenMemoryGallery {
                    Button(String(localized: "已记住的内容 ›"), action: onOpenMemoryGallery)
                        .buttonStyle(.holoTextLink)
                }
                Spacer(minLength: 0)
            }
        case .discovery:
            if let onResetDiscoveryFeedback {
                Button(String(localized: "重置不感兴趣偏好 ›"), action: onResetDiscoveryFeedback)
                    .buttonStyle(.holoTextLink)
            }
        case .thoughts:
            if let onOpenThoughtManagement {
                Button(String(localized: "前往管理主题与标签 ›"), action: onOpenThoughtManagement)
                    .buttonStyle(.holoTextLink)
            }
        case .replay:
            HoloFootnote(text: String(localized: "周/月回放提醒统一在「设置 → 通知设置」中管理。"))
        case .finance:
            if let onOpenCategoryMappings {
                Button(String(localized: "查看 AI 分类记忆 ›"), action: onOpenCategoryMappings)
                    .buttonStyle(.holoTextLink)
            }
        case .capture:
            #if !os(macOS)
            if let onOpenCaptureSettings {
                Button(String(localized: "截图捕捉详情设置 ›"), action: onOpenCaptureSettings)
                    .buttonStyle(.holoTextLink)
            }
            #else
            EmptyView()
            #endif
        case .today, .goals:
            EmptyView()
        }
    }
}
