//
//  TransactionVoiceActionEngine.swift
//  Holo
//
//  通用对象语音操控框架（HoloObjectVoiceFramework）的「财务账单」插件：
//  - 纯函数规划层：支持原地改金额、改日期（昨天/前天/上周X/推迟或提前N天）、改备注、改分类、高损删除二次确认
//  - 执行层：实现 HoloObjectVoiceActionHandler，复用到财务账本长按菜单，带完整无损撤销
//

import Foundation
import CoreData

// MARK: - 财务账单修改模型

nonisolated struct TransactionVoiceMutation: Equatable, Sendable {
    var newAmount: Decimal? = nil
    var newDate: Date? = nil
    var newNote: String? = nil
    var newCategoryKeyword: String? = nil
    /// 最后一公里补齐：换账户 / 切换收支类型
    var newAccountKeyword: String? = nil
    var newType: TransactionType? = nil

    var isEmpty: Bool {
        newAmount == nil
            && newDate == nil
            && (newNote?.isEmpty ?? true)
            && (newCategoryKeyword?.isEmpty ?? true)
            && (newAccountKeyword?.isEmpty ?? true)
            && newType == nil
    }
}

nonisolated enum TransactionVoiceActionPlan: Equatable, Sendable {
    case mutate(TransactionVoiceMutation)
    case confirmDelete
    case unclear(transcript: String)
}

// MARK: - 纯函数规划引擎

nonisolated enum TransactionVoiceActionEngine {

    static func plan(
        transcript: String,
        currentDate: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TransactionVoiceActionPlan {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unclear(transcript: "") }

        // 1. 删除意图（高损操作必须二次确认）
        let deleteMarkers = ["删了", "删掉", "删除", "不要了", "取消这笔", "去掉这笔"]
        if deleteMarkers.contains(where: { trimmed.contains($0) }) {
            return .confirmDelete
        }

        var mutation = TransactionVoiceMutation()

        // 2. 改金额（「金额改成38」「改成28.5块」「其实是120元」「花了68」）
        if let amount = extractAmount(from: trimmed) {
            mutation.newAmount = amount
        }

        // 3. 改日期（「改到昨天」「改到前天」「改到今天」「提前一天」「往后挪两天」）
        if let newDate = extractDate(from: trimmed, currentDate: currentDate, now: now, calendar: calendar) {
            mutation.newDate = newDate
        }

        // 4. 改备注（「备注改成瑞幸拿铁」「名字改成公司聚餐」「改为买菜」）
        if let note = extractNote(from: trimmed) {
            mutation.newNote = note
        }

        // 5. 改分类（「分类改成餐饮」「算餐饮」「归到交通」）
        if let cat = extractCategoryKeyword(from: trimmed) {
            mutation.newCategoryKeyword = cat
        }

        // 6. 换账户（「用招行信用卡付的」「账户改成支付宝」「换到微信」）
        if let acc = extractAccountKeyword(from: trimmed) {
            mutation.newAccountKeyword = acc
        }

        // 7. 切换收支类型（「改成收入」「其实是收入」「算支出」）
        if trimmed.contains("改成收入") || trimmed.contains("改为收入") || trimmed.contains("其实是收入") || trimmed.contains("算收入") {
            mutation.newType = .income
        } else if trimmed.contains("改成支出") || trimmed.contains("改为支出") || trimmed.contains("其实是支出") || trimmed.contains("算支出") {
            mutation.newType = .expense
        }

        if !mutation.isEmpty {
            return .mutate(mutation)
        }
        return .unclear(transcript: trimmed)
    }

    private static func extractAmount(from text: String) -> Decimal? {
        // 先把常见中文口语金额归一化为阿拉伯数字（如「四十五块五」→「45.5元」）
        let normalized = normalizeChineseAmount(in: text)
        let patterns = [
            "(?:金额|钱|价格)?(?:改成|改为|是|花了|支出|收入|消费)[：:]?\\s*([0-9]+(?:\\.[0-9]{1,2})?)\\s*(?:元|块|块钱)?",
            "([0-9]+(?:\\.[0-9]{1,2})?)\\s*(?:元|块|块钱)"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
            if let match = regex.firstMatch(in: normalized, range: range),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: normalized),
               let val = Decimal(string: String(normalized[r])),
               val > 0 {
                return val
            }
        }
        return nil
    }

    private static func normalizeChineseAmount(in text: String) -> String {
        let pattern = "([零一二两三四五六七八九十百千]+)(?:块|元)([一二三四五六七八九])?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              let intRange = Range(match.range(at: 1), in: text),
              let intVal = parseChineseInteger(String(text[intRange])) else {
            return text
        }
        var replacement = "\(intVal)"
        if match.range(at: 2).location != NSNotFound,
           let decRange = Range(match.range(at: 2), in: text),
           let decVal = parseChineseInteger(String(text[decRange])) {
            replacement += ".\(decVal)"
        }
        replacement += "元"
        return regex.stringByReplacingMatches(in: text, range: match.range, withTemplate: replacement)
    }

    private static func parseChineseInteger(_ s: String) -> Int? {
        let digits: [Character: Int] = [
            "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        var total = 0
        var current = 0
        for ch in s {
            if let d = digits[ch] {
                current = d
            } else if ch == "十" {
                total += (current == 0 ? 1 : current) * 10
                current = 0
            } else if ch == "百" {
                total += (current == 0 ? 1 : current) * 100
                current = 0
            } else if ch == "千" {
                total += (current == 0 ? 1 : current) * 1000
                current = 0
            } else {
                return nil
            }
        }
        total += current
        return total > 0 ? total : nil
    }

    private static func extractDate(
        from text: String,
        currentDate: Date,
        now: Date,
        calendar: Calendar
    ) -> Date? {
        let today = calendar.startOfDay(for: now)
        if text.contains("前天") {
            return calendar.date(byAdding: .day, value: -2, to: today)
        }
        if text.contains("昨天") || text.contains("昨日") {
            return calendar.date(byAdding: .day, value: -1, to: today)
        }
        if text.contains("今天") || text.contains("今日") {
            return today
        }
        if text.contains("明天") {
            return calendar.date(byAdding: .day, value: 1, to: today)
        }
        // 复用 TaskPendingDefaults 的日期解析
        let (parsed, _) = TaskPendingDefaults.resolveDueDate(dueDateText: nil, originalInput: text)
        if let parsed {
            return parsed
        }
        return nil
    }

    private static func extractNote(from text: String) -> String? {
        let patterns = [
            "(?:把)?(?:备注|名称|名字|说明)(?:改|换)?(?:成|为|叫)[：:]?\\s*「?([^」，,。；;]{1,30})」?"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: text) {
                let s = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { return s }
            }
        }
        return nil
    }

    private static func extractAccountKeyword(from text: String) -> String? {
        let patterns = [
            "(?:用|从)「?([^」，,。；;付刷扣]{1,12})」?(?:付的|刷的|扣的|支付|付款)",
            "(?:账户|银行卡|卡)(?:改|换)(?:成|为|到)[：:]?\\s*「?([^」，,。；;]{1,12})」?"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: text) {
                let s = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { return s }
            }
        }
        return nil
    }

    private static func extractCategoryKeyword(from text: String) -> String? {
        let patterns = [
            "(?:把)?分类(?:改|换)?(?:成|为)[：:]?\\s*「?([^」，,。；;]{1,12})」?",
            "(?:算|归到|归为|属于)「?([^」，,。；;]{1,10})」?"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: text) {
                let s = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { return s }
            }
        }
        return nil
    }
}

// MARK: - 财务账单领域插件实现（接入 HoloObjectVoiceFramework）

@MainActor
final class TransactionObjectVoiceActionHandler: HoloObjectVoiceActionHandler {
    private let transactionID: UUID
    private let repository: FinanceRepository

    init(transactionID: UUID, repository: FinanceRepository = .shared) {
        self.transactionID = transactionID
        self.repository = repository
    }

    func currentDescriptor() -> HoloVoiceTargetDescriptor? {
        guard let tx = repository.findTransaction(by: transactionID) else { return nil }
        let displayTitle = tx.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? tx.note!
            : (tx.category?.name ?? String(localized: "账单"))
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        let subtitle = "¥\(tx.amountAsDecimal.formattedAsCurrency()) · \(f.string(from: tx.date))"
        return HoloVoiceTargetDescriptor(
            kind: .transaction,
            entityID: tx.id,
            title: displayTitle,
            subtitle: subtitle
        )
    }

    func handle(transcript: String) async throws -> HoloVoiceActionOutcome {
        guard let tx = repository.findTransaction(by: transactionID) else {
            return .unclear(message: String(localized: "这笔账单已不存在"), fallbackQuestion: transcript)
        }
        let plan = TransactionVoiceActionEngine.plan(transcript: transcript, currentDate: tx.date)

        switch plan {
        case .confirmDelete:
            let repo = repository
            let id = tx.id
            let amountStr = tx.amountAsDecimal.formattedAsCurrency()
            let title = tx.note?.isEmpty == false ? tx.note! : (tx.category?.name ?? String(localized: "这笔账单"))
            return .needsConfirmation(
                title: String(localized: "确定要删除「\(title) · ¥\(amountStr)」吗？"),
                message: String(localized: "删除后将同步回退账户余额。"),
                confirmTitle: String(localized: "确认删除"),
                isDestructive: true,
                onConfirm: {
                    if let current = repo.findTransaction(by: id) {
                        try await repo.deleteTransaction(current)
                    }
                    return String(localized: "已删除「\(title)」")
                }
            )

        case .mutate(let mutation):
            return try await applyMutation(mutation, on: tx, fallbackTranscript: transcript)

        case .unclear:
            // 本地规则未命中时，原地调用 Holo AI 理解复杂口语并原地改账
            if let aiMutation = await resolveWithInPlaceAI(transcript: transcript, tx: tx) {
                return try await applyMutation(aiMutation, on: tx, fallbackTranscript: transcript)
            }
            return .unclear(
                message: String(localized: "没听清要改哪项，可以说「金额改成 38」「改到昨天」「用招行卡付的」或「备注改成…」"),
                fallbackQuestion: transcript
            )
        }
    }

    private func applyMutation(
        _ mutation: TransactionVoiceMutation,
        on tx: Transaction,
        fallbackTranscript: String
    ) async throws -> HoloVoiceActionOutcome {
        let oldAmount = tx.amountAsDecimal
        let oldDate = tx.date
        let oldNote = tx.note
        let oldCategory = tx.category
        let oldAccount = tx.account
        let oldType = tx.transactionType

        var updates = TransactionUpdates()
        var parts: [String] = []

        if let newAmount = mutation.newAmount {
            updates.amount = newAmount
            parts.append("¥\(oldAmount.formattedAsCurrency()) → ¥\(newAmount.formattedAsCurrency())")
        }
        if let newDate = mutation.newDate {
            updates.date = newDate
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "M月d日"
            parts.append("日期改为 \(f.string(from: newDate))")
        }
        if let newNote = mutation.newNote {
            updates.note = newNote
            parts.append("备注改为「\(newNote)」")
        }
        if let newType = mutation.newType, newType != tx.transactionType {
            updates.type = newType
            parts.append(newType == .income ? "改为收入" : "改为支出")
        }
        if let catKeyword = mutation.newCategoryKeyword {
            if let matchedCategory = findCategory(named: catKeyword, type: mutation.newType ?? tx.transactionType) {
                updates.category = matchedCategory
                parts.append("分类改为「\(matchedCategory.name)」")
            } else {
                return .unclear(
                    message: String(localized: "未找到名为「\(catKeyword)」的分类，请确认分类名后再试"),
                    fallbackQuestion: fallbackTranscript
                )
            }
        }
        if let accKeyword = mutation.newAccountKeyword {
            if let matchedAccount = findAccount(named: accKeyword) {
                updates.account = matchedAccount
                parts.append("账户改为「\(matchedAccount.name)」")
            } else {
                return .unclear(
                    message: String(localized: "未找到名为「\(accKeyword)」的账户，请确认账户名后再试"),
                    fallbackQuestion: fallbackTranscript
                )
            }
        }

        guard !parts.isEmpty else {
            return .unclear(
                message: String(localized: "未匹配到可修改的字段，可微调文字后再试"),
                fallbackQuestion: fallbackTranscript
            )
        }

        try await repository.updateTransaction(tx, updates: updates)
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)

        let repo = repository
        let id = tx.id
        let receipt = HoloVoiceReceipt(
            title: String(localized: "已更新账单 · \(parts.joined(separator: "，"))"),
            subtitle: nil,
            suggestsNotificationSettings: false,
            undoAction: {
                guard let current = repo.findTransaction(by: id) else { return }
                let revert = TransactionUpdates(
                    amount: oldAmount,
                    type: oldType,
                    category: oldCategory,
                    account: oldAccount,
                    date: oldDate,
                    note: oldNote
                )
                try await repo.updateTransaction(current, updates: revert)
                NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
            }
        )
        return .applied(receipt)
    }

    private func findAccount(named keyword: String) -> Account? {
        let request = Account.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        guard let all = try? repository.context.fetch(request) else { return nil }
        return all.first(where: { $0.name == keyword })
            ?? all.first(where: { $0.name.localizedCaseInsensitiveContains(keyword) })
    }

    private func resolveWithInPlaceAI(
        transcript: String,
        tx: Transaction
    ) async -> TransactionVoiceMutation? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let systemPrompt = """
        你是 Holo 账单原地语音修改解析器。今天：\(f.string(from: Date()))。
        只输出一个 JSON 对象，不要任何多余文字：
        {"amount":null,"date":"YYYY-MM-DD 或 null","note":null,"category":null}
        """
        let userPrompt = "当前账单：¥\(tx.amountAsDecimal.formattedAsCurrency())，备注「\(tx.note ?? "")」，分类「\(tx.category?.name ?? "")」。用户语音：「\(transcript)」"
        guard let json = await HoloInPlaceVoiceAIResolver.requestStructuredJSON(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt
        ) else {
            return nil
        }

        var mutation = TransactionVoiceMutation()
        if let num = json["amount"] as? Double, num > 0 {
            mutation.newAmount = Decimal(num)
        } else if let str = json["amount"] as? String, let dec = Decimal(string: str), dec > 0 {
            mutation.newAmount = dec
        }
        if let dateStr = json["date"] as? String, !dateStr.isEmpty {
            let (d, _) = TaskPendingDefaults.resolveDueDate(dueDateText: dateStr, originalInput: transcript)
            mutation.newDate = d
        }
        if let note = json["note"] as? String, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            mutation.newNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let cat = json["category"] as? String, !cat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            mutation.newCategoryKeyword = cat.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return mutation.isEmpty ? nil : mutation
    }

    func makeConsultContext(question: String) -> HoloConsultContext? {
        guard let tx = repository.findTransaction(by: transactionID) else { return nil }
        return HoloConsultContext(
            kind: .transaction,
            entityID: tx.id,
            entityTitle: tx.note?.isEmpty == false ? tx.note! : (tx.category?.name ?? String(localized: "账单")),
            entityDetail: "金额 ¥\(tx.amountAsDecimal.formattedAsCurrency())",
            entityMetaText: nil,
            userQuestion: question
        )
    }

    private func findCategory(named keyword: String, type: TransactionType) -> Category? {
        let request = Category.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "deletedAt == nil"),
            NSPredicate(format: "type == %@", type.rawValue)
        ])
        guard let all = try? repository.context.fetch(request) else { return nil }
        return all.first(where: { $0.name == keyword })
            ?? all.first(where: { $0.name.localizedCaseInsensitiveContains(keyword) })
    }
}
