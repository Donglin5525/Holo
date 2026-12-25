//
//  QuickActionBar.swift
//  Holo
//
//  常驻能力行
//  输入框上方横向滚动的 AI 能力入口，对话全程可见。
//

import SwiftUI

struct QuickActionBar: View {

    @ObservedObject var viewModel: ChatViewModel
    @Environment(\.holoContentWidth) private var contentWidth

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(viewModel.persistentCapabilities) { capability in
                    // 「一个发现」胶囊插在「周期回放」之前（常驻行顺序：深度分析/一个发现/周期回放/规划目标）；
                    // 开启后可随时查看整理状态。
                    if capability.id == .periodReplay {
                        DiscoveryCapsuleView(state: viewModel.discoveryPresentationState) {
                            viewModel.openDiscoveryFinding()
                        }
                    }
                    Button {
                        viewModel.handleCapabilityTap(capability)
                    } label: {
                        HStack(spacing: 3) {
                            Text(capability.title)
                                .font(.system(size: 12, weight: .medium))
                            // 「深度分析」是可展开的场景面板入口：箭头随面板开合翻转，
                            // 告诉用户这颗胶囊点开还有一层（其余胶囊保持直发语义）
                            if capability.id == .recentAnalysis {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(Color.holoToolTextSecondary)
                                    .rotationEffect(.degrees(viewModel.showAnalysisScenarioPanel ? 180 : 0))
                            }
                        }
                        .foregroundStyle(Color.holoToolText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .frame(minHeight: 26)
                        .background(Color.holoToolSurface, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                        }
                        .contentShape(Capsule())
                        // 能力名称可由配置扩展，横向滚动时不让父级压缩胶囊内容
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isStreaming || !capability.isEnabled)
                    .opacity(capability.isEnabled ? 1.0 : 0.45)
                    .accessibilityHint(capability.id == .recentAnalysis ? String(localized: "展开分析场景目录") : "")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
        }
        // 与下方 ChatInputView 同宽居中对齐，避免宽屏下胶囊贴左、输入舱居中错位
        .frame(maxWidth: HoloAdaptiveLayout.isExpandedWidth(contentWidth) ? 720 : .infinity)
        .frame(maxWidth: .infinity)
    }
}
