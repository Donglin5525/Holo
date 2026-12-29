//
//  ChatAgentFinanceAnswerGuard.swift
//  Holo
//
//  财务回答的最终出口核验（2026-12-27 财务可信度专项）。
//  任何涉及用户真实账本的金额、笔数、占比、增长、日期，在进入用户可见正文之前都必须经过这里。
//  设计立场：不依赖模型听话、不靠 Prompt、不靠第二个模型复查、不做模糊容差。
//  - 财务事实全部由程序渲染（卡片 + 程序陈述）；模型正文只允许做「定性叙述」；
//  - 正文里出现的每个财务数字，必须与本次查询程序算出的事实「精确相等」，且
//    业务含义、所属期间、所属行（日期/名称/分类）都要对得上；
//  - 表格、清单、逐行明细一律不进正文——明细只来自客户端渲染的真实账单；
//  - 对不上就整句丢弃；没有可核验事实时用程序陈述或如实澄清，绝不让未核验正文先露出来。
//  纯函数、零模型、零网络。
//

import Foundation

nonisolated enum ChatAgentFinanceAnswerGuard {

    typealias FactRecord = ChatAgentFinanceFactRecord
    typealias Scope = ChatAgentFinanceFactRecord.Scope

    enum Action: String, Equatable, Sendable {
        /// 正文与个人账本事实无关，原样通过
        case notFinance
        /// 正文已通过核验（可能剔除了个别不合规句子）
        case verified
        /// 正文整体替换为程序陈述
        case replacedByProgram
        /// 无法核验且无范围可补查，如实澄清
        case needsClarification
    }

    struct Verdict: Equatable, Sendable {
        let visibleText: String
        let action: Action
        let droppedSentences: [String]
    }

    static let clarificationText = "这个问题涉及你账本里的数字，我想先核对真实账单再回答，但暂时没法确定你指的是哪段时间、哪个分类或对象。告诉我范围（比如「这个月」「上个月的宠物」），我马上按账本原样查给你。"

    // MARK: - 入口

    /// - modelText: 模型最终正文
    /// - facts: 本轮所有本地财务查询产出的事实包（空 = 本轮没有查账）
    /// - modelSkippedLookup: 模型这一轮没有查账、由程序补查——模型正文里的「推脱 / 反问要不要查」不进正文
    static func resolve(modelText: String, facts: [FactRecord], userInput: String = "", modelSkippedLookup: Bool = false) -> Verdict {
        let original = normalized(modelText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else {
            return Verdict(visibleText: "", action: .notFinance, droppedSentences: [])
        }
        let stripped = stripStructuredLists(original)

        // 本轮没有查账：只拦截「个人财务事实声称」，其余（通用知识、闲聊）原样放行
        guard !facts.isEmpty else {
            let result = filterLines(stripped) { isPersonalFinanceClaim($0) ? "未查账的个人财务声称" : nil }
            if result.dropped.isEmpty {
                return Verdict(visibleText: stripped, action: .notFinance, droppedSentences: [])
            }
            if result.visible.isEmpty {
                return Verdict(visibleText: clarificationText, action: .needsClarification, droppedSentences: result.dropped)
            }
            return Verdict(visibleText: result.visible, action: .needsClarification, droppedSentences: result.dropped)
        }

        // 本轮查过账：有明细请求时，正文只保留完全无数字的定性叙述（明细归程序）
        let isListTurn = facts.contains(where: \.isListMode)
        let result = filterLinesAdmitting(stripped) { sentence -> SentenceAdmission in
            guard let reason = violation(in: sentence, facts: facts, isListTurn: isListTurn, userInput: userInput, modelSkippedLookup: modelSkippedLookup) else {
                return .keep(sentence)
            }
            // 近似数只丢含近似数的那一小句，其余精确的小句照常保留：
            // 「这个月实付 979.57 元，共 6 笔，日均约 37.7 元」→ 留前两小句，精确的日均由程序陈述给出
            if !isListTurn, !modelSkippedLookup, sentenceIsOnlyApproximate(sentence, reason: reason, facts: facts),
               let kept = exactClauses(of: sentence, facts: facts, userInput: userInput) {
                return .keep(kept)
            }
            return .drop(reason)
        }
        if result.visible.isEmpty {
            return Verdict(visibleText: programCaption(for: facts), action: .replacedByProgram, droppedSentences: result.dropped)
        }
        return Verdict(visibleText: result.visible, action: .verified, droppedSentences: result.dropped)
    }

    /// 逐句过滤但保留原有换行结构：每行内丢掉不合规的句子，行与行之间的关系不变
    private static func filterLines(_ text: String, _ reason: (String) -> String?) -> (visible: String, dropped: [String]) {
        filterLinesAdmitting(text) { sentence in reason(sentence).map { .drop($0) } ?? .keep(sentence) }
    }

    enum SentenceAdmission {
        /// 原样保留（或只保留其中的精确小句）
        case keep(String)
        case drop(String)
    }

    private static func filterLinesAdmitting(
        _ text: String, _ admit: (String) -> SentenceAdmission
    ) -> (visible: String, dropped: [String]) {
        var visibleLines: [String] = []
        var dropped: [String] = []
        for line in text.components(separatedBy: "\n") {
            var kept: [String] = []
            for sentence in splitSentences(line) {
                switch admit(sentence) {
                case .keep(let visible):
                    if visible != sentence { dropped.append(sentence + "  ‹近似数：只保留精确的小句›") }
                    kept.append(visible)
                case .drop(let why):
                    dropped.append(sentence + "  ‹" + why + "›")
                }
            }
            let rebuilt = kept.joined().trimmingCharacters(in: .whitespaces)
            if !rebuilt.isEmpty { visibleLines.append(rebuilt) }
        }
        return (visibleLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), dropped)
    }

    /// 小句分隔符：中文逗号、分号、非千分位英文逗号、破折号（——）。
    /// 数值保护优先于小句切分：千分位数字内部逗号（如 ¥5,579.57 / 1,659）与成对括号内部绝不切分，
    /// 根治金额被切半截（579.57）与悬空右括号截断，并修复句首破折号越界风险。
    private static let clauseSeparators: Set<Character> = ["，", ",", "；", ";"]
    private static let clauseTrims: Set<Character> = ["，", ",", "；", ";", "—", " ", "\n", "\t"]

    private static func isASCIIDigit(_ ch: Character) -> Bool {
        ch >= "0" && ch <= "9"
    }

    private static func isThousandsComma(at index: String.Index, in text: String) -> Bool {
        guard text[index] == ",", index > text.startIndex else { return false }
        let next = text.index(after: index)
        guard next < text.endIndex else { return false }
        let prev = text.index(before: index)
        return isASCIIDigit(text[prev]) && isASCIIDigit(text[next])
    }

    /// 把一句按安全小句拆开（保护千分位逗号与成对括号）；每个元素是（去掉首尾分隔符的小句正文，原小句末尾的分隔符）
    static func clauses(of sentence: String) -> [(body: String, trailing: String)] {
        var pieces: [String] = []
        var current = ""
        var parenDepth = 0
        var cursor = sentence.startIndex
        while cursor < sentence.endIndex {
            let character = sentence[cursor]
            if character == "（" || character == "(" {
                parenDepth += 1
            } else if (character == "）" || character == ")") && parenDepth > 0 {
                parenDepth -= 1
            }
            current.append(character)

            let isDoubleDash = character == "—"
                && cursor > sentence.startIndex
                && sentence[sentence.index(before: cursor)] == "—"
            let isClauseComma = character == "," && !isThousandsComma(at: cursor, in: sentence)
            let isNonCommaSeparator = character == "，" || character == "；" || character == ";"
            if parenDepth == 0 && (isNonCommaSeparator || isClauseComma || isDoubleDash) {
                pieces.append(current)
                current = ""
            }
            cursor = sentence.index(after: cursor)
        }
        if !current.isEmpty { pieces.append(current) }

        typealias ClausePiece = (body: String, trailing: String)
        var result: [ClausePiece] = []
        for piece in pieces {
            let body: String = piece.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FF0C},\u{FF1B};\u{2014} \n\t"))
            guard !body.isEmpty else { continue }
            var lastContent: String.Index = piece.startIndex
            for offset in piece.indices where !clauseTrims.contains(piece[offset]) {
                lastContent = offset
            }
            let trailing: String = lastContent < piece.index(before: piece.endIndex)
                ? String(piece[piece.index(after: lastContent)...])
                : ""
            result.append((body, trailing))
        }
        return result
    }

    /// 检查小句拼接/清理后的终态文本是否发生可见截断损坏（行首裸残缺数字、未闭合括号）
    private static func hasVisibleCorruption(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.range(of: #"^\d{1,3}(?:\.\d{1,2})?[，,；;。]"#, options: .regularExpression) != nil {
            return true
        }
        let openCN = trimmed.filter { $0 == "（" }.count
        let closeCN = trimmed.filter { $0 == "）" }.count
        let openEN = trimmed.filter { $0 == "(" }.count
        let closeEN = trimmed.filter { $0 == ")" }.count
        if closeCN != openCN || closeEN != openEN {
            return true
        }
        return false
    }

    /// 这句话被拦，是不是只因为它把某个真实数字说成了约数（「实付 979.57 元，共 6 笔，日均约 37.7 元」）。
    /// 判定：句中确有近似说法，且每个对不上的金额都是某个已登记金额按模型说法的精度四舍五入的结果
    /// （37.7 是 37.68 取一位小数，980 是 979.57 取整）。凭空的数字不算，照旧整句丢弃。
    private static func sentenceIsOnlyApproximate(_ sentence: String, reason: String, facts: [FactRecord]) -> Bool {
        if reason.hasPrefix("近似数") { return true }
        guard reason.hasPrefix("金额无来源"), hasSoftApproximation(sentence) || hasHardApproximation(sentence) else { return false }
        let tokens = facts.flatMap(\.tokens)
        let unbacked = extractMentions(sentence).filter { mention in
            mention.kind == .amount && !tokens.contains { tokenMatches(mention, $0) }
        }
        guard !unbacked.isEmpty else { return false }
        return unbacked.allSatisfy { mention in
            let text = FinanceFactMoney.plain(mention.value)
            let scale: Int = text.contains(".") ? text.distance(from: text.index(after: text.index(of: ".")!), to: text.endIndex) : 0
            return tokens.contains { token in
                token.kind == .amount && FinanceFactMoney.rounded(token.value, scale: scale) == mention.value
            }
        }
    }

    /// 一句话因为近似数被拦时，逐小句单独核验，只留完全通过的部分。
    /// 期间、主体、日期—金额的核对都在小句内部完成；拆开后任何一项对不上，这一小句照样不保留。
    /// 一个小句都留不下时返回 nil（整句丢弃）。
    private static func exactClauses(of sentence: String, facts: [FactRecord], userInput: String) -> String? {
        let pieces = clauses(of: sentence)
        guard pieces.count >= 2 else { return nil }
        var kept: [String] = []
        for piece in pieces where violation(in: piece.body, facts: facts, isListTurn: false, userInput: userInput) == nil {
            kept.append(piece.body + piece.trailing)
        }
        guard !kept.isEmpty else { return nil }
        var joined = kept.joined()
        // 最后一小句原本以逗号收尾（后面的近似数小句被拿掉了）：补成句号，不留悬空的逗号
        if let last = joined.last, clauseSeparators.contains(last) {
            joined.removeLast()
            if joined.last != "。" { joined.append("。") }
        }
        // 终态完整性自检：若拼接后仍存在行首残缺数字或未闭合括号，宁可整句丢弃（退回程序陈述），绝不交付残缺句
        if hasVisibleCorruption(joined) {
            return nil
        }
        return joined
    }

    static func programCaption(for facts: [FactRecord]) -> String {
        let captions = facts.map(\.programCaption).filter { !$0.isEmpty }
        return captions.isEmpty ? clarificationText : captions.joined(separator: "\n")
    }

    // MARK: - 逐句核验（本轮有事实包）。返回 nil = 通过，否则返回不通过原因。

    static func violation(in sentence: String, facts: [FactRecord], isListTurn: Bool, userInput: String = "", modelSkippedLookup: Bool = false) -> String? {
        let sentence = normalized(sentence)
        let tokens = facts.flatMap(\.tokens)
        let rows = facts.flatMap(\.rows)

        // 模型没查账、程序已代查：「我不能凭印象写，要不我现在查一下？」这类推脱 / 反问句不进正文，
        // 否则用户看到的是「要不要我查」，而下面其实已经是查好的结果
        if modelSkippedLookup, isRefusalOrOfferToLookUp(sentence) {
            return "模型未查账时的推脱句（程序已代查）"
        }

        // 明细请求：任何带数字/日期的句子都不进正文
        if isListTurn, (containsAnyNumeral(sentence) || containsDate(sentence)) {
            return "明细由程序渲染，正文不复述"
        }

        if hasHardApproximation(sentence) {
            return "近似数（程序只给精确值）"
        }

        let mentions = extractMentions(sentence)

        // 1. 每个数字都要在事实包里有对应（金额：精确到分；计数：精确；占比：展示位四舍五入）
        for mention in mentions where !tokens.contains(where: { tokenMatches(mention, $0) }) {
            switch mention.kind {
            case .amount: return "金额无来源 \(FinanceFactMoney.plain(mention.value))"
            case .percent: return "占比无来源 \(FinanceFactMoney.plain(mention.value))%"
            case .count: return "计数无来源 \(FinanceFactMoney.plain(mention.value))"
            }
        }

        // 1b. 软性近似：句中每个数字都必须精确等于某个事实（占比允许展示位舍入），否则按近似数拦
        if hasSoftApproximation(sentence) {
            for mention in mentions {
                let exact = tokens.contains { token in
                    switch mention.kind {
                    case .amount: return token.kind != .percent && token.value == mention.value
                    case .percent: return token.kind == .percent && abs(token.value - mention.value) < percentTolerance
                    case .count: return token.kind == .count && token.value == mention.value
                    }
                }
                if !exact { return "近似数（程序只给精确值）" }
            }
        }

        // 1c. 金额业务角色核验（12A P0-2 架构升级：净额默认 + 原价/退款白名单豁免原则）：
        //     当事实包存在明确角色区分时，仅显式标明「原价/退款前」才允许引用纯原价，仅显式标明「退款/退回」才允许引用纯退款；
        //     算式等式句（含 + 与 =，如「¥316 + ¥1,343 = ¥1,659」）属于恒等式拆解，不强行按 .net 拦截；
        //     其余一切未标明原价/退款的支出表述（无论写成「自掏腰包」「扣除退款后一共支付了」「由我承担」「减掉退款后是」等）
        //     全部默认按 .net（实付）核验，彻底堵死近义词绕过。
        let hasRefundInFacts = tokens.contains { $0.role == .refund }
        let isArithmeticEquation = sentence.contains("=") && (sentence.contains("+") || sentence.contains("-") || sentence.contains("−"))
        for mention in mentions where mention.kind == .amount {
            let explicitRole = inferAmountRole(for: mention, in: sentence)
            let matchedTokens = tokens.filter { tokenMatches(mention, $0) }
            let hasExplicitRoles = matchedTokens.contains { $0.role != .unspecified }
            guard hasExplicitRoles else { continue }

            let effectiveRole: FactRecord.AmountRole?
            if let explicitRole {
                effectiveRole = explicitRole
            } else if hasRefundInFacts && !isArithmeticEquation {
                // 白名单豁免之外，且该金额并非中性/派生指标（日均/差额/收入/余额/转账）时，默认按实付 .net 核验
                let isNeutralOrDerived = matchedTokens.contains {
                    [.income, .transfer, .balance, .dailyAverage, .delta].contains($0.role)
                }
                effectiveRole = isNeutralOrDerived ? nil : .net
            } else {
                effectiveRole = nil
            }
            if let expectedRole = effectiveRole {
                let roleMatches = matchedTokens.contains { $0.role == expectedRole }
                if !roleMatches {
                    return "金额角色错绑（\(expectedRole.rawValue)）"
                }
            }
        }

        // 2. 日期：必须是本次查询覆盖的行，或落在本次查过的范围内
        let dateMentions = extractDates(sentence)
        // 范围写法的两端（「12月1日–26日」的 1 日与 26 日）算查过的范围，不拿来绑定金额
        let bindingDates = dateMentions.filter { !$0.isRangeBound }
        let rowsByDate = Set(rows.filter { row in bindingDates.contains { $0.matches(row: row) } }.map(\.id))
        let hitsAnyRow = !rowsByDate.isEmpty
        for date in dateMentions {
            let hitsRow = hitsAnyRow
            let hitsScope: Bool = {
                if let month = date.month { return facts.coversDate(month: month, day: date.day, year: date.year) }
                if let day = date.day { return facts.coversDay(day) }
                return false
            }()
            if !hitsRow && !hitsScope { return "日期无来源 \(date.text)" }
        }
        // 点名了一个具体日期、那天却没有账单，而句中的金额都是某一笔的数 → 金额不可能是那天的
        if dateMentions.count == 1, let onlyDate = dateMentions.first, onlyDate.day != nil, !onlyDate.isRangeBound,
           rowsByDate.isEmpty, !isIncomeOnlySentence(sentence) {
            // 该日期没有账单，而句中的某个金额又是某一笔账单的数（「12月20日消费了 ¥1343」）→ 不可能是那天的；
            // 整个范围的合计（「12月1日到今天实付 ¥979.57」）不在此列
            let matchesSomeRow = mentions.contains { mention in
                guard mention.kind == .amount else { return false }
                return tokens.contains { matchesAmount(mention.value, $0) && $0.rowID != nil }
            }
            if matchesSomeRow { return "该日期没有账单（\(onlyDate.text)）" }
        }

        // 3. 错绑：同一小句里「日期属于 A 行、金额属于 B 行」→ 拦。
        //    日期只绑定本小句的金额；某个小句只有日期没有金额时（「12月12日，」），日期顺延绑定紧接的下一小句。
        //    更后面的小句各算各的：「到 12 月 26 日为止，餐饮实付 ¥600，其中治疗原价 ¥1,659」不是错绑
        var carriedDates: [DateMention] = []
        for piece in clauses(of: sentence) {
            let ownDates = extractDates(piece.body).filter { !$0.isRangeBound }
            let bindingDates = ownDates + carriedDates
            let mentionsInClause = extractMentions(piece.body)
            carriedDates = ownDates.isEmpty ? [] : (mentionsInClause.contains { $0.kind == .amount } ? [] : ownDates)
            let rowsByDate = Set(rows.filter { row in bindingDates.contains { $0.matches(row: row) } }.map(\.id))
            guard !rowsByDate.isEmpty else { continue }
            for mention in mentionsInClause where mention.kind == .amount {
                let expectedRole = inferAmountRole(for: mention, in: piece.body)
                let matchingRowTokens = tokens.filter { token in
                    matchesAmount(mention.value, token) && token.rowID != nil
                }
                let ids = Set(matchingRowTokens.compactMap(\.rowID))
                if !ids.isEmpty && ids.isDisjoint(with: rowsByDate) {
                    return "金额与日期错绑"
                }
                if let expectedRole, !matchingRowTokens.isEmpty {
                    let rowMatchedTokens = matchingRowTokens.filter { token in
                        guard let rid = token.rowID else { return false }
                        return rowsByDate.contains(rid)
                    }
                    if !rowMatchedTokens.isEmpty,
                       rowMatchedTokens.contains(where: { $0.role != .unspecified }),
                       !rowMatchedTokens.contains(where: { $0.role == expectedRole }) {
                        return "日期行金额角色错绑（\(expectedRole.rawValue)）"
                    }
                }
            }
        }

        // 4. 期间：正文点名的期间必须是本次查过的，且数字必须属于那一段时间
        switch periodRequirement(in: sentence, facts: facts) {
        case .unqueried:
            if mentions.contains(where: { $0.kind != .count }) {
                return "期间不在本次查询范围"
            }
        case .required(let allowed):
            for mention in mentions where mention.kind != .count {
                let scopes = Set(tokens.filter { tokenMatches(mention, $0) }.map(\.scope))
                if !scopes.isEmpty, !scopes.contains(.neutral), scopes.isDisjoint(with: allowed) {
                    return "期间错绑"
                }
            }
        case .unspecified:
            break
        }

        // 5. 主体错绑：金额附近点了某个分类/对象/商品/备注的名字，这个金额就必须是它的。
        //    当句中使用「分别」（如「眼药水和处方粮分别实付 45 元和 212 元」），按实体出现顺序与金额出现顺序做 1:1 位置配对核验，
        //    既放行正确顺序，又精准拦截对调（212 元和 45 元）。
        let names = knownNames(tokens: tokens, rows: rows, vocabulary: facts.flatMap(\.vocabulary))
        let amountMentions = deduplicatedAmountMentions(mentions.filter { $0.kind == .amount }, in: sentence)
        if sentence.contains("分别"), amountMentions.count >= 2 {
            let orderedSubjects = orderedSubjectsInSentence(sentence, names: names)
            if orderedSubjects.count >= 2, orderedSubjects.count == amountMentions.count {
                for (subject, mention) in zip(orderedSubjects, amountMentions) {
                    let owners = ownersForAmount(mention.value, tokens: tokens, rows: rows)
                    if owners.isEmpty || !hasOwner(owners, matching: [subject]) {
                        return "主体错绑（分别顺序不符：\(subject)）"
                    }
                }
            } else {
                // 非标准 1:1 分别句回落常规逐金额校验
                for mention in amountMentions {
                    let nearby = subjects(in: localWindow(of: mention, in: sentence), names: names)
                    if nearby.isEmpty { continue }
                    let owners = ownersForAmount(mention.value, tokens: tokens, rows: rows)
                    if owners.isEmpty || !hasOwner(owners, matching: nearby) { return "主体错绑" }
                }
            }
        } else {
            let distributes = names.count >= 2 && sentence.contains("各")
            for mention in amountMentions {
                let nearby = subjects(in: localWindow(of: mention, in: sentence), names: names)
                if nearby.isEmpty { continue }
                let owners = ownersForAmount(mention.value, tokens: tokens, rows: rows)
                if owners.isEmpty || !hasOwner(owners, matching: nearby) { return "主体错绑" }
                if distributes && !nearby.allSatisfy({ subject in hasOwner(owners, matching: [subject]) }) {
                    return "主体错绑（各/分别）"
                }
            }
        }

        // 6. 与事实矛盾：「没看到 / 没查到任何记录」——本轮明明查到了消费，这句话不能放行
        if facts.contains(where: { $0.recordCount > 0 }),
           sentence.range(of: emptinessPattern, options: .regularExpression) != nil {
            return "与事实矛盾（说没有记录）"
        }

        // 7. 引号 / 加粗里点名的商品、商户、对象，必须真实存在（账本词表、本轮行或用户原话）；
        //    「皇家猫粮」这种凭空点名即便不带数字，也不进正文
        // 本次查询点名的对象 / 分类 / 账户 / 商家 / 商品，以及每一行所属的分类，同样是「账本里有的」：
        // 模型复述「宠物」「小石头」不该被当成凭空点名（追问「上个月呢」时用户这句里并没有这些词）
        var known = facts.flatMap(\.vocabulary) + rows.map(\.title) + rows.flatMap(\.tags) + [userInput]
        known += rows.map(\.category)
        known += facts.flatMap { fact in
            [fact.scope.keyword, fact.scope.category, fact.scope.account, fact.scope.merchant, fact.scope.itemKeyword].compactMap { $0 }
        }
        for quoted in quotedNames(in: sentence)
        where !genericQuotedTerms.contains(where: { quoted.contains($0) })
            && !known.contains(where: { $0.contains(quoted) }) {
            return "点名了账本里没有的东西「\(quoted)」"
        }
        return nil
    }

    /// 金额所在的那个小句（到上一个 / 下一个分句符号为止，向前最多 18 字、向后最多 8 字）：
    /// 主体归属只看这里点了谁（「外套退了 300 后净花 500，买菜花了 88.8」两小句各有各的主体）
    private static let clauseDelimiters: Set<Character> = ["，", "。", "；", "！", "？", ":", "：", ",", ";", "、", "\n"]

    private static func localWindow(of mention: Mention, in sentence: String) -> String {
        guard let range = mention.range else { return sentence }
        var lower = range.lowerBound
        var steps = 0
        while steps < 18, lower > sentence.startIndex {
            let previous = sentence.index(before: lower)
            if clauseDelimiters.contains(sentence[previous]) && !isThousandsComma(at: previous, in: sentence) { break }
            lower = previous
            steps += 1
        }
        var upper = range.upperBound
        steps = 0
        while steps < 8, upper < sentence.endIndex {
            if clauseDelimiters.contains(sentence[upper]) && !isThousandsComma(at: upper, in: sentence) { break }
            upper = sentence.index(after: upper)
            steps += 1
        }
        return String(sentence[lower..<upper])
    }

    /// 根据金额紧邻前文与后文（不跨非千分位分句标点，前 26 字、后 10 字）推断正文宣称的财务业务角色（实付 / 原价 / 退款）。
    /// 支持后置角色（「316元由我承担」「1343元退回」）与「原价减掉退款后是 X」（X 为 .net）。
    private static func inferAmountRole(for mention: Mention, in sentence: String) -> FactRecord.AmountRole? {
        guard let range = mention.range else { return nil }
        // 某些提取规则（如「退款 ¥1,343」）的 whole range 包含前缀动词；将边界对齐到金额首个数字之前，确保前文能看到完整角色词
        let digitStart = sentence[range].firstIndex(where: { isASCIIDigit($0) }) ?? range.lowerBound
        var lower = digitStart
        var steps = 0
        while steps < 26, lower > sentence.startIndex {
            let previous = sentence.index(before: lower)
            if clauseDelimiters.contains(sentence[previous]) && !isThousandsComma(at: previous, in: sentence) { break }
            lower = previous
            steps += 1
        }
        var upper = range.upperBound
        steps = 0
        while steps < 10, upper < sentence.endIndex {
            if clauseDelimiters.contains(sentence[upper]) && !isThousandsComma(at: upper, in: sentence) { break }
            upper = sentence.index(after: upper)
            steps += 1
        }
        let prefix = String(sentence[lower..<digitStart])
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .trimmingCharacters(in: .whitespaces)
        let suffix = String(sentence[range.upperBound..<upper]).trimmingCharacters(in: .whitespaces)

        // 后置角色优先（「316元由我承担」「1343元退回」，兼容裸数字匹配后紧跟「元/块」单位）
        if suffix.range(of: #"^(?:元|块钱|块)?\s*(?:由我承担|自付|实付|净付)"#, options: .regularExpression) != nil { return .net }
        if suffix.range(of: #"^(?:元|块钱|块)?\s*(?:退回|退款|已退|退还|返还)"#, options: .regularExpression) != nil { return .refund }
        if suffix.range(of: #"^(?:元|块钱|块)?\s*(?:原价|退款前)"#, options: .regularExpression) != nil { return .gross }

        guard !prefix.isEmpty else { return nil }
        // 「原价减掉退款后是 X」「扣除退款后一共支付了 X」→ X 必然是 .net，不被前面「原价/退款」抢走
        if prefix.range(of: #"(?:减掉|扣除|扣完|减去)退款后[^，,。；;]{0,12}$"#, options: .regularExpression) != nil {
            return .net
        }

        let patterns: [(FactRecord.AmountRole, String, Int)] = [
            (.net, #"(?:(?:退款后|扣完?退款后|扣除退款后|折后)(?:[^，,。；;]{0,8}?))?(?:实付|净付|净支出|实际支出|实际付了?|实际自付|只?自付了?|自掏腰包|一共支付了?|支付了?|净花了?|实际花了?|最终支出|最终花了?|实际承担|净消费|net\s+spend|actually\s+spent|actually\s+paid|net\s+paid|final\s+spend)(?:\s*(?:金额)?(?:为|是|共|合计|约))?"#, 4),
            (.gross, #"(?:原价|退款前|退前|原始金额|原始支出|原本|未退款前|before\s+refund|gross(?:\s+amount)?|original\s+price)(?:[^，,。；;]{0,6}?)(?:花了?|支出|消费|共计?|合计|为|是|约)?"#, 3),
            (.refund, #"(?:退款(?!前|后)|退回|退了|已退|退还|退单|返还|退款拿回|refunded|refund)(?:\s*(?:金额)?(?:为|是|共|合计|约))?"#, 2),
            (.net, #"(?:一共花了?|总共花了?|花了|花费|支出|消费|spent)(?:\s*(?:为|是|共|合计|约))?"#, 1),
        ]

        var best: (role: FactRecord.AmountRole, endOffset: Int, priority: Int)? = nil
        let ns = prefix as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        for (role, pattern, priority) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let matches = regex.matches(in: prefix, range: fullRange)
            guard let last = matches.last else { continue }
            let endOffset = last.range.location + last.range.length
            let tail = ns.substring(from: endOffset).trimmingCharacters(in: .whitespaces)
            guard tail.count <= 6, tail.rangeOfCharacter(from: .decimalDigits) == nil, !tail.contains("）"), !tail.contains(")") else { continue }
            if let current = best {
                if abs(endOffset - current.endOffset) <= 4 {
                    if priority > current.priority { best = (role, endOffset, priority) }
                } else if endOffset > current.endOffset {
                    best = (role, endOffset, priority)
                }
            } else {
                best = (role, endOffset, priority)
            }
        }
        return best?.role
    }

    private static func ownersForAmount(_ value: Decimal, tokens: [FactRecord.Token], rows: [FactRecord.RowBinding]) -> Set<String> {
        Set(tokens.filter { matchesAmount(value, $0) }.flatMap { token -> [String] in
            var parts = token.subject.map { $0.components(separatedBy: "/") } ?? []
            if let rowID = token.rowID, let row = rows.first(where: { $0.id == rowID }) {
                parts.append(row.title)
                parts.append(contentsOf: row.category.components(separatedBy: "/"))
                parts.append(contentsOf: row.tags)
            }
            return parts
        })
    }

    private static func orderedSubjectsInSentence(_ sentence: String, names: Set<String>) -> [String] {
        var hits: [(name: String, lower: String.Index)] = []
        let sortedNames = names.sorted { $0.count > $1.count }
        for name in sortedNames {
            if let range = sentence.range(of: name) {
                let overlaps = hits.contains { existing in
                    range.lowerBound >= existing.lower && range.lowerBound < sentence.index(existing.lower, offsetBy: existing.name.count, limitedBy: sentence.endIndex) ?? sentence.endIndex
                }
                if !overlaps { hits.append((name, range.lowerBound)) }
            }
        }
        return hits.sorted { $0.lower < $1.lower }.map(\.name)
    }

    /// 去除多个提取正则对同一金额的重叠命中（如「212元」与裸「212」），按句中出现顺序返回唯一金额列表
    private static func deduplicatedAmountMentions(_ list: [Mention], in sentence: String) -> [Mention] {
        let sorted = list.sorted { lhs, rhs in
            let lStart = lhs.range?.lowerBound ?? sentence.startIndex
            let rStart = rhs.range?.lowerBound ?? sentence.startIndex
            if lStart != rStart { return lStart < rStart }
            let lEnd = lhs.range?.upperBound ?? sentence.startIndex
            let rEnd = rhs.range?.upperBound ?? sentence.startIndex
            return lEnd > rEnd
        }
        var out: [Mention] = []
        for m in sorted {
            guard let r = m.range else { out.append(m); continue }
            let overlaps = out.contains { existing in
                guard let er = existing.range else { return false }
                return r.overlaps(er)
            }
            if !overlaps { out.append(m) }
        }
        return out
    }

    private static func isIncomeOnlySentence(_ sentence: String) -> Bool {
        sentence.contains("收入") && !sentence.contains("支出") && !sentence.contains("花") && !sentence.contains("消费")
    }


    // MARK: - 无事实包时：个人财务声称识别

    private static let currencyPattern = #"[¥￥]\s*[0-9零一二两三四五六七八九十百千万]|[0-9][0-9,]*(?:\.[0-9]+)?\s*(?:万|千)?\s*(?:元|块钱|块|人民币)(?![a-zA-Z])|[零一二两三四五六七八九十百千万]+(?:元|块钱|块)"#
    private static let growthPattern = #"[0-9]+(?:\.[0-9]+)?\s*%|百分之[零一二两三四五六七八九十0-9.]+|[零一二两三四五六七八九十]+(?:倍|成)"#
    private static let financeNouns = [
        "支出", "消费", "花了", "花的", "花费", "花销", "开销", "收入", "退款", "退了", "退回", "已退", "退还",
        "预算", "余额", "账单", "账本", "记账", "入账", "存款", "结余", "房贷", "房租", "转账", "总额", "合计",
    ]
    private static let financeVerbs = ["花了", "消费", "支出", "收入", "退款", "退了", "退回", "付了", "买了", "存了", "转了", "记了", "扣了", "省了"]
    // 只收带账本语境的词：裸「多少钱」会把「这本书多少钱」也当成问账（真模型回归实锤）
    private static let financeQuestionWords = ["花了多少", "消费", "支出", "收入", "退款", "预算", "余额", "明细", "账单", "账本", "花了"]

    /// 全角数字 / 全角货币符号归一化：否则「２３２３元」能绕过所有数字规则
    static func normalized(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xFF10...0xFF19: // ０-９
                out.append(Unicode.Scalar(scalar.value - 0xFF10 + 0x30) ?? scalar)
            case 0xFF05: out.append("%")
            case 0xFFE5: out.append("¥")
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    static func isPersonalFinanceClaim(_ sentence: String) -> Bool {
        let sentence = normalized(sentence)
        let hasMoney = sentence.range(of: currencyPattern, options: .regularExpression) != nil
        let hasGrowth = sentence.range(of: growthPattern, options: .regularExpression) != nil
        guard hasMoney || hasGrowth else { return false }
        let hasNoun = financeNouns.contains { sentence.contains($0) }
        let hasVerb = financeVerbs.contains { sentence.contains($0) }
        let hasYou = sentence.contains("你") || sentence.contains("您")
        if hasGrowth { return hasNoun }
        return hasNoun || (hasYou && hasVerb)
    }

    /// 整段正文是否包含个人财务事实声称（供运行时决定是否本地补查）
    static func looksLikePersonalFinanceClaim(_ text: String) -> Bool {
        splitSentences(stripStructuredLists(text)).contains { isPersonalFinanceClaim($0) }
    }

    /// 模型没查账时的推脱 / 反问：「我不能凭印象写」「要不我现在查一下？」
    static func isRefusalOrOfferToLookUp(_ sentence: String) -> Bool {
        sentence.range(
            of: #"不能凭|凭印象|没有查过|没有查询|没法直接|无法直接|不能直接写|不能直接给|手上没有|没有现成|没有相关的?(数据|信息|记录)|要不要我|要不我|需要我帮|需要我去|我可以帮你查|我先帮你查|我帮你查|我来查|我现在.*查|现在帮你|查一下再|查过再|先查一下|先去查|去查一下|查了才|查了再"#,
            options: .regularExpression
        ) != nil
    }

    /// 用户原话是否在问自己的账（粗判，仅用于决定是否补查，不作任何事实结论）
    static func userInputTouchesFinance(_ input: String) -> Bool {
        financeQuestionWords.contains { input.contains($0) }
    }

    // MARK: - 结构化清单 / 表格一律不进正文

    static func stripStructuredLists(_ text: String) -> String {
        var kept: [String] = []
        var inCodeFence = false
        var skippingTable = false
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                inCodeFence.toggle()
                skippingTable = false
                continue
            }
            if inCodeFence { continue }
            // 真模型实测：会用「支出 | 11月 | 12月」这种不带首尾竖线的画法绕拦截——只要行里有竖线就当表格
            let isTableLine = line.contains("|")
            let isBullet = line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ")
                || line.range(of: #"^\d+[.、)]\s*"#, options: .regularExpression) != nil
            if isTableLine || isBullet {
                // 剥离列表时，若上一保留行是悬空冒号引导句（如「这个月有两笔：」「按类别拆开：」），顺手清理末尾引导句，避免正文留下空洞冒号
                if !skippingTable, let last = kept.last {
                    let cleanedPrev = stripTrailingListIntro(last)
                    if cleanedPrev.isEmpty {
                        kept.removeLast()
                    } else if cleanedPrev != last {
                        kept[kept.count - 1] = cleanedPrev
                    }
                }
                skippingTable = true
                continue
            }
            if skippingTable, line.isEmpty {
                skippingTable = false
                continue
            }
            skippingTable = false
            kept.append(rawLine)
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 剥离列表上方残留的「含具体笔数的悬空冒号短句」（如「...净额。这个月有两笔：」→「...净额。」）；
    /// 保留「好的，明细如下：」「总结一下：」等通用引导语（下方会承接程序陈述或明细卡片）。
    private static func stripTrailingListIntro(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("：") || trimmed.hasSuffix(":") else { return line }
        let parts = splitSentences(trimmed)
        guard let lastPart = parts.last,
              lastPart.range(of: #"有\s*(?:[一二两三四五六七八九十百]+|\d+)\s*(?:笔|条|项)[：:]$"#, options: .regularExpression) != nil else {
            return line
        }
        let keptParts = parts.dropLast()
        return keptParts.joined().trimmingCharacters(in: .whitespaces)
    }

    // MARK: - 近似数
    // 财务金额只认精确值（红线：金额误差 0 分）。「约 / 大约 / 接近 + 数字」「1300 多元」「一半」「翻倍」
    // 一律不进正文——哪怕近似值碰巧接近某个事实，也由程序陈述给出精确数字。

    private static let approximateBefore = #"(?:大约|接近|差不多|大概|近乎|将近|超过|不到|至少|至多|不少于|不下于|近|约)\s*[¥￥]?\s*[0-9零一二两三四五六七八九十百千万]"#
    private static let approximateScopeException = #"近\s*[0-9]+\s*(?:天|日|周|个月|月|年|小时)"#
    // 「数字+」只认紧贴的「1600+」；「¥528.57 + 医疗 ¥451」是模型在做加法，不是约数（真模型评测第七轮实锤）
    private static let approximateAfter = #"[0-9]\s*(?:多|几|来|左右|上下|出头)(?=\s*(?:元|块钱|块|万|笔|次|天|成|倍|%|钱))|[0-9]\+(?!\s*[0-9¥￥])|[零一二两三四五六七八九十百千万]+\s*(?:多|几|来|左右|上下|出头)"#
    private static let approximateFraction = #"(?:一半|半数|过半|大半|小半|[一二两三四五六七八九十]分之[一二两三四五六七八九十]|绝大多数|大部分|多数)"#
    /// 不带数字的增长说法：翻了一番 / 翻倍 / 翻番 / 腰斩——同样无法核验
    private static let verbalGrowthPattern = #"翻了?(?:一|两|三)?[番倍]|翻番|翻倍|腰斩|对折"#

    /// 硬性近似：带单位的约数、分数、口头倍数、「数字+」——无论如何不进正文
    static func hasHardApproximation(_ sentence: String) -> Bool {
        sentence.range(of: approximateAfter, options: .regularExpression) != nil
            || sentence.range(of: approximateFraction, options: .regularExpression) != nil
            || sentence.range(of: verbalGrowthPattern, options: .regularExpression) != nil
    }

    /// 软性近似：「约 / 大概 / 接近 + 数字」。数字本身精确相等时放行（「日均大概 37.68」），否则拦
    static func hasSoftApproximation(_ sentence: String) -> Bool {
        let masked = sentence.replacingOccurrences(of: approximateScopeException, with: " ", options: .regularExpression)
        return masked.range(of: approximateBefore, options: .regularExpression) != nil
    }


    // MARK: - 文本数字提取

    enum MentionKind { case amount, percent, count }

    struct Mention: Equatable {
        let kind: MentionKind
        let value: Decimal
        /// 在句中的位置：主体归属只看金额附近点了谁
        var range: Range<String.Index>? = nil
    }

    static func extractMentions(_ sentence: String) -> [Mention] {
        var out: [Mention] = []
        // ¥ 金额
        forEachMatch(sentence, pattern: #"[¥￥]\s*([0-9][0-9,]*(?:\.[0-9]+)?)\s*(万|千|k|K)?"#) { raw, unit, range in
            if let value = parseArabic(raw, unit: unit) { out.append(Mention(kind: .amount, value: value, range: range)) }
        }
        // 数字 + 元/块（排除「一名」「3 个月份」这类非金额）
        forEachMatch(sentence, pattern: #"(?<![0-9.])([0-9][0-9,]*(?:\.[0-9]+)?)\s*(万|千)?\s*(?:元|块钱|块)(?![a-zA-Z])"#) { raw, unit, range in
            if let value = parseArabic(raw, unit: unit) { out.append(Mention(kind: .amount, value: value, range: range)) }
        }
        // 财务动词后裸数字（「花了 2323」）
        forEachMatch(sentence, pattern: #"(?:花了?|消费|支出|收入|退款|退了|付了|共计?|合计|总共)\s*[¥￥]?\s*([0-9][0-9,]*(?:\.[0-9]+)?)(?![0-9年月日天次笔个%.])"#) { raw, _, range in
            if let value = parseArabic(raw, unit: nil) { out.append(Mention(kind: .amount, value: value, range: range)) }
        }
        // 裸的千 / k（「花了 2.3k」）
        forEachMatch(sentence, pattern: #"(?<![0-9.A-Za-z])([0-9]+(?:\.[0-9]+)?)\s*(千|k|K)(?![A-Za-z])"#) { raw, unit, range in
            if let value = parseArabic(raw, unit: unit) { out.append(Mention(kind: .amount, value: value, range: range)) }
        }
        // 中文数字（含大写）+ 元/块/圆/RMB
        forEachMatch(sentence, pattern: #"([零一二两三四五六七八九十百千万壹贰叁肆伍陆柒捌玖拾佰仟]+)\s*(?:元|块钱|块|圆|RMB|rmb)"#) { raw, _, range in
            if let value = parseChineseNumber(raw) { out.append(Mention(kind: .amount, value: value, range: range)) }
        }
        // 裸「1.5万」（后面不接汉字，排除「1.5 万人 / 万公里」）
        forEachMatch(sentence, pattern: #"(?<![0-9.])([0-9]+(?:\.[0-9]+)?)\s*万(?![\p{Han}])"#) { raw, _, range in
            if let value = parseArabic(raw, unit: "万") { out.append(Mention(kind: .amount, value: value, range: range)) }
        }
        // 裸的 3 位以上整数（「账面看着只有 451」「到过 1600+」）：财务问答里按金额核，不给「1600+」这种模糊说法留口子。
        // 前后都不能紧邻数字、逗号或小数点——否则「¥1,343」会被切成「343」、「979.57」被切成「979」
        forEachMatch(sentence, pattern: #"(?<![0-9,.])([0-9]{3,})(?![0-9,.])"#) { raw, _, range in
            if let value = parseArabic(raw, unit: nil) { out.append(Mention(kind: .amount, value: value, range: range)) }
        }
        // 百分比
        forEachMatch(sentence, pattern: #"(?<![0-9.])([0-9]+(?:\.[0-9]+)?)\s*%"#) { raw, _, range in
            if let value = Decimal(string: raw) { out.append(Mention(kind: .percent, value: value, range: range)) }
        }
        forEachMatch(sentence, pattern: #"百分之([零一二两三四五六七八九十百0-9.]+)"#) { raw, _, range in
            if let value = parseChineseNumber(raw) { out.append(Mention(kind: .percent, value: value, range: range)) }
        }
        forEachMatch(sentence, pattern: #"([零一二两三四五六七八九十]+)\s*(倍|成)"#) { raw, unit, range in
            if let value = parseChineseNumber(raw) {
                // 「两倍」=200%、「三成」=30%
                out.append(Mention(kind: .percent, value: unit == "成" ? value * 10 : value * 100, range: range))
            }
        }
        // 计数：数字 + 笔/次/天/个/件/条/张/款/项/回
        // 「近 7 天 / 这 3 天 / 每周」是范围说法，不是计数
        forEachMatch(sentence, pattern: #"(?<![0-9.%])(?<![近这那每前后上下]\s{0,2})([0-9]+)\s*(?:笔|次|天|个|件|条|张|款|项|回)(?![a-zA-Z])"#) { raw, _, range in
            if let value = Decimal(string: raw) { out.append(Mention(kind: .count, value: value, range: range)) }
        }
        return out
    }

    private static func forEachMatch(_ text: String, pattern: String, _ body: (String, String?, Range<String.Index>) -> Void) {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 2 else { continue }
            let first = ns.substring(with: match.range(at: 1))
            let second = match.numberOfRanges >= 3 && match.range(at: 2).location != NSNotFound
                ? ns.substring(with: match.range(at: 2)) : nil
            let whole = match.range
            let lower = Range(whole, in: text)?.lowerBound ?? text.startIndex
            let upper = Range(whole, in: text)?.upperBound ?? text.endIndex
            body(first, second, lower..<upper)
        }
    }

    static func parseArabic(_ raw: String, unit: String?) -> Decimal? {
        guard var value = Decimal(string: raw.replacingOccurrences(of: ",", with: "")) else { return nil }
        switch unit {
        case "万": value *= 10_000
        case "千", "k", "K": value *= 1_000
        default: break
        }
        return value
    }

    /// 中文数字串 → 数值（「三千二百三十二」=3232、「十五」=15、「两万」=20000、「百分之十五」=15）
    static func parseChineseNumber(_ raw: String) -> Decimal? {
        var text = raw
        if text.hasPrefix("百分之") { text.removeFirst(3) }
        if let last = text.last, "倍成元块圆".contains(last), text.count > 1 { text.removeLast() }
        if text.allSatisfy({ $0.isNumber || $0 == "." }), let value = Decimal(string: text) {
            return value
        }
        let digits: [Character: Int] = [
            "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
            "壹": 1, "贰": 2, "叁": 3, "肆": 4, "伍": 5, "陆": 6, "柒": 7, "捌": 8, "玖": 9,
        ]
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000, "拾": 10, "佰": 100, "仟": 1000]
        var total = 0
        var section = 0
        var pending: Int? = nil
        var sawAny = false
        for ch in text {
            if let d = digits[ch] {
                pending = d
                sawAny = true
            } else if ch == "万" {
                total += (section + (pending ?? 0)) * 10_000
                section = 0
                pending = nil
                sawAny = true
            } else if let u = units[ch] {
                section += (pending ?? 1) * u
                pending = nil
                sawAny = true
            }
        }
        section += pending ?? 0
        total += section
        guard sawAny else { return nil }
        return Decimal(total)
    }

    // MARK: - 日期与期间

    struct DateMention: Equatable {
        let text: String
        /// 范围写法的两端（「12月1日–26日」「12月1日到26日」里的 1 日与 26 日）：算查过的范围，不拿来绑定金额
        var isRangeBound = false
        let year: Int?
        /// nil = 只说了日、没说月（「26 号那天」）
        let month: Int?
        /// nil = 只说到月
        let day: Int?

        /// 这个日期说法可能对应的月份键（yyyy-MM）
        var monthKeys: [String] {
            guard let year, let month else { return [] }
            return [String(format: "%04d-%02d", year, month)]
        }

        func matches(row: FactRecord.RowBinding) -> Bool {
            if let month {
                guard row.month == month else { return false }
                if let day { return row.day == day }
                if let year { return row.year == year }
                return true
            }
            if let day { return row.day == day }
            return false
        }
    }

    static func containsDate(_ text: String) -> Bool {
        !extractDates(text).isEmpty
    }

    private static let numeralStopWords = [
        "一些", "一起", "一直", "统一", "一般", "十分", "万一", "第一", "一下", "一切", "一旦", "一致", "一定",
        "一律", "一样", "一笔", "一阵", "一番", "一点", "一律", "千万", "百叶",
    ]

    static func containsAnyNumeral(_ text: String) -> Bool {
        var masked = text
        for word in numeralStopWords {
            masked = masked.replacingOccurrences(of: word, with: " ")
        }
        return masked.range(of: #"[0-9零一二两三四五六七八九十百千万]"#, options: .regularExpression) != nil
    }

    private static let rangeConnectors: Set<Character> = ["–", "—", "~", "-", "至", "到"]

    /// 紧挨着这段日期之前或之后是不是范围连接号（「12月1日–26日」「12月1日到26日」）
    private static func touchesRangeConnector(_ text: String, _ range: Range<String.Index>) -> Bool {
        let before = String(text[..<range.lowerBound])
        let after = String(text[range.upperBound...])
        // 日期前紧挨着范围连接号或「截至 / 到 / 直到」：范围的一端，或只是说明截至时刻
        if let probe = before.lastIndex(where: { $0 != " " }) {
            if rangeConnectors.contains(before[probe]) { return true }
            for word in ["截至", "截止", "直到", "直至"] where before[...probe].hasSuffix(word) { return true }
        }
        // 日期后紧挨着范围连接号，或「为止 / 之前 / 以前」：同上
        if let probe = after.firstIndex(where: { $0 != " " }) {
            if rangeConnectors.contains(after[probe]) { return true }
            for word in ["为止", "截止", "之前", "以前"] where after[probe...].hasPrefix(word) { return true }
        }
        return false
    }

    static func extractDates(_ text: String) -> [DateMention] {
        var out: [DateMention] = []
        forEachGroups(text, pattern: #"([0-9]{4})年([0-9]{1,2})月(?:([0-9]{1,2})[日号])?"#) { groups, range in
            guard let y = Int(groups[0]), let m = Int(groups[1]) else { return }
            out.append(DateMention(text: groups.joined(), isRangeBound: touchesRangeConnector(text, range), year: y, month: m, day: groups.count > 2 ? Int(groups[2]) : nil))
        }
        forEachGroups(text, pattern: #"(?<![0-9年/.])([0-9]{1,2})月(?:([0-9]{1,2})[日号])?(?![0-9份])"#) { groups, range in
            guard let m = Int(groups[0]), (1...12).contains(m) else { return }
            out.append(DateMention(text: groups.joined(), isRangeBound: touchesRangeConnector(text, range), year: nil, month: m, day: groups.count > 1 ? Int(groups[1]) : nil))
        }
        // 12/25：斜杠写法
        forEachGroups(text, pattern: #"(?<![0-9/])([0-9]{1,2})/([0-9]{1,2})(?![0-9/])"#) { groups, range in
            guard let m = Int(groups[0]), let d = Int(groups[1]), (1...12).contains(m), (1...31).contains(d) else { return }
            out.append(DateMention(text: groups.joined(separator: "/"), isRangeBound: touchesRangeConnector(text, range), year: nil, month: m, day: d))
        }
        // 「26 号那天」只说日不说月：任何已覆盖月份里的这一天
        forEachGroups(text, pattern: #"(?<![0-9月/])([0-9]{1,2})\s*[日号](?![0-9期])"#) { groups, range in
            guard let d = Int(groups[0]), (1...31).contains(d) else { return }
            out.append(DateMention(text: groups[0] + "日", isRangeBound: touchesRangeConnector(text, range), year: nil, month: nil, day: d))
        }
        return out
    }

    /// 提取全部捕获组（跳过未命中的可选组）
    private static func forEachGroups(_ text: String, pattern: String, _ body: ([String], Range<String.Index>) -> Void) {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var groups: [String] = []
            for index in 1..<match.numberOfRanges {
                let range = match.range(at: index)
                if range.location != NSNotFound { groups.append(ns.substring(with: range)) }
            }
            let whole = Range(match.range, in: text) ?? text.startIndex..<text.startIndex
            body(groups, whole)
        }
    }

    enum PeriodRequirement: Equatable {
        /// 这句话没点名任何期间
        case unspecified
        /// 点名了期间，且本次查过；数字必须落在这些范围内
        case required(Set<Scope>)
        /// 点名的期间本次没有查过——不能对它报任何金额
        case unqueried
    }

    static func periodRequirement(in sentence: String, facts: [FactRecord]) -> PeriodRequirement {
        guard let reference = facts.first?.scope.asOf else { return .unspecified }
        let calendar = Calendar.current
        let comps = calendar.dateComponents([.year, .month], from: reference)
        guard let refYear = comps.year, let refMonth = comps.month else { return .unspecified }

        func key(_ year: Int, _ month: Int) -> String { String(format: "%04d-%02d", year, month) }
        var required: Set<Scope> = []
        var touched = false
        var unqueried = false

        func consume(_ keys: [String]) {
            touched = true
            var found = false
            for k in keys {
                for fact in facts {
                    if let scope = fact.coveredMonthKeys[k] {
                        required.insert(scope)
                        found = true
                    }
                }
            }
            if !found { unqueried = true }
        }

        for date in extractDates(sentence) {
            if let year = date.year, let month = date.month {
                consume([key(year, month)])
            } else if let month = date.month {
                consume([key(refYear, month), key(refYear - 1, month)])
            }
        }
        if sentence.contains("上个月") || sentence.contains("上月") {
            consume(refMonth == 1 ? [key(refYear - 1, 12)] : [key(refYear, refMonth - 1)])
        }
        if ["这个月", "本月", "当月", "这月"].contains(where: sentence.contains) {
            consume([key(refYear, refMonth)])
        }
        if ["今天", "今日", "本周", "这周"].contains(where: sentence.contains) {
            consume([key(refYear, refMonth)])
        }
        if sentence.contains("去年") {
            consume((1...12).map { key(refYear - 1, $0) })
        }
        if sentence.contains("今年") {
            consume((1...12).map { key(refYear, $0) })
        }

        guard touched else { return .unspecified }
        return unqueried ? .unqueried : .required(required)
    }

    // MARK: - 引号里点名的名字

    /// 引号里常见的泛指说法（「实付」「这个月的支出」）不是点名具体商品，不按点名规则拦
    /// 「没有/没看到任何记录」类说法（「没有标签的支出」这种限定说法不算）
    private static let emptinessPattern = #"没有(任何)?[^。，；]{0,6}(记录|账单|流水)|没(有)?(看到|查到|找到|发现)[^。，；]{0,10}(记录|消费|支出|账单)|暂无(任何)?[^。，；]{0,6}(记录|消费|支出|账单)|看不到[^。，；]{0,8}(记录|明细)"#

    private static let genericQuotedTerms = [
        "支出", "实付", "实际", "原价", "退款", "收入", "消费", "明细", "账单", "合计", "总", "预算", "余额",
        "月", "日", "笔", "对比", "期", "范围", "分类", "净", "变化", "趋势", "记录",
        "多少", "什么", "怎么", "为什么", "可花", "可用", "额度", "欠款", "未还", "已用", "还剩",
    ]

    private static let quotedNamePattern = #"「([^」]{2,40})」|『([^』]{2,40})』|“([^”]{2,40})”|"([^"\n]{3,40})"|\*\*([^*\n]{2,40})\*\*|《([^》]{2,40})》"#

    static func quotedNames(in sentence: String) -> [String] {
        var out: [String] = []
        forEachGroups(sentence, pattern: quotedNamePattern) { groups, _ in
            for group in groups where !group.isEmpty { out.append(group) }
        }
        return out
    }

    // MARK: - 主体

    /// 本轮可以被点名的名字：事实包里的主体、每行的分类路径 / 备注 / 标签、账本词表
    private static func knownNames(tokens: [FactRecord.Token], rows: [FactRecord.RowBinding], vocabulary: [String]) -> Set<String> {
        var names = Set(tokens.compactMap(\.subject))
        for row in rows {
            // 「宠物/宠物医疗」：父级名与叶子名都算这一行的主体
            names.formUnion(row.category.components(separatedBy: "/"))
            names.insert(row.title)
            names.formUnion(row.tags)
        }
        names.formUnion(vocabulary)
        return names.filter { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count >= 2
        }
    }

    /// 一段文字里点到了哪些名字
    private static func subjects(in text: String, names: Set<String>) -> Set<String> {
        names.filter { text.contains($0) }
    }

    /// 金额的归属里有没有这个名字：完全相同，或归属是备注标题且以这个名字开头（「小石头」→「小石头治疗」）
    private static func hasOwner(_ owners: Set<String>, matching subjects: Set<String>) -> Bool {
        subjects.contains { subject in
            owners.contains { owner in owner == subject || (owner.count > subject.count && owner.hasPrefix(subject)) }
        }
    }


    // MARK: - 匹配

    private static let cent = Decimal(string: "0.005")!
    private static let percentTolerance = Decimal(string: "0.05")!

    /// 金额与事实相等：精确到分。「2323」对不上「2322.57」，「37.7」对不上「37.68」。
    static func matchesAmount(_ value: Decimal, _ token: FactRecord.Token) -> Bool {
        token.kind != .percent && abs(token.value - value) < cent
    }

    static func tokenMatches(_ mention: Mention, _ token: FactRecord.Token) -> Bool {
        switch mention.kind {
        case .amount:
            return matchesAmount(mention.value, token)
        case .percent:
            return token.kind == .percent && abs(token.value - mention.value) < percentTolerance
        case .count:
            return token.kind == .count && token.value == mention.value
        }
    }


    // MARK: - 分句

    static func splitSentences(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if "。！？!?；;\n".contains(ch) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { out.append(trimmed) }
                current = ""
            }
        }
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { out.append(trimmed) }
        return out
    }
}

extension Array where Element == ChatAgentFinanceFactRecord {
    /// 本次查询是否覆盖了某个月份键（yyyy-MM）
    func coversMonth(_ key: String) -> Bool {
        contains { $0.coveredMonthKeys[key] != nil }
    }

    /// 某个日期说法是否落在本轮查过的范围内。没说年份时，按截至时刻所在年与上一年两种可能都算。
    func coversDate(month: Int, day: Int?, year: Int?, calendar: Calendar = .current) -> Bool {
        var candidates: [Date] = []
        if let year {
            candidates = [calendar.date(from: DateComponents(year: year, month: month, day: day ?? 1))].compactMap { $0 }
        } else if let reference = first?.scope.asOf {
            let refYear = calendar.component(.year, from: reference)
            candidates = [refYear, refYear - 1].compactMap {
                calendar.date(from: DateComponents(year: $0, month: month, day: day ?? 1))
            }
        }
        return candidates.contains { coversDay(date: $0, calendar: calendar) }
    }

    /// 只说了「26 号」：本轮查过的任何一个月里的这一天
    func coversDay(_ day: Int, calendar: Calendar = .current) -> Bool {
        guard day >= 1, day <= 31 else { return false }
        for record in self {
            for period in record.periods {
                var cursor = calendar.startOfDay(for: period.start)
                let end = calendar.startOfDay(for: period.end)
                while cursor <= end {
                    if calendar.component(.day, from: cursor) == day { return true }
                    guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                    cursor = next
                }
            }
        }
        return false
    }

    private func coversDay(date: Date, calendar: Calendar) -> Bool {
        let target = calendar.startOfDay(for: date)
        return contains { record in
            record.periods.contains { period in
                target >= calendar.startOfDay(for: period.start) && target <= calendar.startOfDay(for: period.end)
            }
        }
    }
}
