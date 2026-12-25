//
//  StreamingTextView.swift
//  Holo
//
//  流式文本渲染
//  流式阶段纯文本 + 闪烁光标，完成后 Markdown 渲染
//

import SwiftUI
import Combine

/// 独立隔离的流式文本状态容器：仅由当前正在生成的气泡叶子视图与轻量滚动哨兵订阅，
/// 避免每 33ms 吐字触发整个聊天页与历史消息列表全量重绘。
@MainActor
final class ChatStreamingTextStore: ObservableObject {
    @Published var text: String = ""
}

/// 仅订阅流式文本容器的叶子视图，确保流式刷新范围严格收敛在正在生成的气泡内部。
struct LiveStreamingAssistantTextView: View {
    @ObservedObject var store: ChatStreamingTextStore
    let isError: Bool
    let hasThinkingTrace: Bool
    let includeThinkingCapsule: Bool
    let onRetry: (() -> Void)?

    var body: some View {
        let hasVisibleText = !store.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasVisibleText || !includeThinkingCapsule || !hasThinkingTrace {
            AIReadableResponseView(
                text: store.text,
                isStreaming: true,
                isError: isError,
                onRetry: onRetry
            )
        }
    }
}

struct StreamingTextView: View {

    let text: String
    let isStreaming: Bool
    /// 行距加成（pt）：聊天气泡舒展排印用，默认 0 = 系统默认紧排
    var lineSpacing: CGFloat = 0
    @State private var renderedMarkdown: AttributedString?

    var body: some View {
        if isStreaming {
            // 流式阶段：纯文本 + 闪烁光标
            HStack(spacing: 0) {
                Text(text)
                    .font(.holoBody)
                    .foregroundColor(.holoTextPrimary)
                    .lineSpacing(lineSpacing)

                // 闪烁光标
                Text("|")
                    .font(.holoBody)
                    .foregroundColor(.holoPrimary)
                    .holoAmbientOpacity()
            }
        } else {
            // 完成后：默认先纯文本秒开，短文本再异步升级成 Markdown
            Text(renderedMarkdown ?? AttributedString(text))
                .font(.holoBody)
                .foregroundColor(.holoTextPrimary)
                .lineSpacing(lineSpacing)
                .textSelection(.enabled)
                .task(id: renderKey) {
                    renderedMarkdown = nil
                    guard shouldRenderMarkdown else { return }

                    let source = text
                    let parsed = await Self.parseMarkdown(source)
                    guard source == text else { return }
                    renderedMarkdown = parsed
                }
        }
    }

    private var renderKey: RenderKey {
        RenderKey(text: text, isStreaming: isStreaming)
    }

    private var shouldRenderMarkdown: Bool {
        MarkdownAttributedStringRenderer.shouldRender(text)
    }

    private static func parseMarkdown(_ text: String) async -> AttributedString? {
        await MarkdownAttributedStringRenderer.parse(text)
    }

    private struct RenderKey: Hashable {
        let text: String
        let isStreaming: Bool
    }
}
