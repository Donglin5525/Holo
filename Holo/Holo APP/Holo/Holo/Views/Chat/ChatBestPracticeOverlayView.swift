//
//  ChatBestPracticeOverlayView.swift
//  Holo
//
//  HoloAI 首次进入三步最佳实践引导蒙版（方案 A，原型即契约 1:1 落实）
//  - 第 1 步：模拟微信支付成功截图 → Holo 真实待确认财务纸笺
//  - 第 2 步：一段复杂生活碎碎念 → 一次拆解 4 条跨模块记录（财务/习惯/待办/想法）
//  - 第 3 步：1:1 还原 Holo 王牌「深度分析」卡片
//

import SwiftUI

// MARK: - 首次引导持久化与触发口径

enum ChatBestPracticeGuideSettings {
    private static let seenKey = "holo.ai.bestPracticeGuideSeen.v1"

    static var hasSeen: Bool {
        UserDefaults.standard.bool(forKey: seenKey)
    }

    static func markSeen() {
        UserDefaults.standard.set(true, forKey: seenKey)
    }

    /// 自动化验收启动参数（不进用户界面，仅用于同源冒烟测试）
    static var isForcedByLaunchArgument: Bool {
        ProcessInfo.processInfo.arguments.contains("--show-holoai-guide")
    }

    /// 仅在已授权、进入空会话且从未看过引导时自动弹出一次，绝不打扰老用户。
    static func shouldAutoPresent(
        isConsentGranted: Bool,
        isTrulyEmptyConversation: Bool
    ) -> Bool {
        if isForcedByLaunchArgument { return true }
        guard isConsentGranted, isTrulyEmptyConversation else { return false }
        return !hasSeen
    }
}

// MARK: - 主蒙版视图

struct ChatBestPracticeOverlayView: View {

    let onDismiss: () -> Void
    let onTryScreenshot: () -> Void
    let onTryComplexInput: (String) -> Void

    @State private var stepIndex: Int = 0
    @Environment(\.holoContentWidth) private var contentWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let totalSteps = 3

    static var complexSampleInputText: String {
        String(localized: "刚跑完 5 公里很痛快，顺路买了杯美式 28；明早 9 点提醒我准备评审，对了，突然想到新手引导可以做成三步示范。")
    }

    private var isWideLayout: Bool {
        HoloAdaptiveLayout.isExpandedWidth(contentWidth)
    }

    var body: some View {
        ZStack {
            // 暖纸半透明毛玻璃底，隐约透出底层真实对话界面
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            Color.holoToolBackground
                .opacity(0.90)
                .ignoresSafeArea()

            guideContainer
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.bestPractice.overlay")
    }

    @ViewBuilder
    private var guideContainer: some View {
        let content = VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 22)
                .padding(.top, isWideLayout ? 22 : 14)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    stepHeading
                    stepStage
                        .id(stepIndex)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing)))
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            footerBar
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, isWideLayout ? 22 : 18)
        }
        .animation(HoloAnimation.standard, value: stepIndex)

        if isWideLayout {
            content
                .frame(maxWidth: 430, maxHeight: 680)
                .background(Color.holoToolBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                }
                .padding(24)
        } else {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 顶部进度条与跳过

    private var headerBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(0..<Self.totalSteps, id: \.self) { idx in
                    Button {
                        HapticManager.selection()
                        stepIndex = idx
                    } label: {
                        Capsule()
                            .fill(progressFillColor(for: idx))
                            .frame(height: 2.5)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "第 \(idx + 1) 步"))
                }
            }

            HStack {
                Text(stepEyebrow)
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary)

                Spacer()

                Button {
                    HapticManager.selection()
                    finishAndDismiss()
                } label: {
                    Text(String(localized: "跳过"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(minWidth: 44, minHeight: 36, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.bestPractice.skip")
            }
        }
    }

    private func progressFillColor(for idx: Int) -> Color {
        if idx == stepIndex {
            return Color.holoToolText
        } else if idx < stepIndex {
            return Color.holoToolText.opacity(0.42)
        }
        return Color.holoToolBorder
    }

    private var stepEyebrow: String {
        switch stepIndex {
        case 0: return String(localized: "01 / 03 · 截图记账")
        case 1: return String(localized: "02 / 03 · 随口记录")
        default: return String(localized: "03 / 03 · 深度分析")
        }
    }

    // MARK: - 标题与说明

    private var stepHeading: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(stepTitle)
                .font(.holoEditorialSerifFixed(size: 24, bold: true))
                .foregroundStyle(Color.holoToolText)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            Text(stepDescription)
                .font(.system(size: 13.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var stepTitle: String {
        switch stepIndex {
        case 0:
            return String(localized: "付款截图发过来，\n直接自动记账")
        case 1:
            return String(localized: "一段日常碎碎念，\n自动拆进 4 个模块")
        default:
            return String(localized: "平时随手记，\n越用越懂你的生活规律")
        }
    }

    private var stepDescription: String {
        switch stepIndex {
        case 0:
            return String(localized: "微信、支付宝付款或外卖订单截张图发给 Holo，自动识别金额、商家与分类，点一下就能入账。")
        case 1:
            return String(localized: "消费、运动打卡、待办提醒、突发灵感混在一起说，不用切页面，Holo 一次帮你各归各位。")
        default:
            return String(localized: "记录积累几天后，Holo 会跨财务、作息与任务做深度分析，给出有数据依据的结论与行动建议。")
        }
    }

    // MARK: - 三步示范舞台

    @ViewBuilder
    private var stepStage: some View {
        VStack(alignment: .leading, spacing: 12) {
            HoloHairlineDivider()

            switch stepIndex {
            case 0:
                BestPracticeStep1ScreenshotDemo()
            case 1:
                BestPracticeStep2MultiRecordDemo(sampleText: Self.complexSampleInputText)
            default:
                BestPracticeStep3DeepAnalysisDemo()
            }

            HoloHairlineDivider()
        }
    }

    // MARK: - 底部操作区

    private var footerBar: some View {
        HStack(spacing: 12) {
            Button {
                HapticManager.selection()
                handleSecondaryAction()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(secondaryActionTitle)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                    Rectangle()
                        .fill(Color.holoToolBorder)
                        .frame(height: 1)
                }
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.bestPractice.secondary")

            Spacer()

            Button {
                HapticManager.selection()
                handlePrimaryAction()
            } label: {
                Text(stepIndex < Self.totalSteps - 1 ? String(localized: "继续") : String(localized: "开始使用"))
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolOnAction)
                    .padding(.horizontal, 26)
                    .frame(minHeight: 44)
                    .background(Color.holoToolAction, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.bestPractice.primary")
        }
    }

    private var secondaryActionTitle: String {
        switch stepIndex {
        case 0: return String(localized: "去发一张付款截图 →")
        case 1: return String(localized: "带进输入框试试 →")
        default: return String(localized: "从头再看一遍")
        }
    }

    private func handlePrimaryAction() {
        if stepIndex < Self.totalSteps - 1 {
            stepIndex += 1
        } else {
            finishAndDismiss()
        }
    }

    private func handleSecondaryAction() {
        switch stepIndex {
        case 0:
            ChatBestPracticeGuideSettings.markSeen()
            onTryScreenshot()
        case 1:
            ChatBestPracticeGuideSettings.markSeen()
            onTryComplexInput(Self.complexSampleInputText)
        default:
            stepIndex = 0
        }
    }

    private func finishAndDismiss() {
        ChatBestPracticeGuideSettings.markSeen()
        onDismiss()
    }
}

// MARK: - 第 1 步：模拟微信支付成功截图 + Holo 待确认财务卡

private struct BestPracticeStep1ScreenshotDemo: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Spacer(minLength: 0)
                MockPaymentScreenshotCard()
            }

            BestPracticeStageArrowNote(text: String(localized: "自动识别并生成记账卡片"))

            MockHoloPendingTransactionCard()
        }
        .padding(.vertical, 4)
    }
}

/// 纯界面绘制的模拟微信支付成功截图（零外部图片依赖，深浅色/中英文自适应）
private struct MockPaymentScreenshotCard: View {
    private var paySuccessGreen: Color { Color.holoToolSuccess }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("14:22")
                Spacer()
                Text("5G 86%")
            }
            .font(.system(size: 9, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Color.holoToolTextSecondary)
            .padding(.horizontal, 11)
            .padding(.top, 6)

            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(paySuccessGreen)
                        .frame(width: 24, height: 24)
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.holoToolOnAction)
                }
                .padding(.bottom, 2)

                Text(String(localized: "支付成功"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(paySuccessGreen)

                Text(String(localized: "瑞幸咖啡"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                    .padding(.top, 3)

                Text("¥19.50")
                    .font(.system(size: 21, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolText)
            }
            .padding(.vertical, 9)

            VStack(spacing: 4) {
                HoloHairlineDivider()
                    .padding(.bottom, 3)
                paymentDetailRow(label: String(localized: "收款方"), value: String(localized: "瑞幸咖啡门店"))
                paymentDetailRow(label: String(localized: "支付方式"), value: String(localized: "微信零钱"))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Text(String(localized: "完成"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(paySuccessGreen)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .padding(.horizontal, 34)
                .padding(.bottom, 10)
        }
        .frame(width: 196)
        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
        }
    }

    private func paymentDetailRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(Color.holoToolTextSecondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
                .foregroundStyle(Color.holoToolText)
        }
        .font(.system(size: 9.5))
    }
}

/// 1:1 还原 Holo 真实待确认支出纸笺
private struct MockHoloPendingTransactionCard: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "wallet.bifold")
                        .font(.system(size: 11, weight: .semibold))
                    Text(String(localized: "待确认支出"))
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Color.holoToolAction)

                Spacer()

                Text(String(localized: "今天 14:22"))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(Color.holoToolInset)

            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.holoToolAction.opacity(0.10))
                        .frame(width: 34, height: 34)
                    Image(systemName: "cup.and.saucer")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.holoToolAction)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "瑞幸咖啡"))
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolText)
                    Text(String(localized: "餐饮 / 咖啡饮品 · 微信零钱"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }

                Spacer(minLength: 6)

                Text("-¥19.50")
                    .font(.holoHeroNumber(size: 20))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolText)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 12)

            HoloHairlineDivider()

            HStack {
                HStack(spacing: 14) {
                    Text(String(localized: "取消"))
                    Text(String(localized: "调整"))
                }
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)

                Spacer()

                Text(String(localized: "确认入账 ›"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.holoToolAction)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
        }
        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
        }
    }
}

// MARK: - 第 2 步：复杂生活碎碎念 → 一次拆解 4 条跨模块记录

private struct BestPracticeStep2MultiRecordDemo: View {
    let sampleText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 20)
                Text(sampleText)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolText)
                    .lineSpacing(3)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(
                        Color.holoToolInset,
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: 16,
                            bottomLeadingRadius: 16,
                            bottomTrailingRadius: 4,
                            topTrailingRadius: 16,
                            style: .continuous
                        )
                    )
            }

            BestPracticeStageArrowNote(text: String(localized: "一次拆解为 4 条跨模块记录"))

            VStack(spacing: 0) {
                slimDemoRow(
                    icon: "cup.and.saucer",
                    iconColor: Color.holoToolAction,
                    iconBg: Color.holoToolAction.opacity(0.10),
                    title: String(localized: "美式咖啡"),
                    subtitle: String(localized: "餐饮饮品 · 今天 · 已入账"),
                    trailingAmount: "-¥28.00",
                    trailingPill: nil
                )
                HoloHairlineDivider()
                slimDemoRow(
                    icon: "bolt.fill",
                    iconColor: Color.holoToolSuccess,
                    iconBg: Color.holoToolSuccess.opacity(0.11),
                    title: String(localized: "跑步 5 公里"),
                    subtitle: String(localized: "运动习惯 · 心情痛快"),
                    trailingAmount: nil,
                    trailingPill: String(localized: "已打卡")
                )
                HoloHairlineDivider()
                slimDemoRow(
                    icon: "checkmark.circle",
                    iconColor: Color.holoToolInfo,
                    iconBg: Color.holoToolInfo.opacity(0.11),
                    title: String(localized: "准备产品评审"),
                    subtitle: String(localized: "待办 · 明天 09:00 提醒"),
                    trailingAmount: nil,
                    trailingPill: String(localized: "已创建")
                )
                HoloHairlineDivider()
                slimDemoRow(
                    icon: "pencil.line",
                    iconColor: Color.holoToolText,
                    iconBg: Color.holoToolInset,
                    title: String(localized: "新手引导可以做成三步示范"),
                    subtitle: String(localized: "想法库 · 产品灵感"),
                    trailingAmount: nil,
                    trailingPill: String(localized: "已收录")
                )
            }
        }
        .padding(.vertical, 2)
    }

    private func slimDemoRow(
        icon: String,
        iconColor: Color,
        iconBg: Color,
        title: String,
        subtitle: String,
        trailingAmount: String?,
        trailingPill: String?
    ) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(iconBg)
                    .frame(width: 30, height: 30)
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(iconColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if let amount = trailingAmount {
                HStack(spacing: 3) {
                    Text(amount)
                        .font(.system(size: 14.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.5))
                }
            } else if let pill = trailingPill {
                Text(pill)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.holoToolInset, in: Capsule())
            }
        }
        .padding(.vertical, 8.5)
    }
}

// MARK: - 第 3 步：1:1 还原 Holo 王牌「深度分析」卡片

private struct BestPracticeStep3DeepAnalysisDemo: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 24)
                Text(String(localized: "最近怎么总觉得累，花销也变大了？"))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoToolText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        Color.holoToolInset,
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: 16,
                            bottomLeadingRadius: 16,
                            bottomTrailingRadius: 4,
                            topTrailingRadius: 16,
                            style: .continuous
                        )
                    )
            }

            MockDeepAnalysisCard()
        }
        .padding(.vertical, 2)
    }
}

private struct MockDeepAnalysisCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 9) {
                ZStack {
                    Circle()
                        .fill(Color.holoToolAction.opacity(0.11))
                        .frame(width: 30, height: 30)
                    Image(systemName: "smallcircle.filled.circle")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.holoToolAction)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(String(localized: "熬夜正在悄悄推高你的餐饮支出"))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.holoToolText)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(String(localized: "优化建议"))
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Color.holoToolAction.opacity(0.88))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.holoToolAction.opacity(0.09), in: Capsule())
                }
            }

            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.holoToolAction.opacity(0.58))
                    .frame(width: 3)
                Text(String(localized: "近 30 天晚于 23:30 入睡的 9 天里，次日咖啡与外卖支出平均高出 42%。"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.holoToolAction)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .font(.system(size: 10, weight: .semibold))
                    Text(String(localized: "近 30 天"))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .opacity(0.7)
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.holoToolTextSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.holoToolInset, in: Capsule())

                Spacer()

                HStack(spacing: 3) {
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text(String(localized: "已存入报告"))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.holoToolAction)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.holoToolAction.opacity(0.09), in: Capsule())
            }

            Text(String(localized: "本次读取：个人档案 · 财务账单 · 健康作息 · 日程任务"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                recommendationRow(
                    index: 1,
                    text: String(localized: "周二/周四高压日提前设 23:00 收尾提醒，切断夜间补偿消费")
                )
                recommendationRow(
                    index: 2,
                    text: String(localized: "把「咖啡饮品」设每周 ¥120 轻量预算，超额前温和提示")
                )
            }

            HoloHairlineDivider()

            HStack(spacing: 4) {
                Text(String(localized: "查看完整分析"))
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(Color.holoToolAction)
        }
        .padding(14)
        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
        }
    }

    private func recommendationRow(index: Int, text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text("\(index)")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.holoToolOnAction)
                .frame(width: 17, height: 17)
                .background(Color.holoToolAction, in: Circle())
                .padding(.top, 1)

            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.holoToolText)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct BestPracticeStageArrowNote: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(width: 14, height: 0.75)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.holoToolTextSecondary)
        }
    }
}

// MARK: - 轻量挂载修饰符（避免撑大 ChatView.swift 行数与单帧栈开销）

struct ChatBestPracticeGuideModifier: ViewModifier {
    @Binding var isPresented: Bool
    let isConsentGranted: Bool
    let isTrulyEmptyConversation: Bool
    let onTryScreenshot: () -> Void
    let onTryComplexInput: (String) -> Void

    @State private var didCheckAutoShow = false

    func body(content: Content) -> some View {
        ZStack {
            content

            if isPresented {
                ChatBestPracticeOverlayView(
                    onDismiss: {
                        withAnimation(HoloAnimation.standard) {
                            isPresented = false
                        }
                    },
                    onTryScreenshot: {
                        withAnimation(HoloAnimation.standard) {
                            isPresented = false
                        }
                        onTryScreenshot()
                    },
                    onTryComplexInput: { sampleText in
                        withAnimation(HoloAnimation.standard) {
                            isPresented = false
                        }
                        onTryComplexInput(sampleText)
                    }
                )
                .transition(.opacity)
                .zIndex(20)
            }
        }
        .onAppear { evaluateAutoShow() }
        .onChange(of: isTrulyEmptyConversation) { _, _ in evaluateAutoShow() }
        .onChange(of: isConsentGranted) { _, _ in evaluateAutoShow() }
    }

    private func evaluateAutoShow() {
        guard !didCheckAutoShow else { return }
        guard ChatBestPracticeGuideSettings.shouldAutoPresent(
            isConsentGranted: isConsentGranted,
            isTrulyEmptyConversation: isTrulyEmptyConversation
        ) else { return }
        didCheckAutoShow = true
        withAnimation(HoloAnimation.standard) {
            isPresented = true
        }
    }
}

extension View {
    func chatBestPracticeGuideOverlay(
        isPresented: Binding<Bool>,
        isConsentGranted: Bool,
        isTrulyEmptyConversation: Bool,
        onTryScreenshot: @escaping () -> Void,
        onTryComplexInput: @escaping (String) -> Void
    ) -> some View {
        modifier(
            ChatBestPracticeGuideModifier(
                isPresented: isPresented,
                isConsentGranted: isConsentGranted,
                isTrulyEmptyConversation: isTrulyEmptyConversation,
                onTryScreenshot: onTryScreenshot,
                onTryComplexInput: onTryComplexInput
            )
        )
    }
}
