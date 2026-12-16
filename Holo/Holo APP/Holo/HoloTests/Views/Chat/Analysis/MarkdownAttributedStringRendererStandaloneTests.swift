import Foundation

@discardableResult
func expectMarkdownRenderer(_ condition: @autoclosure () -> Bool, _ message: String) -> Bool {
    if condition() {
        return true
    }
    #if HOLO_XCTEST_BRIDGE
    XCTFail(message)
    return false
    #else
    print("FAIL: \(message)")
    exit(1)
    #endif
}

#if HOLO_XCTEST_BRIDGE
import XCTest
@testable import Holo
#else
@main
private struct HoloStandaloneLauncher {
    static func main() async throws {
        MarkdownAttributedStringRendererStandaloneTests.main()
    }
}
#endif
struct MarkdownAttributedStringRendererStandaloneTests {
    static func main() {
        let markdown = """
        ## 习惯分析报告

        ### 事实
        * 整体完成率：24.67%
        * 正向习惯：健身完成 10 天
        """

        let rendered = MarkdownAttributedStringRenderer.parseSync(markdown) ?? AttributedString(markdown)
        let renderedText = String(rendered.characters)

        expectMarkdownRenderer(!renderedText.contains("##"), "二级标题标记不应出现在渲染文本中")
        expectMarkdownRenderer(!renderedText.contains("###"), "三级标题标记不应出现在渲染文本中")
        expectMarkdownRenderer(!renderedText.contains("* 整体完成率"), "列表星号不应出现在渲染文本中")
        expectMarkdownRenderer(renderedText.contains("习惯分析报告"), "标题文本应保留")
        expectMarkdownRenderer(renderedText.contains("整体完成率：24.67%"), "列表正文应保留")

        // 回归：模型偶发在加粗内部末尾多打空格（如 `**主要花费在哪些地方？ **`）不应裸露星号
        let spacedBold = "**主要花费在哪些地方？ **"
        let spacedRendered = MarkdownAttributedStringRenderer.parseInlineSync(spacedBold) ?? AttributedString(spacedBold)
        let spacedText = String(spacedRendered.characters)
        expectMarkdownRenderer(!spacedText.contains("**"), "带空格的加粗语法不应裸露 ** 符号")
        expectMarkdownRenderer(spacedText.contains("主要花费在哪些地方？"), "加粗正文应完整保留")

        // 回归：流式吐字中途未闭合的 `**` 与末尾不完整 `#` 前缀不应裸露符号
        let streamingUnclosed = "为了看清日常开销，我把**日本旅游"
        let streamingRendered = MarkdownAttributedStringRenderer.parseInlineSync(streamingUnclosed, streaming: true)
            ?? AttributedString(streamingUnclosed)
        expectMarkdownRenderer(!String(streamingRendered.characters).contains("**"), "流式未闭合加粗不应裸露 **")

        let tailSanitized = MarkdownAttributedStringRenderer.sanitizeStreamingBlockTail("第一段\n###")
        expectMarkdownRenderer(!tailSanitized.contains("###"), "流式末尾未成形的标题井号应被隐藏")

        print("MarkdownAttributedStringRendererStandaloneTests passed")
    }
}
