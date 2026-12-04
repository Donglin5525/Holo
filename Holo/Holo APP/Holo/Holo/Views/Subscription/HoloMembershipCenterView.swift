//
//  HoloMembershipCenterView.swift
//  Holo
//
//  会员状态、权益对比、额度与升级入口。
//  配色统一到品牌橙系（HoloPlusTheme）。
//

import SwiftUI

struct HoloMembershipCenterView: View {
    @Environment(\.dismiss) private var dismiss
    var showsBackButton = true
    @ObservedObject private var entitlementState = HoloEntitlementState.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("yMMMd")
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(
                title: "Holo Plus",
                style: .compact,
                onBack: showsBackButton ? { dismiss() } : nil,
                topInset: 8
            )

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.lg) {
                    statusCard
                    primaryAction
                    benefitComparisonSection
                    footnote

                    quotaSection

                    #if DEBUG
                    developmentAcceptanceSection
                    #endif
                }
                .padding(HoloSpacing.page)
                .holoContentColumn(paintsBackground: false)
            }
            .clipped()
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .swipeBackToDismiss(isEnabled: showsBackButton, ignoreNavigationStack: true) { dismiss() }
        .task {
            await HoloSubscriptionService.shared.refreshStatus()
        }
        .onChange(of: entitlementState.isPlusActive) { _, isPlusActive in
            if isPlusActive {
                HoloPlusActionCoordinator.shared.dismissPaywall()
            }
        }
    }

    // MARK: - 状态卡

    private var statusCard: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous)
                .fill(HoloPlusTheme.darkGradient)

            Circle()
                .fill(HoloPlusTheme.glowColor)
                .frame(width: 140, height: 140)
                .blur(radius: 32)
                .offset(x: 42, y: -56)

            VStack(alignment: .leading, spacing: HoloSpacing.md) {
                HStack(alignment: .top, spacing: HoloSpacing.md) {
                    HoloPlusEmblem(size: 72, tier: entitlementState.isPlusActive ? .plus : .free)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: HoloSpacing.xs) {
                            Text(entitlementState.isPlusActive ? "Holo Plus" : String(localized: "免费版"))
                                .holoText(.sectionTitle)
                                .foregroundColor(HoloPlusTheme.accentText)

                            if entitlementState.isPlusActive {
                                Text("PLUS")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(HoloPlusTheme.badgeText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(HoloPlusTheme.badgeBg)
                                    .clipShape(Capsule())
                            }
                        }

                        Text(
                            entitlementState.isPlusActive
                                ? String(localized: "会员权益已生效")
                                : String(localized: "升级解锁 2 倍 AI 额度与全部小组件")
                        )
                        .holoText(.supporting)
                        .foregroundColor(HoloPlusTheme.subtleText)

                        if entitlementState.isPlusActive, let expiresAt = entitlementState.expiresAt {
                            Text("到期/续费日期：\(Self.dateFormatter.string(from: expiresAt))")
                                .holoText(.metadata)
                                .foregroundColor(HoloPlusTheme.subtleText)
                        }
                    }

                    Spacer(minLength: 0)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: HoloSpacing.sm) {
                    membershipMetric("HoloAI", entitlementState.isPlusActive ? String(localized: "30/天") : String(localized: "15/天"))
                    membershipMetric(String(localized: "深度洞察"), entitlementState.isPlusActive ? String(localized: "10/天") : String(localized: "1/天"))
                    membershipMetric(String(localized: "语音识别"), entitlementState.isPlusActive ? String(localized: "50/天") : String(localized: "20/天"))
                    membershipMetric(String(localized: "任务"), entitlementState.isPlusActive ? String(localized: "50/天") : String(localized: "20/天"))
                }
            }
            .padding(HoloSpacing.lg)
        }
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous)
                .stroke(HoloPlusTheme.strokeColor, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
        .shadow(color: Color.black.opacity(0.08), radius: 12, x: 0, y: 6)
    }

    private func membershipMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .holoText(.metadata)
                .foregroundColor(HoloPlusTheme.subtleText)

            Text(value)
                .holoText(.body)
                .fontWeight(.semibold)
                .foregroundColor(HoloPlusTheme.accentText)
        }
        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
        .padding(.horizontal, HoloSpacing.md)
        .padding(.vertical, HoloSpacing.sm)
        .background(Color.holoPrimary.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
    }

    // MARK: - 权益对比

    private var benefitComparisonSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            Text("完整权益对比")
                .font(.holoBody)
                .fontWeight(.semibold)
                .foregroundColor(.holoTextPrimary)

            HoloPlusBenefitComparisonTable(
                currentTierHighlight: entitlementState.isPlusActive ? .plus : .free
            )
        }
    }

    // MARK: - 当前额度

    @ViewBuilder
    private var quotaSection: some View {
        if !entitlementState.quotas.isEmpty {
            VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                Text("当前使用情况")
                    .font(.holoBody)
                    .fontWeight(.semibold)
                    .foregroundColor(.holoTextPrimary)

                ForEach(entitlementState.quotas.keys.sorted(), id: \.self) { key in
                    if let quota = entitlementState.quotas[key] {
                        HStack {
                            Text(displayName(for: key))
                                .font(.holoCaption)
                                .foregroundColor(.holoTextSecondary)

                            Spacer()

                            Text("已用 \(quota.used) · 剩余 \(quota.remaining)")
                                .font(.holoCaption)
                                .foregroundColor(.holoTextPrimary)
                        }
                        .frame(minHeight: 28)
                    }
                }
            }
            .padding()
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
        }
    }

    private var footnote: some View {
        Text("日常记账、待办、想法与习惯打卡永久免费，你的个人记录始终归你所有。")
            .font(.system(size: 12))
            .foregroundColor(.holoTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 主操作按钮

    private var primaryAction: some View {
        Button {
            if entitlementState.isPlusActive {
                guard let url = URL(string: "https://apps.apple.com/account/subscriptions") else {
                    return
                }
                openURL(url)
            } else {
                // 付费墙走置顶弹层：本页开在「个人」sheet 里，挂根视图的 fullScreenCover
                // 会被挡住（曾表现为按钮点击无响应），置顶呈现不受影响
                HoloPlusActionCoordinator.shared.requirePlus(context: .membershipCenter)
            }
        } label: {
            Text(entitlementState.isPlusActive ? String(localized: "管理会员") : String(localized: "升级 Holo Plus"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(
                    // 未订阅时用渐变强调「这是主行动」；已订阅的管理操作保持扁平
                    entitlementState.isPlusActive
                        ? AnyShapeStyle(Color.holoPrimary)
                        : AnyShapeStyle(HoloPlusTheme.ctaGradient)
                )
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(
                    color: entitlementState.isPlusActive
                        ? Color.clear
                        : Color.holoPrimary.opacity(0.32),
                    radius: 14, x: 0, y: 8
                )
        }
    }

    private func displayName(for key: String) -> String {
        switch key {
        case "chat": return "HoloAI"
        case "deepAnalysis": return String(localized: "深度洞察")
        case "naturalLanguageFinance": return String(localized: "智能记账")
        case "naturalLanguageTask": return String(localized: "智能任务")
        case "asr": return String(localized: "语音识别")
        case "memoryInsight": return String(localized: "记忆洞察")
        case "lifePlan": return String(localized: "每周计划")
        case "taskSplit": return String(localized: "AI 任务拆解")
        default: return key
        }
    }

    #if DEBUG
    private var developmentAcceptanceSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack {
                Text("真机验收")
                    .font(.holoBody)
                    .fontWeight(.semibold)
                    .foregroundColor(.holoTextPrimary)

                Spacer()

                Text(entitlementState.source.acceptanceDescription)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.holoPrimary)
            }

            Text("这里会切换服务端真实权益与独立验收额度。\"跟随购买\"会恢复账号的真实购买状态，不会被验收数据覆盖。")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: HoloSpacing.sm) {
                acceptanceButton(String(localized: "免费"), mode: .free)
                acceptanceButton("Plus", mode: .plus)
                acceptanceButton(String(localized: "跟随购买"), mode: .followPurchase)
            }

            if entitlementState.source == .acceptance {
                Button("重置当前验收额度") {
                    Task {
                        await HoloSubscriptionService.shared.resetDebugAcceptanceQuotas()
                    }
                }
                .font(.holoCaption)
                .foregroundColor(.holoPrimary)
            }

            if let message = entitlementState.lastErrorMessage {
                Text(message)
                    .font(.holoCaption)
                    .foregroundColor(.orange)
            }
        }
        .padding()
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
    }

    private func acceptanceButton(
        _ title: String,
        mode: HoloAcceptanceMode
    ) -> some View {
        Button(title) {
            Task {
                await HoloSubscriptionService.shared.setDebugAcceptanceMode(mode)
            }
        }
        .font(.holoCaption)
        .fontWeight(.semibold)
        .foregroundColor(mode == entitlementState.acceptanceMode ? .white : .holoPrimary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(mode == entitlementState.acceptanceMode ? Color.holoPrimary : Color.clear)
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                .stroke(Color.holoPrimary.opacity(0.55), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous))
        .disabled(entitlementState.isRefreshing)
    }
    #endif
}
