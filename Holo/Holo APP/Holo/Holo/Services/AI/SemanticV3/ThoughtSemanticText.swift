import Foundation
import CryptoKit

/// 按完整字符边界切分，并保留原文 UTF-16 偏移。任何正文长度都不静默丢尾部。
nonisolated enum ThoughtSemanticText {
    static func contentHash(_ text: String) -> String {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return SHA256.hash(data: Data(normalized.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    struct Chunk: Equatable { let text: String; let offsetUTF16: Int }
    static func chunks(_ text: String, maxUTF16: Int) -> [Chunk] {
        guard maxUTF16 > 0 else { return [] }
        var result: [Chunk] = [], current = "", offset = 0, length = 0
        for character in text {
            let value = String(character), units = value.utf16.count
            if length + units > maxUTF16, !current.isEmpty {
                result.append(.init(text: current, offsetUTF16: offset))
                offset += length; current = ""; length = 0
            }
            // 极端的超长组合字符无法满足服务协议，显式交由调用方报错。
            current += value; length += units
        }
        if !current.isEmpty { result.append(.init(text: current, offsetUTF16: offset)) }
        return result
    }
    static func prefix(_ text: String, maxUTF16: Int) -> String {
        chunks(text, maxUTF16: maxUTF16).first?.text ?? ""
    }
    /// 发送前清洗（B3，2026-12-19）：后端拒绝 U+0000–0008、U+000B、U+000C、U+000E–001F、U+007F，
    /// 允许 Tab、LF、CR。清洗后的文本才是发给后端、也是证据回源的基准——
    /// 客户端对模型输出的逐字校验必须对清洗后的文本做，不能用本地原文。
    static func sanitizedForUpload(_ text: String) -> String {
        String(text.map { character -> Character in
            guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1,
                  scalar.value < 0x80 else { return character }
            let value = scalar.value
            let forbidden = value <= 0x08 || value == 0x0B || value == 0x0C || (0x0E...0x1F).contains(value) || value == 0x7F
            return forbidden ? " " : character
        })
    }
    /// 整批字节预算（B3）：按 UTF-8 字节数截断、不切断字素。批量请求里单条上限 × 条数可能远超
    /// 后端入口的总字节上限（如主题命名 v2：单条 8000 单位 × 8 条），不收口会稳定收到 413。
    static func prefixWithinBytes(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        var parts: [String] = []
        var bytes = 0
        for character in text {
            let value = String(character)
            let size = value.utf8.count
            if bytes + size > maxBytes { break }
            parts.append(value)
            bytes += size
        }
        return parts.joined()
    }
    /// 单行字段的上传收口：后端对部分字段（如主题摘要的标题）禁止任何换行与制表符，
    /// 与类别定义标题「允许换行」的规则不同。先把 CR / LF / Tab 归一为空格，再走统一收口。
    static func singleLineUploadText(_ text: String, maxUTF16: Int) -> String {
        let flattened = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        return uploadText(flattened, maxUTF16: maxUTF16)
    }
    /// 上传文本的统一收口：清洗控制字符 → 去首尾空白 → 按 UTF-16 截断不切断字素 → 再去截断留下的尾部空白
    static func uploadText(_ text: String, maxUTF16: Int) -> String {
        let cleaned = sanitizedForUpload(text).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix(cleaned, maxUTF16: maxUTF16).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func quoteMatches(_ quote: String, text: String, range: [Int]?) -> Bool {
        guard !quote.isEmpty, let range, range.count == 2, range[0] >= 0,
              range[1] > range[0], range[1] <= text.utf16.count else { return false }
        guard let lower = String.Index(utf16Offset: range[0], in: text).samePosition(in: text),
              let upper = String.Index(utf16Offset: range[1], in: text).samePosition(in: text) else { return false }
        return String(text[lower..<upper]) == quote
    }
}
