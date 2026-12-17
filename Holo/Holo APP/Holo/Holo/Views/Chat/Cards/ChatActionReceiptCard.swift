//
//  ChatActionReceiptCard.swift
//  Holo
//
//  HoloAI 统一极简纸面回执条（1:1 对齐 2026-12-17 交互原型）。
//  遵循「默认无卡（Cardless by Default）」规范：
//  - 0.5pt 暖灰细线分隔，不套圆角白盒、无裸阴影、无装饰图标。
//  - 点击直达对应模块/记录详情（通过 DeepLinkState.shared）。
//

import SwiftUI

struct ChatActionReceiptListView: View {
    let receipts: [ChatAgentActionReceiptPayload]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(receipts.enumerated()), id: \.element.id) { index, item in
                if index == 0 {
                    HoloHairlineDivider()
                }
                receiptRow(item)
                HoloHairlineDivider()
            }
        }
    }

    private func receiptRow(_ item: ChatAgentActionReceiptPayload) -> some View {
        Button {
            HapticManager.selection()
            navigate(to: item)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.kicker)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)

                    Text(item.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Text(item.valueText)
                        .font(.system(size: 14, weight: item.valueStyle == .muted ? .regular : .semibold))
                        .monospacedDigit()
                        .foregroundStyle(valueColor(for: item.valueStyle))
                        .lineLimit(1)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.6))
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.kicker)，\(item.title)，\(item.valueText)")
    }

    private func valueColor(for style: ChatAgentActionReceiptPayload.ValueStyle) -> Color {
        switch style {
        case .normal: return .holoToolText
        case .muted: return .holoToolTextSecondary
        case .accent: return .holoToolAction
        case .success: return .holoToolSuccess
        }
    }

    @MainActor
    private func navigate(to item: ChatAgentActionReceiptPayload) {
        let uuid = item.entityId.flatMap(UUID.init(uuidString:))
        switch item.targetDomain {
        case .finance:
            if item.kicker.contains("账户") || item.kicker.contains("对账"), let uuid {
                DeepLinkState.shared.navigate(to: .accountDetail(accountId: uuid))
            } else if let uuid {
                DeepLinkState.shared.navigate(to: .transactionDetail(transactionId: uuid))
            } else {
                DeepLinkState.shared.navigate(to: .finance)
            }
        case .task:
            if let uuid {
                DeepLinkState.shared.navigate(to: .taskDetail(taskId: uuid))
            } else {
                DeepLinkState.shared.navigate(to: .tasks)
            }
        case .habit:
            if let uuid {
                DeepLinkState.shared.navigate(to: .habitDetail(habitId: uuid))
            } else {
                DeepLinkState.shared.navigate(to: .habits)
            }
        case .goal:
            if let uuid {
                DeepLinkState.shared.navigate(to: .goalDetail(goalId: uuid))
            } else {
                DeepLinkState.shared.navigate(to: .dailyKanban)
            }
        case .thought:
            if let uuid {
                DeepLinkState.shared.navigate(to: .thoughtDetail(thoughtId: uuid))
            } else {
                DeepLinkState.shared.navigate(to: .recordThought)
            }
        case .anniversary:
            if let uuid {
                DeepLinkState.shared.navigate(to: .anniversaryDetail(anniversaryId: uuid))
            } else {
                DeepLinkState.shared.navigate(to: .anniversaries)
            }
        case .memory:
            DeepLinkState.shared.navigate(to: .memoryGallery(focusNewMemories: true))
        case .matter:
            DeepLinkState.shared.navigate(to: .dailyKanban)
        case .focus:
            DeepLinkState.shared.navigate(to: .dailyKanban)
        }
    }
}
