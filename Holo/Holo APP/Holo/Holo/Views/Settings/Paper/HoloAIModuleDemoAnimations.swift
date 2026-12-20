//
//  HoloAIModuleDemoAnimations.swift
//  Holo
//
//  HoloAI 设置「底部纸本演示卡」内的 8 套微缩真实界面动效演示。
//  严格遵循纸本无卡规范（发丝线、暖墨、一处朱砂、零阴影、零圆体、零 sparkles）。
//

import SwiftUI

struct HoloAIModuleDemoStage: View {
    let module: HoloAIModuleID
    let isEffectiveEnabled: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0...3 的柔和循环相位；减少动态效果时固定在第 3 拍呈现完整状态
    @State private var phase: Int = 3

    var body: some View {
        Group {
            if isEffectiveEnabled {
                enabledStage
            } else {
                disabledStage
            }
        }
        .frame(maxWidth: .infinity, minHeight: 146, alignment: .center)
        .task(id: "\(module.rawValue)-\(isEffectiveEnabled)-\(reduceMotion)") {
            guard isEffectiveEnabled && !reduceMotion else {
                phase = 3
                return
            }
            phase = 0
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.48)) {
                    phase = 1
                }
                try? await Task.sleep(for: .milliseconds(900))
                if Task.isCancelled { break }
                withAnimation(.easeInOut(duration: 0.48)) {
                    phase = 2
                }
                try? await Task.sleep(for: .milliseconds(900))
                if Task.isCancelled { break }
                withAnimation(.easeInOut(duration: 0.5)) {
                    phase = 3
                }
                try? await Task.sleep(for: .milliseconds(1650))
                if Task.isCancelled { break }
                withAnimation(.easeInOut(duration: 0.35)) {
                    phase = 0
                }
                try? await Task.sleep(for: .milliseconds(320))
            }
        }
    }

    // MARK: - 开启态（微缩动画）

    @ViewBuilder
    private var enabledStage: some View {
        switch module {
        case .memory:
            memoryEnabledDemo
        case .discovery:
            discoveryEnabledDemo
        case .today:
            todayEnabledDemo
        case .thoughts:
            thoughtsEnabledDemo
        case .replay:
            replayEnabledDemo
        case .finance:
            financeEnabledDemo
        case .goals:
            goalsEnabledDemo
        case .capture:
            captureEnabledDemo
        }
    }

    // MARK: - 关闭态（静态对比）

    @ViewBuilder
    private var disabledStage: some View {
        switch module {
        case .memory:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Spacer(minLength: 36)
                    Text("周六早上想放松一下，有建议吗？")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolBackground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.holoInkDeep, in: UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10, bottomTrailingRadius: 2, topTrailingRadius: 10))
                }
                Text("可以考虑去公园散步、看场电影，或者找家喜欢的咖啡店坐坐。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoInkSoft)
                    .lineSpacing(3)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.holoToolSurface, in: UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 2, bottomTrailingRadius: 10, topTrailingRadius: 10))
                    .overlay(
                        UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 2, bottomTrailingRadius: 10, topTrailingRadius: 10)
                            .strokeBorder(Color.holoRule, lineWidth: HoloPaperMetrics.hairline)
                    )
            }

        case .discovery:
            dashedBox {
                VStack(spacing: 3) {
                    Text("对话页顶部保持安静")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.holoInkSoft)
                    Text("有需要时直接提问即可")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoInkSoft.opacity(0.8))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

        case .today:
            VStack(spacing: 8) {
                dashedBox {
                    Text("已隐藏简报 · 仅展示基础待办")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoInkSoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                miniTodoListCard
            }

        case .thoughts:
            paperCard {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("刚刚保存")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.holoInkSoft)
                        Spacer()
                        Text("纯时间线")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.holoInkSoft)
                    }
                    Text("读完《置身事内》第三章，感觉地方财政和个人账本挺像…")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkDeep)
                        .lineSpacing(3)
                    Text("不自动打主题，也不关联历史记录")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoInkSoft)
                }
            }

        case .replay:
            paperCard {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("原始记录")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.holoInkSoft)
                        Spacer()
                        Text("未自动汇总")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.holoInkSoft)
                    }
                    .padding(.bottom, 6)
                    HStack {
                        Text("周一")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.holoInkDeep)
                        Spacer()
                        Text("记账 3 笔 · 想法 1 条")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.holoInkSoft)
                    }
                    .padding(.vertical, 6)
                    HoloHairlineDivider()
                    HStack {
                        Text("周三")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.holoInkDeep)
                        Spacer()
                        Text("习惯打卡 2 项")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.holoInkSoft)
                    }
                    .padding(.top, 6)
                }
            }

        case .finance:
            dashedBox {
                VStack(alignment: .leading, spacing: 0) {
                    Text("手动记账")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(Color.holoInkSoft)
                        .padding(.bottom, 6)
                    HStack {
                        Text("金额")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoInkDeep)
                        Spacer()
                        Text("¥ 请输入")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoInkSoft)
                    }
                    .padding(.vertical, 6)
                    HoloHairlineDivider()
                    HStack {
                        Text("分类")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoInkDeep)
                        Spacer()
                        Text("手动选择分类 ›")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.holoInkSoft)
                    }
                    .padding(.top, 6)
                }
            }

        case .goals:
            paperCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("年底读完 12 本书")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.holoInkSoft)
                        Spacer()
                        Text("35%")
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoInkSoft)
                    }
                    HoloHairlineProgressTrack(progress: 0.35, tint: .holoInkDeep, height: 3)
                    Text("仅展示基础进度，无 AI 提醒或拆解建议")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoInkSoft)
                }
            }

        case .capture:
            dashedBox {
                VStack(spacing: 3) {
                    Text("已暂停截屏识别与语音转写")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.holoInkSoft)
                    Text("仍可随时手动记账、建待办、写想法")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoInkSoft.opacity(0.8))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - 1. 对话与长期记忆

    private var memoryEnabledDemo: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Spacer(minLength: 36)
                Text("周六早上想放松一下，有建议吗？")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolBackground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.holoInkDeep, in: UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10, bottomTrailingRadius: 2, topTrailingRadius: 10))
            }

            Text("参考记忆 · 周六习惯慢跑 · 偏好燕麦拿铁")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.holoToolAction)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Color.holoToolAction.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.holoToolAction.opacity(0.55), lineWidth: HoloPaperMetrics.hairline)
                )
                .opacity(phase >= 1 ? 1 : 0)
                .offset(y: phase >= 1 ? 0 : 6)

            Text("这周睡得偏晚，明天慢跑放缓到 3 公里，跑完顺路去那家买杯热燕麦拿铁吧。")
                .font(.system(size: 12))
                .foregroundStyle(Color.holoInkDeep)
                .lineSpacing(3)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.holoToolSurface, in: UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 2, bottomTrailingRadius: 10, topTrailingRadius: 10))
                .overlay(
                    UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 2, bottomTrailingRadius: 10, topTrailingRadius: 10)
                        .strokeBorder(Color.holoRule, lineWidth: HoloPaperMetrics.hairline)
                )
                .opacity(phase >= 2 ? 1 : 0)
                .offset(y: phase >= 2 ? 0 : 8)
        }
    }

    // MARK: - 2. 一个发现

    private var discoveryEnabledDemo: some View {
        VStack(alignment: .leading, spacing: 9) {
            paperCard {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("一个发现")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.holoInkSoft)
                        Spacer()
                        HoloInlineStamp(text: "3 条依据 · 不发通知", tone: .neutral, fontSize: 9.5)
                    }
                    HStack(spacing: 8) {
                        Text("入睡偏晚")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.holoInkDeep)
                        Rectangle()
                            .fill(Color.holoToolAction)
                            .frame(height: 1)
                            .scaleEffect(x: phase >= 2 ? 1 : 0.08, anchor: .leading)
                        Text("次日外卖增多")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.holoInkDeep)
                    }
                    Text("近 3 周有 4 次同时出现，点开可核对原记录")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoInkSoft)
                }
            }
            .opacity(phase >= 1 ? 1 : 0.25)
            .offset(y: phase >= 1 ? 0 : 7)

            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(Color.holoRule).frame(width: 196, height: 6)
                Capsule().fill(Color.holoRule).frame(width: 132, height: 6)
            }
            .padding(.leading, 2)
        }
    }

    // MARK: - 3. 今天页 · 每日简报

    private var todayEnabledDemo: some View {
        VStack(spacing: 9) {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(Color.holoToolAction)
                    .frame(width: 2.5)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("今日简报")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.holoInkSoft)
                        Spacer()
                        HoloInlineStamp(text: "AI 生成", tone: .alert, fontSize: 9.5)
                    }
                    Text("上午适合收尾方案，晚上 7 点记得留出聚餐时间。")
                        .font(.holoEditorialSerifFixed(size: 12.5))
                        .foregroundStyle(Color.holoInkDeep)
                        .lineSpacing(3)
                        .opacity(phase >= 2 ? 1 : 0.15)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.holoToolSurface)
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: 8, topTrailingRadius: 8))
            .overlay(
                UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: 8, topTrailingRadius: 8)
                    .strokeBorder(Color.holoRule, lineWidth: HoloPaperMetrics.hairline)
            )
            .opacity(phase >= 1 ? 1 : 0.25)
            .offset(y: phase >= 1 ? 0 : -5)

            miniTodoListCard
        }
    }

    private var miniTodoListCard: some View {
        paperCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(Color.holoRuleStrong, lineWidth: 0.9)
                        .frame(width: 12, height: 12)
                    Text("整理下周产品评审提纲")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkDeep)
                    Spacer()
                }
                .padding(.bottom, 6)
                HoloHairlineDivider()
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(Color.holoRuleStrong, lineWidth: 0.9)
                        .frame(width: 12, height: 12)
                    Text("顺路寄出退货包裹")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkDeep)
                    Spacer()
                }
                .padding(.top, 6)
            }
        }
    }

    // MARK: - 4. 想法 · 自动整理与关联

    private var thoughtsEnabledDemo: some View {
        VStack(spacing: 8) {
            paperCard {
                VStack(alignment: .leading, spacing: 7) {
                    Text("读完《置身事内》第三章，感觉地方财政和个人账本挺像…")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkDeep)
                        .lineSpacing(3)
                    HStack(spacing: 6) {
                        HoloInlineStamp(text: "归入 · 阅读与思考", tone: .alert, fontSize: 10)
                        HoloInlineStamp(text: "财务灵感", tone: .neutral, fontSize: 10)
                    }
                    .opacity(phase >= 1 ? 1 : 0)
                    .offset(y: phase >= 1 ? 0 : 4)
                }
            }

            paperCard(verticalPadding: 7) {
                HStack {
                    Text("关联旧想法 · 2 周前「现金流笔记」")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoInkSoft)
                    Spacer()
                    Text("查看 ›")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoInkSoft)
                }
            }
            .opacity(phase >= 2 ? 1 : 0)
            .offset(y: phase >= 2 ? 0 : 6)
        }
    }

    // MARK: - 5. 记忆长廊 · 周期回顾

    private var replayEnabledDemo: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(0..<5, id: \.self) { index in
                    Circle()
                        .fill(index == 1 ? Color.holoToolAction : Color.holoInkDeep.opacity(0.6))
                        .frame(width: 6.5, height: 6.5)
                        .offset(y: phase >= 1 ? 2 : -5)
                        .scaleEffect(phase >= 1 ? 0.85 : 1)
                }
            }

            paperCard {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("WEEK 51 · 本周观察")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.holoInkSoft)
                        Spacer()
                        HoloInlineStamp(text: "自动生成", tone: .neutral, fontSize: 9.5)
                    }
                    Text("节奏稳下来的一周")
                        .font(.holoEditorialSerifFixed(size: 14, bold: true))
                        .foregroundStyle(Color.holoInkDeep)
                    Text("早起打卡 5/7 天，周末消费比上周少了一半。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoInkSoft)
                        .lineSpacing(2)
                }
            }
            .opacity(phase >= 2 ? 1 : 0.2)
            .offset(y: phase >= 2 ? 0 : 8)
        }
    }

    // MARK: - 6. 财务 · 分类记忆与识图记账

    private var financeEnabledDemo: some View {
        ZStack(alignment: .top) {
            paperCard {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("小票识别")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.holoInkSoft)
                        Spacer()
                        HoloInlineStamp(text: "已记住习惯", tone: .neutral, fontSize: 9.5)
                    }
                    Text("瑞幸咖啡 · ¥32.00")
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkDeep)
                    HStack {
                        HoloInlineStamp(text: "餐饮 · 咖啡", tone: .alert, fontSize: 10)
                        Spacer()
                        Text("自动填入账本草稿")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.holoInkSoft)
                    }
                    .opacity(phase >= 2 ? 1 : 0)
                    .offset(y: phase >= 2 ? 0 : 4)
                }
            }
            .overlay(alignment: .top) {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(Color.holoToolAction)
                        .frame(height: 1.5)
                        .offset(y: phase == 1 ? proxy.size.height - 6 : 4)
                        .opacity(phase == 1 ? 0.95 : 0)
                }
                .allowsHitTesting(false)
            }
            .clipped()
        }
    }

    // MARK: - 7. 目标 · 进度建议与风险提醒

    private var goalsEnabledDemo: some View {
        paperCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("年底读完 12 本书")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.holoInkSoft)
                    Spacer()
                    Text("35%")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkSoft)
                }

                HoloHairlineProgressTrack(progress: phase >= 2 ? 0.42 : 0.35, tint: .holoInkDeep, height: 3)

                Text("已 9 天未推进 · 本周留出两次 20 分钟阅读可赶上节奏")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.holoInkDeep)
                    .lineSpacing(3)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.holoToolAction.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.holoToolAction.opacity(0.45), lineWidth: HoloPaperMetrics.hairline)
                    )
                    .opacity(phase >= 1 ? 1 : 0.15)
                    .offset(y: phase >= 1 ? 0 : 6)
            }
        }
    }

    // MARK: - 8. 快捷输入 · 截图捕捉与语音

    private var captureEnabledDemo: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("识别中 · 一图自动拆分")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Color.holoInkSoft)
                Spacer()
                HoloInlineStamp(text: "快捷捕捉", tone: .alert, fontSize: 9.5)
            }

            HStack(spacing: 8) {
                captureChip(title: "记账", detail: "晚餐 ¥48")
                captureChip(title: "待办", detail: "明晚 7 点聚餐")
            }
            .opacity(phase >= 1 ? 1 : 0.2)
            .offset(y: phase >= 1 ? 0 : 5)

            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    ForEach(0..<5, id: \.self) { index in
                        Capsule()
                            .fill(Color.holoInkDeep.opacity(0.68))
                            .frame(width: 2.5, height: waveHeight(index: index))
                    }
                }
                .frame(height: 16)
                Text("语音转文字与摘要已就绪")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoInkSoft)
                Spacer()
            }
        }
        .padding(11)
        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.holoRuleStrong, style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
        )
    }

    private func waveHeight(index: Int) -> CGFloat {
        let base: [CGFloat] = [5, 11, 7, 13, 6]
        let alt: [CGFloat] = [12, 6, 14, 7, 11]
        return phase.isMultiple(of: 2) ? base[index] : alt[index]
    }

    private func captureChip(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.holoInkDeep)
            Text(detail)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.holoInkSoft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.holoToolBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.holoRuleStrong, lineWidth: HoloPaperMetrics.hairline)
        )
    }

    // MARK: - 小容器

    private func paperCard<Content: View>(verticalPadding: CGFloat = 10, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 11)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.holoRule, lineWidth: HoloPaperMetrics.hairline)
            )
    }

    private func dashedBox<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.holoRuleStrong, style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
            )
    }
}
