//
//  HoloMembershipCenterView.swift
//  Holo
//
//  会员中心（2026-12-07 统一积分制确认版，1:1 对齐原型并自适应浅色/深色模式）。
//  核心原则：只展示统一月度积分池余量、重置日期、一般性不扣分原则，以及 8 项权益对比表；
//  严禁出现任何单次动作扣分价目表。
//

import SwiftUI

struct HoloMembershipCenterView: View {
    @Environment(\.dismiss) private var dismiss
    var showsBackButton = true
    @ObservedObject private var entitlementState = HoloEntitlementState.shared
    @Environment(\.openURL) private var openURL
    @State private var isCreditsInfoPresented = false

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("yMMMd")
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(
                title: String(localized: "会员中心"),
                style: .compact,
                onBack: showsBackButton ? { dismiss() } : nil,
                topInset: 8
            )

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.lg) {
                    statusAndCreditsCard
                    benefitComparisonSection
                    footnote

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
        .sheet(isPresented: $isCreditsInfoPresented) {
            creditsPolicySheet
        }
    }

    // MARK: - 顶部统一积分状态卡

    private var statusAndCreditsCard: some View {
        let isPlus = entitlementState.isPlusActive
        let credit = entitlementState.creditQuota
        let total = max(1, credit.limit)
        let remaining = max(0, min(credit.remaining, total))
        let progressRatio = CGFloat(remaining) / CGFloat(total)

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 10) {
                HoloPlusEmblem(size: 36, tier: isPlus ? .plus : .free)
                    .opacity(isPlus ? 1 : 0.45)

                VStack(alignment: .leading, spacing: 2) {
                    Text(isPlus ? "Holo Plus" : String(localized: "免费版"))
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Color.holoToolText)

                    Text(statusSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }

                Spacer(minLength: 8)

                Text(isPlus ? String(localized: "1,000 分/月") : String(localized: "60 分/月"))
                    .font(.system(size: 12, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(isPlus ? Color.holoToolAction : Color.holoToolTextSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(
                        isPlus ? Color.holoToolAction.opacity(0.14) : Color.holoToolInset,
                        in: Capsule()
                    )
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center) {
                    Text("本月剩余积分")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)

                    Spacer()

                    Button {
                        isCreditsInfoPresented = true
                    } label: {
                        Text("说明 ?")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.holoToolBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(remaining)")
                        .font(.system(size: 22, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)

                    Text("/ \(total)")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                }

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.holoToolInset)
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                            )

                        Capsule()
                            .fill(isPlus ? Color.holoToolAction : Color.holoToolAction.opacity(0.75))
                            .frame(width: max(remaining > 0 ? 6 : 0, proxy.size.width * progressRatio))
                    }
                }
                .frame(height: 8)

                HStack {
                    Text("下月 1 日重置")
                    Spacer()
                    Text("失败与重复不扣分")
                }
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
            }

            primaryCardAction(isPlus: isPlus)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.holoToolSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isPlus ? Color.holoToolAction : Color.holoToolBorder, lineWidth: 1)
        )
    }

    private var statusSubtitle: String {
        guard entitlementState.isPlusActive else {
            return String(localized: "每月 60 积分基础额度")
        }
        if let expiresAt = entitlementState.expiresAt {
            return String(localized: "有效期至 \(Self.dateFormatter.string(from: expiresAt))")
        }
        return String(localized: "会员权益已生效")
    }

    @ViewBuilder
    private func primaryCardAction(isPlus: Bool) -> some View {
        if isPlus {
            Button {
                guard let url = URL(string: "https://apps.apple.com/account/subscriptions") else {
                    return
                }
                openURL(url)
            } label: {
                Text("管理订阅")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.holoToolBorder, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        } else {
            Button {
                // 付费墙走置顶弹层：本页可能嵌在「个人」sheet 内
                HoloPlusActionCoordinator.shared.requirePlus(context: .membershipCenter)
            } label: {
                Text("升级 Holo Plus")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.holoToolOnAction)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(Color.holoToolAction, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 8 项权益对比

    private var benefitComparisonSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("权益对比")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.holoToolText)

                Spacer()

                Text("免费版 vs Plus")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }

            HoloPlusBenefitComparisonTable(
                currentTierHighlight: entitlementState.isPlusActive ? .plus : .free
            )
        }
    }

    private var footnote: some View {
        Text("日常手动记账、待办、想法与习惯打卡永久免费，你的个人记录始终归你所有。")
            .font(.system(size: 12))
            .foregroundStyle(Color.holoToolTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 二级积分原则说明（无任何单次扣分价目表）

    private var creditsPolicySheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: HoloSpacing.md) {
                VStack(alignment: .leading, spacing: 10) {
                    #if os(macOS)
                    Text("1. 每月 1 日自动重置积分额度，AI 对话、语音与深度洞察等功能按算力消耗自动扣除。")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoToolText)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("2. 识别失败以及「一个发现」和后台记忆整理均不扣分。")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoToolText)
                        .fixedSize(horizontal: false, vertical: true)
                    #else
                    Text("1. 每月 1 日自动重置积分额度，截图捕捉、对话与深度洞察等 AI 功能按算力消耗自动扣除。")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoToolText)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("2. 识别失败、重复截图，以及「一个发现」和后台记忆整理均不扣分。")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.holoToolText)
                        .fixedSize(horizontal: false, vertical: true)
                    #endif

                    Text("积分用完后，手动记账、待办、想法与打卡依然永久免费。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.holoToolSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, lineWidth: 1)
                )

                Spacer(minLength: 0)
            }
            .padding(HoloSpacing.page)
            .background(Color.holoToolBackground.ignoresSafeArea())
            .navigationTitle("积分使用说明")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                    Button("完成") { isCreditsInfoPresented = false }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoToolAction)
                }
            }
        }
        .presentationDetents([.height(270)])
    }

    #if DEBUG
    private var developmentAcceptanceSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack {
                Text("真机验收")
                    .font(.holoBody)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.holoToolText)

                Spacer()

                Text(entitlementState.source.acceptanceDescription)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.holoToolAction)
            }

            Text("这里会切换服务端真实权益与独立验收额度。\"跟随购买\"会恢复账号的真实购买状态，不会被验收数据覆盖。")
                .font(.holoCaption)
                .foregroundStyle(Color.holoToolTextSecondary)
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
                .foregroundStyle(Color.holoToolAction)
            }

            if let message = entitlementState.lastErrorMessage {
                Text(message)
                    .font(.holoCaption)
                    .foregroundStyle(Color.holoToolWarning)
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous)
                .fill(Color.holoToolSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 1)
        )
    }

    private func acceptanceButton(
        _ title: String,
        mode: HoloAcceptanceMode
    ) -> some View {
        let isActive = mode == entitlementState.acceptanceMode
        return Button(title) {
            Task {
                await HoloSubscriptionService.shared.setDebugAcceptanceMode(mode)
            }
        }
        .font(.holoCaption)
        .fontWeight(.semibold)
        .foregroundStyle(isActive ? Color.holoToolOnAction : Color.holoToolAction)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                .fill(isActive ? Color.holoToolAction : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                .strokeBorder(Color.holoToolAction.opacity(0.55), lineWidth: 1)
        )
        .disabled(entitlementState.isRefreshing)
    }
    #endif
}
