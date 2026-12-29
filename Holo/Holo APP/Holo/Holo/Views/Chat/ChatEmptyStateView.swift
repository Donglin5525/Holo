//
//  ChatEmptyStateView.swift
//  Holo
//
//  空会话首屏：欢迎语 + 动态建议问题卡片。
//  仅在「真·空会话」（历史消息加载完成且无消息）时展示，
//  进入对话后自然消失。按 onboarding 状态区分新老用户内容。
//

import SwiftUI

struct ChatEmptyStateView: View {

    @ObservedObject var viewModel: ChatViewModel
    var onReplayBestPracticeGuide: (() -> Void)? = nil
    @State private var showsAllCapabilities = false
    @Environment(\.holoContentWidth) private var emptyContentWidth

    private var isNewUser: Bool { !LightweightOnboardingSettings.isCompleted }

    private var welcomeTitle: String {
        isNewUser ? String(localized: "你好，我是 Holo") : String(localized: "想聊点什么？")
    }

    private var welcomeSubtitle: String {
        if isNewUser {
            return String(localized: "你的人生数据库。先来认识一下吧——")
        }
        return String(localized: "挑一个方向，或者直接在下面输入。")
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: HoloSpacing.lg) {
                Spacer(minLength: HoloSpacing.xxl)

                // 欢迎区
                VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    Text(welcomeTitle)
                        .holoText(.pageTitle)
                        .foregroundColor(.holoToolText)

                    Text(welcomeSubtitle)
                        .holoText(.body)
                        .foregroundColor(.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // 建议问题卡片
                VStack(spacing: HoloSpacing.sm) {
                    ForEach(showsAllCapabilities ? viewModel.emptyStateCapabilities : Array(viewModel.emptyStateCapabilities.prefix(3))) { capability in
                        suggestionCard(for: capability)
                    }
                    if viewModel.emptyStateCapabilities.count > 3 {
                        Button(showsAllCapabilities ? "收起" : "更多") {
                            showsAllCapabilities.toggle()
                        }
                        .buttonStyle(HoloActionStyle(role: .secondary))
                    }
                }

                // 按时间动态变化的随口轻提示（解决「查日程/查本周任务」入口藏得太深）
                if !isNewUser {
                    quickAskSection
                }

                if let onReplayBestPracticeGuide {
                    Button {
                        HapticManager.selection()
                        onReplayBestPracticeGuide()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 11, weight: .medium))
                            Text(String(localized: "再看一次使用示例"))
                                .font(.system(size: 12.5))
                        }
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(minHeight: 36, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("chat.empty.replayBestPracticeGuide")
                }

                Spacer(minLength: HoloSpacing.xl)
            }
            .padding(.horizontal, HoloSpacing.md)
            // 宽屏：与输入栏同为 720 居中列，不再通栏拉满
            .frame(maxWidth: HoloAdaptiveLayout.isExpandedWidth(emptyContentWidth) ? 720 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .animation(HoloAnimation.standard, value: viewModel.emptyStateCapabilities)
    }

    @ViewBuilder
    private func suggestionCard(for capability: HoloAICapability) -> some View {
        Button {
            viewModel.handleCapabilityTap(capability)
        } label: {
            HStack(spacing: HoloSpacing.sm) {
                Image(systemName: capability.systemImage)
                    .font(.system(size: 18))
                    .foregroundColor(.holoToolAction)
                    .frame(width: 32, height: 32)
                    .background(
                        Circle()
                            .fill(Color.holoToolInset)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(capability.title)
                        .holoText(.body)
                        .foregroundColor(.holoToolText)

                    Text(capability.previewPrompt)
                        .holoText(.supporting)
                        .foregroundColor(.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.holoToolTextSecondary)
            }
            .padding(HoloSpacing.md)
            .holoSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isStreaming || !capability.isEnabled)
        .opacity(capability.isEnabled ? 1.0 : 0.5)
    }

    /// 按当前时段动态变化的随口轻提示（零装饰图标、极克制纸面排布）
    private var dynamicQuickAsks: [String] {
        let calendar = Calendar.current
        let now = Date()
        let hour = calendar.component(.hour, from: now)
        let weekday = calendar.component(.weekday, from: now) // 1 = 周日, 6 = 周五, 7 = 周六

        var prompts: [String] = []
        if hour >= 18 {
            prompts.append(String(localized: "明天还有哪些事要做？"))
        } else {
            prompts.append(String(localized: "今天还有哪些事没完成？"))
        }
        if weekday == 1 || weekday == 6 || weekday == 7 {
            prompts.append(String(localized: "我这周任务完成得怎么样？"))
        } else {
            prompts.append(String(localized: "这周还有哪些重要待办？"))
        }
        prompts.append(String(localized: "有没有已逾期的任务？"))
        return prompts
    }

    private var quickAskSection: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            Text(String(localized: "也可以直接问我"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)

            VStack(spacing: 0) {
                ForEach(Array(dynamicQuickAsks.enumerated()), id: \.offset) { idx, prompt in
                    Button {
                        HapticManager.selection()
                        viewModel.inputText = prompt
                        Task { await viewModel.sendMessage() }
                    } label: {
                        HStack {
                            Text(prompt)
                                .font(.system(size: 14))
                                .foregroundStyle(Color.holoToolText)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .holoIconSize(.xs)
                                .foregroundStyle(Color.holoToolTextSecondary)
                        }
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isStreaming)

                    if idx < dynamicQuickAsks.count - 1 {
                        HoloHairlineDivider()
                    }
                }
            }
        }
        .padding(.top, HoloSpacing.xs)
    }
}

private extension HoloAICapability {
    /// 空状态卡片展示的预填提问文案（与 handleCapabilityTap 的预填一致）。
    var previewPrompt: String {
        switch id {
        case .onboarding:
            return String(localized: "能教我怎么用 Holo 吗？")
        case .todayState:
            return String(localized: "帮我看看今天的整体状态")
        case .recentAnalysis:
            // 甲方案：这颗卡点开的是场景面板，不再是直接发送的固定问句
            return String(localized: "选一个场景，发起深度分析")
        case .longTermPatterns:
            return String(localized: "你了解我哪些长期偏好和模式？")
        case .goalPlanning:
            return String(localized: "帮我规划一个目标")
        case .periodReplay:
            // periodReplay 不走 sendMessage（弹 Sheet 选周期），这里只作占位
            return String(localized: "生成周期回放")
        }
    }
}
