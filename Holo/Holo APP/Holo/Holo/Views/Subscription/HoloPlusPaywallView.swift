//
//  HoloPlusPaywallView.swift
//  Holo
//
//  Holo Plus 统一付费墙（2026-12-07 统一积分制确认版，1:1 对齐原型并自适应浅色/深色模式）。
//
//  结构与原则：
//  - 顶部单行栏（徽章 + Holo Plus + 关闭）→ Hero 徽章+标题 → 7 天试用时间轴（年订且具备资格）或灵活订阅说明卡
//  - 2 条克制摘要行 + 「查看全部 9 项权益对比」入口 + 永久免费承诺 + App Store 3.1.2 披露
//  - 吸底决策区：年/月并排双卡（年订默认选中 + 省 X% 徽章）+ 主购买按钮 + 续订副文 + 恢复/条款链接
//  - 严禁出现单次动作积分价目表（1/2/3/40）
//  - 价格与试用资格一律实时取自 StoreKit 商品，无障碍大字体自动取消吸底防死锁
//

import StoreKit
import SwiftUI

struct HoloPlusPaywallView: View {
    let context: HoloPlusGateContext

    @ObservedObject private var entitlementState = HoloEntitlementState.shared
    @ObservedObject private var subscriptionService = HoloSubscriptionService.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedProductId: String?
    @State private var isComparisonPresented = false
    /// 各商品的免费试用资格（introductory offer），key 为 productId
    @State private var trialEligibility: [String: Bool] = [:]

    private var presentation: HoloPlusPaywallPresentation {
        HoloPlusPaywallPresentation.make(for: context)
    }

    var body: some View {
        NavigationStack {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    ScrollView {
                        VStack(alignment: .leading, spacing: HoloSpacing.lg) {
                            scrollableContent
                            HoloHairlineDivider()
                            decisionDockContent
                        }
                        .padding(.horizontal, HoloSpacing.page)
                        .padding(.top, HoloSpacing.sm)
                        .padding(.bottom, HoloSpacing.xl)
                    }
                } else {
                    VStack(spacing: 0) {
                        ScrollView(showsIndicators: false) {
                            scrollableContent
                                .padding(.horizontal, HoloSpacing.page)
                                .padding(.top, HoloSpacing.xs)
                                .padding(.bottom, HoloSpacing.lg)
                        }

                        decisionDock
                    }
                }
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.topBarLeading) {
                    HStack(spacing: 8) {
                        HoloPlusEmblem(size: 22, tier: .plus)
                        Text("Holo Plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.holoToolAction)
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                    Button("关闭") {
                        HoloPlusActionCoordinator.shared.dismissPaywall()
                        dismiss()
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(Color.holoToolTextSecondary)
                }
            }
            .onAppear {
                HoloProductAnalytics.shared.track(.paywallViewed, ["context": String(describing: context)])
            }
            .task {
                await subscriptionService.loadProducts()
                if selectedProductId == nil {
                    selectedProductId = yearlyProduct?.id
                        ?? subscriptionService.products.first?.id
                }
                await refreshTrialEligibility()
            }
            .sheet(isPresented: $isComparisonPresented) {
                HoloPlusComparisonView()
            }
        }
    }

    // MARK: - 上半区：Hero + 7 天信任时间轴 / 灵活订阅卡 + 2 条精简卖点

    private var scrollableContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            heroSection
                .padding(.bottom, 12)

            if showsTrialTimelineCard {
                trialTimelineCard
                    .padding(.bottom, 12)
            } else {
                flexiblePlanCard
                    .padding(.bottom, 12)
            }

            HoloHairlineDivider()

            benefitList

            comparisonEntry
                .padding(.top, 4)

            Text("日常手动记账、待办、想法与习惯打卡永久免费，你的个人记录始终归你所有。")
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

            subscriptionDisclosure
                .padding(.top, 8)
        }
    }

    private var heroHeadline: String {
        if context == .membershipCenter {
            return showsTrialTimelineCard
                ? String(localized: "7 天免费试用 Holo Plus")
                : String(localized: "解锁 Holo Plus 全部功能")
        }
        return presentation.headline
    }

    private var heroSection: some View {
        HStack(alignment: .center, spacing: 12) {
            HoloPlusEmblem(size: 46, tier: .plus)

            VStack(alignment: .leading, spacing: 3) {
                Text(heroHeadline)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)

                Text(presentation.subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var selectedIsYearly: Bool {
        if let selected = selectedProduct {
            return selected.id == HoloSubscriptionProduct.plusYearly.rawValue
        }
        if showsSamplePlans {
            return (selectedProductId ?? "sample.yearly") == "sample.yearly"
        }
        return yearlyProduct != nil
    }

    private var showsTrialTimelineCard: Bool {
        if let selected = selectedProduct {
            return selected.id == HoloSubscriptionProduct.plusYearly.rawValue
                && isTrialEligible(selected)
        }
        if showsSamplePlans {
            return (selectedProductId ?? "sample.yearly") == "sample.yearly"
        }
        return false
    }

    private var yearlyPriceRenewalDescription: String {
        if let yearly = yearlyProduct {
            return String(localized: "若未取消，将按 \(yearly.displayPrice)/年 自动续订")
        }
        return String(localized: "若未取消，将按方案价格自动续订")
    }

    private var trialTimelineCard: some View {
        let nodes: [(day: String, title: String, detail: String, active: Bool)] = [
            (
                String(localized: "今天"),
                String(localized: "解锁全部权益"),
                String(localized: "获得每月 1,000 积分与进阶功能，今日不扣费"),
                true
            ),
            (
                String(localized: "第 5 天"),
                String(localized: "到期前提醒"),
                String(localized: "续费前会收到通知，随时可在系统设置取消"),
                false
            ),
            (
                String(localized: "第 7 天"),
                String(localized: "开始订阅"),
                yearlyPriceRenewalDescription,
                false
            ),
        ]

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(nodes.enumerated()), id: \.offset) { index, node in
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 0) {
                        Circle()
                            .fill(node.active ? Color.holoToolAction : Color.holoToolSurface)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        node.active ? Color.holoToolAction : Color.holoToolTextSecondary.opacity(0.45),
                                        lineWidth: 2
                                    )
                            )
                            .frame(width: 13, height: 13)
                            .padding(.top, 3)

                        if index < nodes.count - 1 {
                            Rectangle()
                                .fill(
                                    index == 0
                                        ? AnyShapeStyle(
                                            LinearGradient(
                                                colors: [Color.holoToolAction, Color.holoToolBorder],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                        )
                                        : AnyShapeStyle(Color.holoToolBorder)
                                )
                                .frame(width: 2)
                                .frame(maxHeight: .infinity)
                                .padding(.top, 3)
                        }
                    }
                    .frame(width: 16)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(node.day)
                                .font(.system(size: 12, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(node.active ? Color.holoToolAction : Color.holoToolTextSecondary)

                            Text(node.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.holoToolText)
                        }

                        Text(node.detail)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.bottom, index < nodes.count - 1 ? 10 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.holoToolSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 1)
        )
    }

    private var flexiblePlanCard: some View {
        let yearlyHasTrial = yearlyProduct.map(isTrialEligible) ?? showsSamplePlans

        return VStack(alignment: .leading, spacing: 6) {
            Text(selectedIsYearly ? String(localized: "年订阅开通即享全部权益") : String(localized: "按月灵活订阅，随时可取消"))
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Color.holoToolText)

            Text(
                yearlyHasTrial && !selectedIsYearly
                    ? String(localized: "开通即享每月 1,000 AI 积分、5 分钟长语音，以及财务与习惯全部进阶功能。如需免费试用 7 天，可切换左侧年订阅方案。")
                    : String(localized: "开通即享每月 1,000 AI 积分、5 分钟长语音，以及财务与习惯全部进阶功能，随时可在系统设置取消。")
            )
            .font(.system(size: 13))
            .foregroundStyle(Color.holoToolTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 15)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.holoToolSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 1)
        )
    }

    private var benefitList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(presentation.items) { item in
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.holoToolText)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(item.detail)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let badge = item.badge {
                        Text(badge)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.holoToolAction)
                    }
                }
                .padding(.vertical, 8)

                HoloHairlineDivider()
            }
        }
    }

    private var comparisonEntry: some View {
        Button {
            isComparisonPresented = true
        } label: {
            HStack {
                Text("查看全部 \(HoloPlusBenefits.all.count) 项权益对比")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Image(systemName: "chevron.right")
                    .holoIconSize(.xs, weight: .semibold)
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .frame(minHeight: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 完整自动续费披露（App Store 3.1.2 必备，放在滚动区末尾不占吸底高度）
    private var subscriptionDisclosure: some View {
        Text("订阅会自动续费，除非在当前订阅期结束前至少 24 小时关闭自动续订。续订将在到期前 24 小时内按对应方案扣款。可在「系统设置 › Apple ID › 订阅」中管理或取消。")
            .font(.system(size: 11.5))
            .foregroundStyle(Color.holoToolTextSecondary.opacity(0.8))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 吸底决策区

    private var decisionDock: some View {
        VStack(spacing: 0) {
            HoloHairlineDivider()
            decisionDockContent
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 10)
        }
        .background(Color.holoToolBackground)
    }

    private var decisionDockContent: some View {
        VStack(spacing: 8) {
            planSection
            purchaseSection
            legalRow
        }
    }

    // MARK: - 方案选择（左右并排双卡）

    private var yearlyProduct: Product? {
        subscriptionService.products.first {
            $0.id == HoloSubscriptionProduct.plusYearly.rawValue
        }
    }

    private var monthlyProduct: Product? {
        subscriptionService.products.first {
            $0.id == HoloSubscriptionProduct.plusMonthly.rawValue
        }
    }

    private var orderedProducts: [Product] {
        // 年订阅固定放左侧推荐位，月订阅放右侧
        var list: [Product] = []
        if let yearly = yearlyProduct { list.append(yearly) }
        if let monthly = monthlyProduct { list.append(monthly) }
        for product in subscriptionService.products where !list.contains(where: { $0.id == product.id }) {
            list.append(product)
        }
        return list
    }

    private var selectedProduct: Product? {
        subscriptionService.products.first { $0.id == selectedProductId }
    }

    /// 年订相对月订的省钱百分比（由真实商品价格推导，算不出则不展示）
    private var savingsPercent: Int? {
        guard let yearly = yearlyProduct,
              let monthly = monthlyProduct,
              monthly.price > 0,
              yearly.price > 0 else { return nil }

        let ratio = 1 - (yearly.price / 12) / monthly.price
        let percent = Int(NSDecimalNumber(decimal: ratio * 100).doubleValue.rounded())
        return percent > 0 ? percent : nil
    }

    @ViewBuilder
    private var planSection: some View {
        if subscriptionService.isLoadingProducts {
            HStack(spacing: 8) {
                ProgressView()
                Text("正在获取订阅方案…")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 82)
        } else if !orderedProducts.isEmpty {
            HStack(spacing: 10) {
                ForEach(orderedProducts, id: \.id) { product in
                    planCard(planData(from: product), isSelected: product.id == selectedProductId)
                }
            }
        } else if showsSamplePlans {
            HStack(spacing: 10) {
                ForEach(samplePlans, id: \.id) { plan in
                    let isSelected = (selectedProductId ?? samplePlans[0].id) == plan.id
                    planCard(plan, isSelected: isSelected)
                }
            }
        } else {
            VStack(spacing: 8) {
                Text("暂时无法获取订阅方案")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)

                Text("请检查网络连接后重试，或直接恢复已有订阅")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .multilineTextAlignment(.center)

                Button("重新加载") {
                    Task { await subscriptionService.loadProducts() }
                }
                .buttonStyle(.holoSecondary)
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
    }

    // MARK: - 方案卡数据

    private struct PlanCardData {
        let id: String
        let name: String
        let priceText: String
        let periodText: String
        let metaText: String
        let savingsBadgeText: String?
    }

    /// 仅 DEBUG 构建可通过启动环境变量开启，Release 恒为 false
    private var showsSamplePlans: Bool {
        #if DEBUG
        subscriptionService.products.isEmpty
            && ProcessInfo.processInfo.environment["HOLO_DEBUG_SAMPLE_PLANS"] == "1"
        #else
        false
        #endif
    }

    private var samplePlans: [PlanCardData] {
        [
            PlanCardData(
                id: "sample.yearly",
                name: String(localized: "年订阅"),
                priceText: "¥98",
                periodText: String(localized: "/年"),
                metaText: String(localized: "折合 ¥8.2/月"),
                savingsBadgeText: String(localized: "省 32%")
            ),
            PlanCardData(
                id: "sample.monthly",
                name: String(localized: "月订阅"),
                priceText: "¥12",
                periodText: String(localized: "/月"),
                metaText: String(localized: "按月灵活续订"),
                savingsBadgeText: nil
            ),
        ]
    }

    private func planData(from product: Product) -> PlanCardData {
        let isYearly = product.id == HoloSubscriptionProduct.plusYearly.rawValue
        let monthlyEquivalent = (product.price / 12).formatted(product.priceFormatStyle)

        return PlanCardData(
            id: product.id,
            name: isYearly ? String(localized: "年订阅") : String(localized: "月订阅"),
            priceText: product.displayPrice,
            periodText: isYearly ? String(localized: "/年") : String(localized: "/月"),
            metaText: isYearly
                ? String(localized: "折合 \(monthlyEquivalent)/月")
                : String(localized: "按月灵活续订"),
            savingsBadgeText: isYearly ? savingsPercent.map { String(localized: "省 \($0)%") } : nil
        )
    }

    private func planCard(_ plan: PlanCardData, isSelected: Bool) -> some View {
        Button {
            withAnimation(HoloAnimation.snappy) { selectedProductId = plan.id }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(plan.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    if let savings = plan.savingsBadgeText {
                        Text(savings)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.holoToolOnAction)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 1.5)
                            .background(Color.holoToolAction, in: Capsule())
                            .lineLimit(1)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(plan.priceText)
                        .font(.system(size: 20, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    Text(plan.periodText)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                }

                Text(plan.metaText)
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.holoToolAction : Color.holoToolTextSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.holoToolAction.opacity(0.1) : Color.holoToolSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.holoToolAction : Color.holoToolBorder,
                        lineWidth: 1.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(subscriptionService.isPurchasing || subscriptionService.isRestoring)
        .accessibilityLabel("\(plan.name) \(plan.priceText)\(plan.periodText)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 购买行动区

    @ViewBuilder
    private var purchaseSection: some View {
        if let product = selectedProduct {
            purchaseButton(
                title: ctaTitle(for: product),
                subline: ctaSubline(for: product),
                showsProgress: subscriptionService.isPurchasing
            ) {
                Task {
                    HoloProductAnalytics.shared.track(
                        .paywallPurchaseTapped,
                        ["context": String(describing: context), "plan": product.id]
                    )
                    await subscriptionService.purchase(product)
                }
            }

            if let message = entitlementState.lastErrorMessage {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .multilineTextAlignment(.center)
            }
        } else if showsSamplePlans {
            let isYearly = (selectedProductId ?? "sample.yearly") == "sample.yearly"
            purchaseButton(
                title: isYearly
                    ? String(localized: "开启 7 天免费试用")
                    : String(localized: "立即开通（¥12/月）"),
                subline: isYearly
                    ? String(localized: "7 天后 ¥98/年，随时可取消")
                    : String(localized: "按月自动续费，随时可取消")
            ) {}
        }
    }

    private func purchaseButton(
        title: String,
        subline: String,
        showsProgress: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 6) {
            Button(action: action) {
                HStack(spacing: HoloSpacing.sm) {
                    if showsProgress {
                        ProgressView()
                            .tint(Color.holoToolOnAction)
                    }
                    Text(title)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Color.holoToolOnAction)
                }
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.holoToolAction, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(subscriptionService.isPurchasing || subscriptionService.isRestoring)

            Text(subline)
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func ctaTitle(for product: Product) -> String {
        if isTrialEligible(product), let offer = product.subscription?.introductoryOffer {
            let trialLabel = trialDurationLabel(offer.period)
            return String(localized: "开启 \(trialLabel)免费试用")
        }
        return String(localized: "立即开通（\(product.displayPrice)\(billingPeriodLabel(for: product))）")
    }

    private func ctaSubline(for product: Product) -> String {
        if isTrialEligible(product) {
            return String(localized: "试用结束后 \(product.displayPrice)\(billingPeriodLabel(for: product))，随时可取消")
        }
        return String(localized: "自动续费，可随时在系统设置取消")
    }

    private func isTrialEligible(_ product: Product) -> Bool {
        product.subscription?.introductoryOffer != nil
            && trialEligibility[product.id] == true
    }

    private func trialDurationLabel(_ period: Product.SubscriptionPeriod) -> String {
        switch period.unit {
        case .day:
            return String(localized: "\(period.value) 天")
        case .week:
            return period.value == 1
                ? String(localized: "7 天")
                : String(localized: "\(period.value) 周")
        case .month:
            return String(localized: "\(period.value) 个月")
        case .year:
            return String(localized: "\(period.value) 年")
        @unknown default:
            return String(localized: "\(period.value) 天")
        }
    }

    /// 订阅周期标签（App Store 3.1.2：账单金额旁需清晰标注周期）
    private func billingPeriodLabel(for product: Product) -> String {
        switch product.id {
        case HoloSubscriptionProduct.plusYearly.rawValue: return String(localized: "/年")
        case HoloSubscriptionProduct.plusMonthly.rawValue: return String(localized: "/月")
        default: return ""
        }
    }

    private func refreshTrialEligibility() async {
        for product in subscriptionService.products {
            guard let subscription = product.subscription else { continue }
            trialEligibility[product.id] = await subscription.isEligibleForIntroOffer
        }
    }

    // MARK: - 底部轻链接（恢复购买 + 合规链接）

    private var legalRow: some View {
        HStack(spacing: 10) {
            Button {
                Task { await subscriptionService.restorePurchases() }
            } label: {
                if subscriptionService.isRestoring {
                    ProgressView()
                        .scaleEffect(0.7)
                } else {
                    Text("恢复购买")
                }
            }
            .disabled(subscriptionService.isPurchasing || subscriptionService.isRestoring)

            Text("｜")

            Button("隐私政策") {
                guard let url = URL(string: "https://www.holoapp.cn/privacy") else { return }
                openURL(url)
            }

            Text("｜")

            Button("订阅条款") {
                guard let url = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/") else { return }
                openURL(url)
            }

            Text("｜")

            Button("管理订阅") {
                guard let url = URL(string: "https://apps.apple.com/account/subscriptions") else { return }
                openURL(url)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Color.holoToolTextSecondary)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 场景化文案与统一 2 条核心卖点

struct HoloPlusPaywallBenefitItem: Identifiable {
    enum BenefitAxis: Hashable {
        case credits
        case voiceAndAI
        case discovery
        case finance
        case widgetsAndHabits
    }

    let id: String
    let axis: BenefitAxis
    let title: String
    let detail: String
    let badge: String?
    let isFeatured: Bool
}

struct HoloPlusPaywallPresentation {
    let kicker: String
    let headline: String
    let subtitle: String
    let items: [HoloPlusPaywallBenefitItem]

    private static let defaultCreditsItem = HoloPlusPaywallBenefitItem(
        id: "core.credits",
        axis: .credits,
        title: String(localized: "每月 1,000 AI 积分"),
        detail: {
            #if os(macOS)
            return String(localized: "对话、5 分钟语音与深度洞察通用")
            #else
            return String(localized: "截图、对话、5 分钟语音与深度洞察通用")
            #endif
        }(),
        badge: String(localized: "16 倍额度"),
        isFeatured: true
    )

    private static let defaultToolsItem = HoloPlusPaywallBenefitItem(
        id: "core.tools",
        axis: .widgetsAndHabits,
        title: String(localized: "主动发现与进阶工具"),
        detail: String(localized: "批量导入账单文件、每周 5 件发现与预算工具"),
        badge: String(localized: "全部解锁"),
        isFeatured: false
    )

    static func make(for context: HoloPlusGateContext) -> HoloPlusPaywallPresentation {
        if context == .membershipCenter {
            return HoloPlusPaywallPresentation(
                kicker: "HOLO PLUS",
                headline: context.title,
                subtitle: String(localized: "每月 1,000 AI 积分，覆盖全套进阶功能"),
                items: [defaultCreditsItem, defaultToolsItem]
            )
        }

        let (kicker, subtitle, featured) = featuredSpec(for: context)
        let trailing: HoloPlusPaywallBenefitItem = featured.axis == .credits
            ? defaultToolsItem
            : defaultCreditsItem
        return HoloPlusPaywallPresentation(
            kicker: kicker,
            headline: context.title,
            subtitle: subtitle,
            items: [featured, trailing]
        )
    }

    private static func featuredSpec(
        for context: HoloPlusGateContext
    ) -> (kicker: String, subtitle: String, featured: HoloPlusPaywallBenefitItem) {
        let unlockTag = String(localized: "全部解锁")
        let expandedTag = String(localized: "16 倍额度")

        switch context {
        case .membershipCenter:
            return ("HOLO PLUS", "", defaultCreditsItem)

        case .screenshotCapture:
            return (
                String(localized: "AI 积分不足"),
                {
                    #if os(macOS)
                    return String(localized: "升级 Holo Plus，每月享 1,000 积分，继续使用全部 AI 功能。")
                    #else
                    return String(localized: "升级 Holo Plus，每月享 1,000 积分，继续使用截图整理与全部 AI 功能。")
                    #endif
                }(),
                HoloPlusPaywallBenefitItem(
                    id: "feat.screenshotCapture",
                    axis: .credits,
                    title: String(localized: "每月 1,000 AI 积分"),
                    detail: {
                        #if os(macOS)
                        return String(localized: "对话、语音转写与深度洞察共享月度积分，下月 1 日自动重置")
                        #else
                        return String(localized: "截图识图、快速记账与深度洞察共享月度积分，下月 1 日自动重置")
                        #endif
                    }(),
                    badge: expandedTag,
                    isFeatured: true
                )
            )

        case .deepAnalysis:
            return (
                String(localized: "AI 积分不足"),
                String(localized: "升级 Holo Plus，每月享 1,000 积分，随时开启跨模块深度洞察。"),
                HoloPlusPaywallBenefitItem(
                    id: "feat.deepAnalysis",
                    axis: .credits,
                    title: String(localized: "每月 1,000 AI 积分"),
                    detail: String(localized: "支持跨模块消费与习惯深度归因，记忆跨度解锁全部历史记录"),
                    badge: expandedTag,
                    isFeatured: true
                )
            )

        case .holoAI, .naturalLanguageFinance, .naturalLanguageTask, .taskSplit, .asrQuota, .lifePlan, .memoryGallery:
            return (
                String(localized: "AI 积分不足"),
                String(localized: "升级 Holo Plus，每月享 1,000 AI 积分，对话、语音、计划与识图畅快使用。"),
                HoloPlusPaywallBenefitItem(
                    id: "feat.credits",
                    axis: .credits,
                    title: String(localized: "每月 1,000 AI 积分"),
                    detail: String(localized: "对话、生活计划、任务拆解、记忆洞察与 5 分钟长语音统一通用"),
                    badge: expandedTag,
                    isFeatured: true
                )
            )

        case .asrDuration:
            return (
                String(localized: "单条语音已达 60 秒上限"),
                String(localized: "升级 Holo Plus，单条语音最长支持 5 分钟，并享有每月 1,000 AI 积分。"),
                HoloPlusPaywallBenefitItem(
                    id: "feat.asrDuration",
                    axis: .voiceAndAI,
                    title: String(localized: "单条语音时长延长至 5 分钟"),
                    detail: String(localized: "适合睡前复盘与长段口述整理，不再每分钟打断"),
                    badge: unlockTag,
                    isFeatured: true
                )
            )

        case .discoveryInsightWeekly:
            return (
                String(localized: "每周主动发现已送达"),
                String(localized: "升级 Holo Plus，每周最多可接收 5 件主动发现，随时留意生活里的细微变化。"),
                HoloPlusPaywallBenefitItem(
                    id: "feat.discovery",
                    axis: .discovery,
                    title: String(localized: "每周最多 5 件「一个发现」"),
                    detail: String(localized: "后台主动分析不扣个人积分，且不额外消耗月度额度"),
                    badge: unlockTag,
                    isFeatured: true
                )
            )

        case .billImportAI:
            return (
                String(localized: "账单智能导入"),
                String(localized: "升级 Holo Plus，批量导入微信、支付宝与银行账单文件并自动归类，同步解锁全套财务进阶工具。"),
                HoloPlusPaywallBenefitItem(
                    id: "feat.billImport",
                    axis: .finance,
                    title: String(localized: "账单智能导入与财务进阶"),
                    detail: String(localized: "批量导入账单文件并自动匹配分类，同步解锁分类预算与自定义周期"),
                    badge: unlockTag,
                    isFeatured: true
                )
            )

        // 分期免费版有限开放（3 个、一次一个），不再并入「财务进阶工具全解锁」那一段
        case .financeInstallment:
            return (
                String(localized: "账单分期"),
                String(localized: "免费版可建 3 个分期、一次进行一个；升级 Holo Plus 分期个数不限、可同时进行。"),
                HoloPlusPaywallBenefitItem(
                    id: "feat.installment",
                    axis: .finance,
                    title: String(localized: "分期个数不限、可同时进行"),
                    detail: String(localized: "已有的分期随时可以查看和修改"),
                    badge: String(localized: "不限个数"),
                    isFeatured: true
                )
            )

        case .budget, .billingCycle, .creditCardReminder, .subscriptionReminder:
            return (
                String(localized: "财务进阶工具"),
                String(localized: "日常手动记账与账户总预算永久免费；升级 Holo Plus 解锁全套财务进阶管理。"),
                HoloPlusPaywallBenefitItem(
                    id: "feat.finance",
                    axis: .finance,
                    title: String(localized: "财务进阶工具全解锁"),
                    detail: String(localized: "含分类预算、超支结转、自定义周期及不限张数信用卡与订阅提醒"),
                    badge: unlockTag,
                    isFeatured: true
                )
            )

        case .desktopWidget:
            return (
                String(localized: "桌面小组件"),
                String(localized: "升级 Holo Plus，解锁全部 4 类桌面小组件，记录与回看抬手即达。"),
                HoloPlusPaywallBenefitItem(
                    id: "feat.widget",
                    axis: .widgetsAndHabits,
                    title: String(localized: "解锁 4 类桌面小组件"),
                    detail: String(localized: "含语音启动、快捷控制台、财务概览与随机漫步历史想法"),
                    badge: unlockTag,
                    isFeatured: true
                )
            )

        case .habitPause, .habitRetroactiveCheckIn:
            return (
                String(localized: "习惯连胜保护"),
                String(localized: "日常打卡永久免费；升级 Holo Plus 解锁习惯暂停与无限次补签。"),
                HoloPlusPaywallBenefitItem(
                    id: "feat.habit",
                    axis: .widgetsAndHabits,
                    title: String(localized: "习惯暂停与无限次补签"),
                    detail: String(localized: "生病或出行时可安心暂停，漏打随时补签不断连"),
                    badge: unlockTag,
                    isFeatured: true
                )
            )
        }
    }
}
