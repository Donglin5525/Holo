import SwiftUI

extension Color {
    static let holoThoughtVoiceAction = Color("ThoughtVoiceAction")
}

/// 想法编辑器的底部口述对照条（1:1 对齐确认原型，iOS 与 Mac 共享）。
/// - 默认单行收起：「✓ 已整理口述 ｜ 查看原文 ⌄ ｜ ✕」
/// - 点「查看原文 ⌄」在原地展开暖灰对照区（限高 132pt 内滚动，不顶飞编辑正文）
/// - 手改正文后不销毁提示条，动作自动降级为「复制原文 / 复制整理稿」，避免误覆盖
/// - 整理失败/超时兜底：「口述整理未完成，已填入原文 ｜ 重试整理 ｜ ✕」
struct ThoughtVoiceInsertionNotice: View {
    let mode: ThoughtVoiceNoticeMode
    let onSwap: () -> Void
    let onCopy: (String) -> Void
    let onRetrySummary: () -> Void
    let onDismiss: () -> Void

    @State private var isExpanded = false
    @AppStorage("com.holo.thought.voice.originalHintSeen") private var hasSeenOriginalHint = false

    private var showsFirstTimeOriginalHint: Bool {
        if case .polished(_, true) = mode {
            return !isExpanded && !hasSeenOriginalHint
        }
        return false
    }

    private var isWarningStyle: Bool {
        if case .summaryFailed = mode { return true }
        return false
    }

    private var borderColor: Color {
        isWarningStyle ? Color.holoToolBorder : Color.holoThoughtVoiceAction.opacity(0.16)
    }

    private var barBackground: Color {
        isWarningStyle ? Color.holoToolInset : Color.holoThoughtVoiceAction.opacity(0.08)
    }

    private var modeSessionKey: String {
        switch mode {
        case .polished(let originalText, _): return "p:\(originalText)"
        case .restored(let polishedText, _): return "r:\(polishedText)"
        case .summaryFailed(let originalText, _): return "f:\(originalText)"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            mainBar
            if showsFirstTimeOriginalHint {
                Text("已自动整理口述，点「查看原文」可对照或换回原话")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 11)
                    .padding(.bottom, 9)
                    .transition(.opacity)
            }
            if isExpanded, let detail = expandedDetail {
                expandedDrawer(detail)
                    .transition(.opacity)
            }
        }
        .background(barBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .onChange(of: modeSessionKey) { _, newValue in
            if newValue.hasPrefix("f:") {
                isExpanded = false
            }
        }
    }

    private var mainBar: some View {
        HStack(spacing: 6) {
            statusLabel
                .frame(maxWidth: .infinity, alignment: .leading)

            trailingAction

            Button {
                if !hasSeenOriginalHint {
                    hasSeenOriginalHint = true
                }
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起提示")
        }
        .padding(.leading, 11)
        .padding(.trailing, 2)
        .frame(minHeight: 44)
    }

    private var statusLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: leadingIconName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(leadingIconColor)
                .accessibilityHidden(true)

            Text(statusText)
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolText)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    @ViewBuilder
    private var trailingAction: some View {
        switch mode {
        case .summaryFailed(_, let isRetrying):
            if isRetrying {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("整理中")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
            } else {
                Button(action: onRetrySummary) {
                    Text("重试整理")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.holoThoughtVoiceAction)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

        case .polished(_, _), .restored(_, _):
            Button {
                if !hasSeenOriginalHint {
                    hasSeenOriginalHint = true
                }
                withAnimation(HoloAnimation.quick) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 3) {
                    Text(toggleTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .foregroundStyle(Color.holoThoughtVoiceAction)
                .padding(.horizontal, 10)
                .frame(minHeight: 30)
                .background(
                    Color.holoThoughtVoiceAction.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? Text("收起") : Text(toggleTitle))
        }
    }

    private func expandedDrawer(_ detail: ExpandedDetail) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(detail.label)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    Button {
                        if detail.canSwap {
                            onSwap()
                        } else {
                            onCopy(detail.text)
                        }
                    } label: {
                        Text(detail.primaryActionTitle)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.holoThoughtVoiceAction)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(HoloAnimation.quick) {
                            isExpanded = false
                        }
                    } label: {
                        Text("收起")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            ScrollView(.vertical, showsIndicators: true) {
                Text(detail.text)
                    .font(.system(size: 13.5))
                    .lineSpacing(4)
                    .foregroundStyle(Color.holoToolText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 132)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(Color.holoToolInset)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 1)
        }
    }

    private var leadingIconName: String {
        switch mode {
        case .summaryFailed:
            return "exclamationmark.circle"
        case .polished(_, let canSwap), .restored(_, let canSwap):
            return canSwap ? "checkmark" : "text.alignleft"
        }
    }

    private var leadingIconColor: Color {
        isWarningStyle ? Color.holoToolTextSecondary : Color.holoThoughtVoiceAction
    }

    private var statusText: LocalizedStringKey {
        switch mode {
        case .polished(_, let canSwap):
            return canSwap ? "已整理口述" : "转写原文已保留"
        case .restored(_, let canSwap):
            return canSwap ? "已换回原文" : "整理稿已保留"
        case .summaryFailed:
            return "口述整理未完成，已填入原文"
        }
    }

    private var toggleTitle: LocalizedStringKey {
        if isExpanded { return "收起" }
        switch mode {
        case .restored:
            return "查看整理稿"
        case .polished, .summaryFailed:
            return "查看原文"
        }
    }

    private struct ExpandedDetail {
        let label: LocalizedStringKey
        let text: String
        let canSwap: Bool
        let primaryActionTitle: LocalizedStringKey
    }

    private var expandedDetail: ExpandedDetail? {
        switch mode {
        case .polished(let originalText, let canSwap):
            return ExpandedDetail(
                label: canSwap ? "转写原文" : "正文已手动修改，原文仅供对照",
                text: originalText,
                canSwap: canSwap,
                primaryActionTitle: canSwap ? "换回原文" : "复制原文"
            )
        case .restored(let polishedText, let canSwap):
            return ExpandedDetail(
                label: canSwap ? "整理稿" : "正文已手动修改，整理稿仅供对照",
                text: polishedText,
                canSwap: canSwap,
                primaryActionTitle: canSwap ? "还原整理稿" : "复制整理稿"
            )
        case .summaryFailed:
            return nil
        }
    }
}
