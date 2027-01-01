//
//  ChatAgentFinanceFacts.swift
//  Holo
//
//  HoloAI 财务事实的「已核验事实包」与「可重跑查询范围」（2026-12-27 财务可信度专项）。
//  - 每次本地财务查询都产出一份事实包：程序算出的全部数字、每行的日期/金额/名称绑定、
//    完整有序的明细 ID、程序生成的完整陈述、可重跑的查询范围。
//  - 模型正文进入气泡前，只能引用事实包里的数字（ChatAgentFinanceAnswerGuard）；
//    明细列表由客户端按事实包原样渲染，模型不逐行复述。
//  - 查询范围随消息持久化，供追问继承「条件」而不是继承「上一轮的数字」。
//

import Foundation

nonisolated struct ChatAgentFinanceQueryScope: Codable, Equatable, Sendable {
    var timeScope: String
    var queryMode: String
    var keyword: String?
    var excludeKeyword: String?
    var itemKeyword: String?
    var merchant: String?
    var account: String?
    var category: String?
    var compareScope: String?
    var analysisFocus: String?
    /// 这次查询截至哪一刻的账本
    var asOf: Date
    /// 这一轮用户点名做比较的两个对象 / 分类（「宠物和餐饮哪个多」）；追问「多多少」时沿用，给出精确差额
    var comparisonSubjects: [String]? = nil

    /// 当前输入是否自带了任何「范围维度」筛选（对象/分类/账户/商家/商品/排除词）
    var hasExplicitFilters: Bool {
        [keyword, excludeKeyword, itemKeyword, merchant, account, category]
            .contains { !($0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }

    /// 给下一轮模型看的范围备忘（只描述条件，不含任何金额）
    var memoLines: [String] {
        var parts: [String] = ["time_scope=\(timeScope)", "query_mode=\(queryMode)"]
        if let keyword, !keyword.isEmpty { parts.append("keyword=\(keyword)") }
        if let category, !category.isEmpty { parts.append("category=\(category)") }
        if let merchant, !merchant.isEmpty { parts.append("merchant=\(merchant)") }
        if let account, !account.isEmpty { parts.append("account=\(account)") }
        if let itemKeyword, !itemKeyword.isEmpty { parts.append("item_keyword=\(itemKeyword)") }
        if let excludeKeyword, !excludeKeyword.isEmpty { parts.append("exclude_keyword=\(excludeKeyword)") }
        if let compareScope, !compareScope.isEmpty { parts.append("compare_scope=\(compareScope)") }
        return parts
    }
}

nonisolated struct ChatAgentFinanceFactRecord: Codable, Equatable, Sendable {
    /// 事实包里允许出现在正文中的数字类别（决定匹配的严格程度）
    enum ValueKind: String, Codable, Sendable {
        /// 金额：必须精确到分
        case amount
        /// 百分比：允许展示位数四舍五入（±0.05）
        case percent
        /// 计数：必须精确相等
        case count
    }

    /// 正文里的时间词指向哪一侧范围
    enum Scope: String, Codable, Sendable {
        case current
        case baseline
        /// 与期间无关（如差额、增长率、数量）
        case neutral
    }

    /// 金额在财务账本中的业务角色（2026-12-28 全域可信度 P0 治理）：
    /// 防止把退款前原价当实付、把实付当退款等「真数字说错业务含义」逃过核验。
    enum AmountRole: String, Codable, Hashable, Sendable {
        case unspecified
        case net
        case gross
        case refund
        case income
        case transfer
        case balance
        case dailyAverage
        case delta
    }

    nonisolated struct Token: Codable, Equatable, Hashable, Sendable {
        let kind: ValueKind
        let value: Decimal
        let scope: Scope
        /// 这个数字在说「谁」：分类名 / 对象名 / 商品名 / 行标题；nil = 整个查询范围
        let subject: String?
        /// 这个数字属于哪一行（金额类行级事实）
        let rowID: UUID?
        /// 业务角色：net（实付）/ gross（原价）/ refund（退款）等；旧持久化数据缺该字段时默认为 .unspecified
        var role: AmountRole = .unspecified

        init(
            kind: ValueKind,
            value: Decimal,
            scope: Scope,
            subject: String? = nil,
            rowID: UUID? = nil,
            role: AmountRole = .unspecified
        ) {
            self.kind = kind
            self.value = value
            self.scope = scope
            self.subject = subject
            self.rowID = rowID
            self.role = role
        }

        private enum CodingKeys: String, CodingKey {
            case kind, value, scope, subject, rowID, role
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decode(ValueKind.self, forKey: .kind)
            value = try c.decode(Decimal.self, forKey: .value)
            scope = try c.decode(Scope.self, forKey: .scope)
            subject = try c.decodeIfPresent(String.self, forKey: .subject)
            rowID = try c.decodeIfPresent(UUID.self, forKey: .rowID)
            role = try c.decodeIfPresent(AmountRole.self, forKey: .role) ?? .unspecified
        }
    }

    nonisolated struct RowBinding: Codable, Equatable, Sendable {
        let id: UUID
        let year: Int
        let month: Int
        let day: Int
        let title: String
        let category: String
        let scope: Scope
        /// 这一行的对象 / 普通标签：正文点名「小石头」时，带这个标签的行算它的
        var tags: [String] = []
    }

    nonisolated struct Period: Codable, Equatable, Sendable {
        let scope: Scope
        let label: String
        let start: Date
        let end: Date
    }

    let queryID: String
    let isListMode: Bool
    let tokens: [Token]
    let rows: [RowBinding]
    let periods: [Period]
    /// 完整有序明细（按发生时间倒序、ID 稳定排序），由客户端持有并渲染
    let orderedTransactionIDs: [String]
    /// 程序生成的完整事实陈述（兜底正文与无卡片时的正文）
    let programCaption: String
    let caveats: [String]
    let scope: ChatAgentFinanceQueryScope
    let generatedAt: Date
    /// 账本里出现过的分类名、对象标签、商品名、备注标题。正文点了词表里的名字却没有对应的金额 = 主体错绑
    var vocabulary: [String] = []
    /// 是否核验正文里的日期（需要逐行绑定）。只有汇总级事实、没有逐行绑定的通道（如轻分析上下文）关闭
    var verifiesDates = true
    /// 本次查询范围内的原单条数（含全退）：> 0 时正文不能说「没有记录」
    var recordCount: Int = 0

    /// 查询范围内覆盖的「月份」（yyyy-MM），供正文里的「X月」时间词绑定
    var coveredMonthKeys: [String: Scope] {
        var map: [String: Scope] = [:]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        for period in periods {
            var cursor = period.start
            while cursor <= period.end {
                map[formatter.string(from: cursor)] = period.scope
                guard let next = Calendar.current.date(byAdding: .month, value: 1, to: cursor) else { break }
                cursor = next
            }
        }
        return map
    }
}

extension ChatAgentFinanceFactRecord {
    /// 本次查询是否覆盖了某个时间范围所说的那几个月（按月判断，够用且确定）
    func coversTimeScope(_ timeScope: String, now: Date) -> Bool {
        let required = ChatAgentFinanceScopeContinuity.monthKeys(forTimeScope: timeScope, now: now)
        guard !required.isEmpty else { return true }
        return required.allSatisfy { coveredMonthKeys[$0] != nil }
    }
}

/// 事实包累加器：一次财务查询里所有程序算出的数字都从这里登记。
/// 去重用集合（O(1)），整本账有几万行时登记耗时保持线性——逐条 `contains` 是平方级，
/// 一万笔「全部时间」查询在测试机上要跑好几秒。
nonisolated struct ChatAgentFinanceFactAccumulator {
    private(set) var tokens: [ChatAgentFinanceFactRecord.Token] = []
    private(set) var rowBindings: [ChatAgentFinanceFactRecord.RowBinding] = []
    private var tokenSet: Set<ChatAgentFinanceFactRecord.Token> = []
    private var rowBindingKeys: Set<String> = []

    mutating func add(
        _ kind: ChatAgentFinanceFactRecord.ValueKind,
        _ value: Decimal,
        scope: ChatAgentFinanceFactRecord.Scope = .current,
        subject: String? = nil,
        rowID: UUID? = nil,
        role: ChatAgentFinanceFactRecord.AmountRole = .unspecified
    ) {
        guard FinanceFactMoney.isWellFormed(value) else { return }
        let rounded = FinanceFactMoney.rounded(value)
        guard rounded >= 0 else { return }
        let token = ChatAgentFinanceFactRecord.Token(
            kind: kind,
            value: rounded,
            scope: scope,
            subject: subject,
            rowID: rowID,
            role: role
        )
        guard tokenSet.insert(token).inserted else { return }
        tokens.append(token)
    }

    mutating func addRow(
        id: UUID,
        date: Date,
        title: String,
        category: String,
        net: Decimal,
        gross: Decimal,
        refunded: Decimal,
        scope: ChatAgentFinanceFactRecord.Scope,
        calendar: Calendar,
        tags: [String] = []
    ) {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let binding = ChatAgentFinanceFactRecord.RowBinding(
            id: id,
            year: comps.year ?? 0,
            month: comps.month ?? 0,
            day: comps.day ?? 0,
            title: title,
            category: category,
            scope: scope,
            tags: tags
        )
        // 同一行只登记一次绑定；净额 / 原价 / 退款按各自业务角色分别登记
        if rowBindingKeys.insert("\(id.uuidString)#\(scope.rawValue)").inserted {
            rowBindings.append(binding)
        }
        add(.amount, net, scope: scope, subject: title, rowID: id, role: .net)
        add(.amount, gross, scope: scope, subject: title, rowID: id, role: .gross)
        if refunded > 0 { add(.amount, refunded, scope: scope, subject: title, rowID: id, role: .refund) }
    }

    /// 把程序产出的 JSON（如购物小账确定性分析）里的数字全部登记为已核验事实。
    /// 对象里带 name/keyword/category 等字样时，其内部数字绑定到这个名字。
    mutating func registerProgramJSON(_ value: Any, scope: ChatAgentFinanceFactRecord.Scope, subject: String? = nil) {
        if let dict = value as? [String: Any] {
            let innerSubject = subject ?? Self.subject(in: dict)
            for (key, inner) in dict {
                registerProgramJSON(inner, scope: scope, subject: innerSubject, keyHint: key)
            }
        } else if let array = value as? [Any] {
            for inner in array {
                registerProgramJSON(inner, scope: scope, subject: subject)
            }
        } else if let number = numberValue(value) {
            add(.amount, number, scope: scope, subject: subject)
        }
    }

    private mutating func registerProgramJSON(
        _ value: Any,
        scope: ChatAgentFinanceFactRecord.Scope,
        subject: String?,
        keyHint: String
    ) {
        if let dict = value as? [String: Any] {
            let innerSubject = subject ?? Self.subject(in: dict)
            for (key, inner) in dict {
                registerProgramJSON(inner, scope: scope, subject: innerSubject, keyHint: key)
            }
        } else if let array = value as? [Any] {
            for inner in array {
                registerProgramJSON(inner, scope: scope, subject: subject)
            }
        } else if let number = numberValue(value) {
            let lower = keyHint.lowercased()
            if lower.contains("percent") || lower.contains("ratio") || lower.contains("share") || lower.hasSuffix("_pct") {
                add(.percent, number, scope: scope, subject: subject)
            } else if lower.contains("count") || lower.contains("quantity") || lower.contains("days")
                || lower.contains("interval") || lower.hasSuffix("_num") || lower == "index" || lower == "period" {
                add(.count, number, scope: scope, subject: subject)
            } else {
                add(.amount, number, scope: scope, subject: subject)
            }
        }
    }

    private static func subject(in dict: [String: Any]) -> String? {
        for key in ["name", "keyword", "category", "item", "displayTitle", "normalizedName"] {
            if let text = dict[key] as? String, !text.isEmpty { return text }
        }
        return nil
    }

    private func numberValue(_ value: Any) -> Decimal? {
        if let d = value as? Decimal { return d }
        if let n = value as? NSNumber { return n.decimalValue }
        if let i = value as? Int { return Decimal(i) }
        if let d = value as? Double { return Decimal(string: String(format: "%.2f", d)) }
        return nil
    }
}

// MARK: - 程序陈述（兜底正文与无卡片时的正文，全部由事实包生成）

nonisolated enum ChatAgentFinanceCaption {
    private static let money = FinanceFactMoney.grouped

    /// 「12月1日–12月26日」/「2025年11月」/「本月」——由窗口起止日确定性生成
    static func scopeText(label: String, start: Date?, end: Date, asOf: Date, calendar: Calendar) -> String {
        guard let start else { return label }
        let sc = calendar.dateComponents([.year, .month, .day], from: start)
        let ec = calendar.dateComponents([.year, .month, .day], from: end)
        guard let sy = sc.year, let sm = sc.month, let sd = sc.day,
              let ey = ec.year, let em = ec.month, let ed = ec.day else { return label }
        let refYear = calendar.component(.year, from: asOf)
        let showStartYear = sy != refYear
        let showEndYear = ey != refYear
        // 整月：从 1 号到月末最后一天，直接说月份
        if sd == 1, calendar.isDate(start, equalTo: end, toGranularity: .month) {
            if let first = calendar.date(from: DateComponents(year: ey, month: em, day: 1)),
               let next = calendar.date(byAdding: .month, value: 1, to: first),
               let lastDay = calendar.dateComponents([.day], from: next.addingTimeInterval(-1)).day,
               ed == lastDay {
                return showStartYear ? "\(sy)年\(sm)月" : "\(sm)月"
            }
        }
        let startText = showStartYear ? "\(sy)年\(sm)月\(sd)日" : "\(sm)月\(sd)日"
        let endText = showEndYear ? "\(ey)年\(em)月\(ed)日" : "\(em)月\(ed)日"
        return "\(startText)–\(endText)"
    }

    static func asOfDayText(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return "" }
        return "\(y)年\(m)月\(d)日"
    }

    /// 一句话事实陈述：范围、笔数、原价、退款、实付（另带精确日均）。
    static func summary(
        scopeText: String,
        filterText: String?,
        metrics: FinanceFactCalculator.Metrics,
        dailyAverage: Decimal? = nil
    ) -> String {
        let target = filterText.map { "「\($0)」" } ?? ""
        var text = "\(scopeText)\(target)支出共 \(metrics.consumptionCount) 笔"
        if metrics.recordCount == 0 {
            return "\(scopeText)\(target)没有查到有效消费。"
        }
        if metrics.refundedTotal > 0 {
            text += "，原价 ¥\(money(metrics.grossExpense))，退款 ¥\(money(metrics.refundedTotal))，实付 ¥\(money(metrics.netExpense))（口径：退款归属原消费期冲减；与账本统计页按到账月现金流口径如存在差额，来自跨月退款归属期差异）"
        } else {
            text += "，合计 ¥\(money(metrics.netExpense))"
        }
        if metrics.fullyRefundedCount > 0 {
            text += "（另有 \(metrics.fullyRefundedCount) 笔已全额退款，不计入）"
        }
        if metrics.overRefundedCount > 0 {
            text += "；有 \(metrics.overRefundedCount) 笔退款超过原价，已按原价封顶计 0，请核对"
        }
        if let dailyAverage {
            text += " 日均 ¥\(money(dailyAverage))"
        }
        return text + "。"
    }

    static func comparison(_ comparison: FinanceFactCalculator.Comparison, baselineText: String) -> String {
        switch comparison.direction {
        case .flat:
            return "与\(baselineText)持平（¥\(money(comparison.baselineNet))）。"
        case .newSpend:
            return "\(baselineText)没有支出，这段是新增消费。"
        case .up:
            return "比\(baselineText)多 ¥\(money(comparison.delta))（\(baselineText) ¥\(money(comparison.baselineNet))）" + growthSuffix(comparison) + "。"
        case .down:
            return "比\(baselineText)少 ¥\(money(-comparison.delta))（\(baselineText) ¥\(money(comparison.baselineNet))）" + growthSuffix(comparison) + "。"
        }
    }

    private static func growthSuffix(_ comparison: FinanceFactCalculator.Comparison) -> String {
        guard let growth = comparison.growthPercent else { return "" }
        let sign = growth > 0 ? "+" : ""
        return "，\(sign)\(FinanceFactMoney.plain(growth))%"
    }

    static func objectAttribution(objectName: String, attribution: FinanceFactCalculator.ObjectAttribution) -> String {
        var parts: [String] = []
        if !attribution.confirmed.isEmpty {
            let shared = attribution.confirmed.filter { $0.evidence == .confirmedSharedTag }
            let sharedAmount = shared.reduce(Decimal(0)) { $0 + $1.expense.netAmount }
            if shared.isEmpty {
                parts.append("明确标注「\(objectName)」的 \(attribution.confirmed.count) 笔，实付 ¥\(money(attribution.confirmedNetTotal))")
            } else {
                parts.append("明确标注「\(objectName)」的 \(attribution.confirmed.count) 笔：只属于它的 \(attribution.confirmed.count - shared.count) 笔 ¥\(money(attribution.confirmedNetTotal))，另有 \(shared.count) 笔同时标注了其他对象 ¥\(money(sharedAmount))，合计 ¥\(money(attribution.confirmedNetTotal + sharedAmount))")
            }
        } else {
            parts.append("没有明确标注「\(objectName)」的消费")
        }
        if !attribution.noteMentioned.isEmpty {
            let amount = attribution.noteMentioned.reduce(Decimal(0)) { $0 + $1.expense.netAmount }
            parts.append("备注里提到「\(objectName)」的 \(attribution.noteMentioned.count) 笔 ¥\(money(amount))（未加标签，单独列出）")
        }
        if !attribution.candidates.isEmpty {
            let amount = attribution.candidates.reduce(Decimal(0)) { $0 + $1.expense.netAmount }
            parts.append("另有 \(attribution.candidates.count) 笔同分类但未标注对象 ¥\(money(amount))，未计入")
        }
        return parts.joined(separator: "；") + "。"
    }
}

// MARK: - 追问继承的是「已确认的查询条件」，不是上一轮的数字

nonisolated enum ChatAgentFinanceScopeContinuity {
    /// 用户这句是不是在要明细 / 逐行列表
    static func requestsList(_ input: String) -> Bool {
        input.range(
            of: #"列出|列表|明细|逐笔|一笔一笔|都有哪些|具体是哪|哪几笔|给我看.*记录|原始记录|排一下|从高到低|从低到高|按日期"#,
            options: .regularExpression
        ) != nil || input.contains("全部")
    }

    /// 短追问（「全部列出来」「还有吗」「把退款前和退款后的金额都告诉我」）：没带新条件时沿用上一轮条件
    static func isShortFollowUp(_ input: String) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 20 else { return false }
        return trimmed.range(of: #"[0-9¥￥%]"#, options: .regularExpression) == nil
    }

    /// 从原话里确定时间范围；说不出就默认本月。只认明确的时间词与 YYYY-MM / YYYY-MM-DD。
    static func timeScope(from input: String, now: Date, calendar: Calendar) -> String {
        let table: [(String, String)] = [
            ("上个月", "last_month"), ("上月", "last_month"),
            ("这个月", "this_month"), ("本月", "this_month"), ("当月", "this_month"),
            ("今年", "this_year"), ("去年", "last_year"),
            ("今天", "today"), ("今日", "today"), ("昨天", "yesterday"),
            ("这周", "this_week"), ("本周", "this_week"), ("上周", "last_week"),
            ("近7天", "recent_7d"), ("最近一周", "recent_7d"), ("近七天", "recent_7d"),
            ("近30天", "recent_30d"), ("最近一个月", "recent_30d"), ("近三十天", "recent_30d"),
        ]
        for (word, scope) in table where input.contains(word) {
            return scope
        }
        if let regex = try? NSRegularExpression(pattern: #"(20[0-9]{2})-(0[1-9]|1[0-2])(?:-(0[1-9]|[12][0-9]|3[01]))?"#) {
            let ns = input as NSString
            if let match = regex.firstMatch(in: input, range: NSRange(location: 0, length: ns.length)) {
                return ns.substring(with: match.range)
            }
        }
        return "this_month"
    }

    /// 用户质疑数字（「不对吧」「重新算」）：必须重新查账，而不是沿用旧答案
    static func challengesPreviousAnswer(_ input: String) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 40 else { return false }
        return trimmed.range(
            of: #"不对|有误|错了|重新|再算|算错|你确定|真的吗|准不准|是不是.*退款|扣了.*退款|退款.*扣|凭什么|为什么.*不一样|怎么.*不一样|核对|对不上|少了|多了"#,
            options: .regularExpression
        ) != nil
    }

    /// 原话里明确点到的时间范围（这个月 / 上个月 / 今年 / 去年 / YYYY-MM…）；没点就返回 nil。
    /// 用来判断模型查的期是不是用户问的期——查错了期就本地补查一次。
    static func explicitTimeScope(in input: String, now: Date, calendar: Calendar) -> String? {
        let resolved = timeScope(from: input, now: now, calendar: calendar)
        if input.range(of: #"20[0-9]{2}-(0[1-9]|1[0-2])"#, options: .regularExpression) != nil { return resolved }
        let explicitWords = [
            "上个月", "上月", "这个月", "本月", "当月", "今年", "去年", "这周", "本周", "上周",
            "近7天", "最近一周", "近七天", "近30天", "最近一个月", "近三十天",
        ]
        return explicitWords.contains { input.contains($0) } ? resolved : nil
    }

    /// 时间范围说到的月份（yyyy-MM）：用于判断「模型查的期」是否覆盖「用户问的期」
    static func monthKeys(forTimeScope timeScope: String, now: Date, calendar: Calendar = .current) -> [String] {
        func key(_ year: Int, _ month: Int) -> String { String(format: "%04d-%02d", year, month) }
        let comps = calendar.dateComponents([.year, .month], from: now)
        guard let year = comps.year, let month = comps.month else { return [] }
        let trimmed = timeScope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "this_month", "today", "yesterday", "this_week", "last_week", "tomorrow":
            return [key(year, month)]
        case "last_month":
            return [month == 1 ? key(year - 1, 12) : key(year, month - 1)]
        case "this_year":
            return (month...12).map { key(year, $0) }
        case "last_year":
            return (1...12).map { key(year - 1, $0) }
        case "recent_7d", "recent_30d", "recent_90d":
            var keys = [key(year, month)]
            if month == 1 { keys.append(key(year - 1, 12)) } else { keys.append(key(year, month - 1)) }
            if trimmed == "recent_90d", month <= 3 { keys.append(key(year - 1, month + 9)) }
            return keys
        default:
            // YYYY-MM
            if trimmed.count == 7, let parts = trimmed.split(separator: "-").first, let y = Int(parts),
               let m = Int(trimmed.split(separator: "-").dropFirst().first ?? "") {
                return [key(y, m)]
            }
            return []
        }
    }

    /// 合并上一轮条件：模型本轮没传的维度从上一轮继承；传了的以本轮为准。
    static func merge(
        previous: ChatAgentFinanceQueryScope,
        timeScope: String,
        timeScopeWasExplicit: Bool,
        keyword: String?,
        excludeKeyword: String?,
        itemKeyword: String?,
        merchant: String?,
        account: String?,
        category: String?,
        compareScope: String?
    ) -> (timeScope: String, keyword: String?, excludeKeyword: String?, itemKeyword: String?, merchant: String?, account: String?, category: String?, compareScope: String?) {
        func pick(_ current: String?, _ earlier: String?) -> String? {
            let trimmed = current?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? current : earlier
        }
        return (
            timeScopeWasExplicit ? timeScope : previous.timeScope,
            pick(keyword, previous.keyword),
            pick(excludeKeyword, previous.excludeKeyword),
            pick(itemKeyword, previous.itemKeyword),
            pick(merchant, previous.merchant),
            pick(account, previous.account),
            pick(category, previous.category),
            pick(compareScope, previous.compareScope)
        )
    }
}

// MARK: - 老对话通道（chatAgentV1 关闸时的备用路线）的同源保护

extension ChatAgentFinanceFactRecord {
    /// 今日账本事实包：老对话通道上下文里的「近期交易」与它同源，
    /// 模型复述今天任何一笔的金额都必须与这里精确一致。
    @MainActor
    static func todayFinanceFacts(now: Date = Date(), calendar: Calendar = .current) -> ChatAgentFinanceFactRecord? {
        let repo = FinanceRepository.shared
        let todayStart = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayStart) else { return nil }
        let snapshot: FinanceFactSnapshot
        do {
            // 同步读取今日快照；退款读不到就不给事实包（不默认零退款）
            snapshot = try repo.loadFinanceFactSnapshotSync(from: todayStart, to: tomorrow, asOf: now)
        } catch {
            return nil
        }
        let metrics = FinanceFactCalculator.metrics(expenses: snapshot.expenses, incomes: snapshot.incomes)
        var accumulator = ChatAgentFinanceFactAccumulator()
        accumulator.add(.amount, metrics.netExpense, role: .net)
        accumulator.add(.amount, metrics.refundedTotal, role: .refund)
        accumulator.add(.amount, metrics.grossExpense, role: .gross)
        accumulator.add(.amount, metrics.incomeTotal, role: .income)
        accumulator.add(.count, Decimal(metrics.consumptionCount))
        for row in snapshot.expenses where row.isConsumption {
            accumulator.addRow(
                id: row.id, date: row.date, title: row.displayTitle, category: row.displayCategory,
                net: row.netAmount, gross: row.amount, refunded: row.refundedAmount,
                scope: .current, calendar: calendar
            )
        }
        for income in snapshot.incomes {
            accumulator.add(.amount, income.amount, subject: income.displayTitle, rowID: income.id, role: .income)
        }
        return ChatAgentFinanceFactRecord(
            queryID: "legacy-today",
            isListMode: false,
            tokens: accumulator.tokens,
            rows: accumulator.rowBindings,
            periods: [Period(scope: .current, label: "今天", start: todayStart, end: tomorrow.addingTimeInterval(-1))],
            orderedTransactionIDs: snapshot.expenses.map { $0.id.uuidString },
            programCaption: "今天支出共 \(metrics.consumptionCount) 笔，实付 ¥\(FinanceFactMoney.grouped(metrics.netExpense))。",
            caveats: [],
            scope: ChatAgentFinanceQueryScope(
                timeScope: "today", queryMode: "summary", keyword: nil, excludeKeyword: nil, itemKeyword: nil,
                merchant: nil, account: nil, category: nil, compareScope: nil, analysisFocus: nil, asOf: now
            ),
            generatedAt: now
        )
    }

    /// 把确定性分析上下文（FinanceAnalysisContextBuilder 产出的 Codable 结构）里的全部数字登记为已核验事实
    static func analysisContextRecord(json: String?, asOf: Date) -> ChatAgentFinanceFactRecord? {
        guard let json, let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var accumulator = ChatAgentFinanceFactAccumulator()
        accumulator.registerProgramJSON(object, scope: .current)
        guard !accumulator.tokens.isEmpty else { return nil }
        return ChatAgentFinanceFactRecord(
            queryID: "legacy-analysis",
            isListMode: false,
            tokens: accumulator.tokens,
            rows: [],
            periods: [],
            orderedTransactionIDs: [],
            programCaption: "",
            caveats: [],
            scope: ChatAgentFinanceQueryScope(
                timeScope: "recent_30d", queryMode: "summary", keyword: nil, excludeKeyword: nil, itemKeyword: nil,
                merchant: nil, account: nil, category: nil, compareScope: nil, analysisFocus: nil, asOf: asOf
            ),
            generatedAt: asOf,
            verifiesDates: false
        )
    }
}

/// 老对话通道的流式显示策略：财务话题下不逐字直出，只显示「已完整且不含个人账本声称」的句子，
/// 未写完的尾句等写完再放行——未核验的金额不会在流式过程中先闪现。
nonisolated enum ChatAgentLegacyStreamingPolicy {
    private static let financeContextWords = [
        "支出", "消费", "花了", "花的", "花费", "收入", "退款", "退了", "预算", "余额", "账单", "账本", "记账", "¥", "￥", "元",
    ]

    /// 这一轮是否属于财务话题（流式阶段只看用户原话与已生成文本，宽松判定、宁严勿漏）
    static func isFinanceSensitive(userInput: String, textSoFar: String) -> Bool {
        if ChatAgentFinanceAnswerGuard.userInputTouchesFinance(userInput) { return true }
        return financeContextWords.contains { textSoFar.contains($0) }
    }

    /// 流式阶段允许显示的部分
    static func visibleText(fullText: String, userInput: String) -> String {
        guard isFinanceSensitive(userInput: userInput, textSoFar: fullText) else { return fullText }
        // 按句切：完整句逐句过「个人财务声称」识别，末尾未完句暂扣
        var visible = ""
        var current = ""
        for ch in fullText {
            current.append(ch)
            if "。！？!?；;\n".contains(ch) {
                if !ChatAgentFinanceAnswerGuard.isPersonalFinanceClaim(current) {
                    visible += current
                }
                current = ""
            }
        }
        // 未完句：不含财务语境词才先显示
        if !current.isEmpty, !financeContextWords.contains(where: { current.contains($0) }), !current.contains("你") {
            visible += current
        }
        return visible
    }
}
