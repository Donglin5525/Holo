//
//  ChatAgentDomainFactGuard.swift
//  Holo
//
//  HoloAI 全局个人数据可信度统一底座（2026-12-27）：
//  将财务专项的「程序事实包 + 历史去数字隔离 + 出口确定性核验」抽象为全领域共享护栏，
//  覆盖任务、习惯、健康、目标、想法、纪念日、日历、专注、事情与全域检索。
//
//  第一性原理：
//  1. 模型负责理解与表达，程序持有数字、日期绑定、权限状态与截断边界；
//  2. 历史中 AI 自己说过的个人数据断言永远不是事实来源，多轮追问必须重新查库；
//  3. 工具返回未授权/截断时，出口守门保证用户看到真实边界而非误导性文案；
//  4. 反「假装落库」守门基于 !hasExecutedWriteTool（而非 0 工具调用），逐句覆盖中英文。
//

import Foundation

/// 非财务领域的程序核验事实包：工具执行完即确定性生成，供出口守门核对模型正文。
nonisolated struct ChatAgentDomainFactRecord: Equatable, Sendable {
    enum MetricKind: String, Codable, Equatable, Sendable {
        case sleepHours
        case steps
        case habitValue
        case weightKg
        case durationMinutes
        case taskCount
    }

    struct DayMetricBinding: Equatable, Sendable {
        let month: Int
        let day: Int
        let kind: MetricKind
        let value: Double
        let tolerance: Double

        init(month: Int, day: Int, kind: MetricKind, value: Double, tolerance: Double? = nil) {
            self.month = month
            self.day = day
            self.kind = kind
            self.value = value
            self.tolerance = tolerance ?? Self.defaultTolerance(for: kind, value: value)
        }

        private static func defaultTolerance(for kind: MetricKind, value: Double) -> Double {
            switch kind {
            case .sleepHours, .weightKg: return 0.15
            case .steps: return max(5, abs(value) * 0.02)
            case .habitValue: return max(0.5, abs(value) * 0.02)
            case .durationMinutes: return 1.0
            case .taskCount: return 0.01
            }
        }
    }

    enum AvailabilityStatus: String, Equatable, Sendable {
        case available
        case unauthorized
        case waitingForUnlock
        case unavailableOnPlatform
    }

    let domain: String
    let scopeLabel: String
    let availability: AvailabilityStatus
    let availabilityMessage: String?
    /// 程序确定的简洁事实陈述（模型正文被拦截或为空时的兜底）
    let programCaption: String
    /// 本轮工具返回的合法数值集合（用于拦截明显凭空编造的带单位指标）
    let allowedMetrics: [Double]
    /// 逐日「日期 → 指标值」绑定表（拦截交换日期与数值的错绑）
    let dayBindings: [DayMetricBinding]
    /// 列表是否发生截断
    let totalCount: Int?
    let returnedCount: Int?
    let isTruncated: Bool

    init(
        domain: String,
        scopeLabel: String,
        availability: AvailabilityStatus = .available,
        availabilityMessage: String? = nil,
        programCaption: String,
        allowedMetrics: [Double] = [],
        dayBindings: [DayMetricBinding] = [],
        totalCount: Int? = nil,
        returnedCount: Int? = nil,
        isTruncated: Bool = false
    ) {
        self.domain = domain
        self.scopeLabel = scopeLabel
        self.availability = availability
        self.availabilityMessage = availabilityMessage
        self.programCaption = programCaption
        self.allowedMetrics = allowedMetrics
        self.dayBindings = dayBindings
        self.totalCount = totalCount
        self.returnedCount = returnedCount
        self.isTruncated = isTruncated
    }
}

nonisolated struct ChatAgentDomainGuardVerdict: Equatable, Sendable {
    let visibleText: String
    let droppedSentences: [String]
    let didIntervene: Bool
}

nonisolated enum ChatAgentDomainFactGuard {

    // MARK: - 1. 出口事实核验（覆盖所有非财务查询域）

    static func resolve(
        modelText: String,
        facts: [ChatAgentDomainFactRecord],
        userInput: String
    ) -> ChatAgentDomainGuardVerdict {
        guard !facts.isEmpty else {
            return ChatAgentDomainGuardVerdict(visibleText: modelText, droppedSentences: [], didIntervene: false)
        }

        let trimmed = modelText.trimmingCharacters(in: .whitespacesAndNewlines)

        // (1) 权限/锁屏/平台不可用硬护栏：绝不允许把撤权或锁屏保护说成「你没记录 / 你没睡觉」
        if let blocked = facts.first(where: { $0.availability != .available }),
           let authMessage = blocked.availabilityMessage, !authMessage.isEmpty {
            let mentionsBoundary = trimmed.contains("权限") || trimmed.contains("授权")
                || trimmed.contains("锁屏") || trimmed.contains("macOS") || trimmed.contains("不支持")
            if trimmed.isEmpty || !mentionsBoundary {
                return ChatAgentDomainGuardVerdict(
                    visibleText: authMessage,
                    droppedSentences: trimmed.isEmpty ? [] : [trimmed],
                    didIntervene: true
                )
            }
        }

        if trimmed.isEmpty {
            let fallback = programCaption(for: facts)
            return ChatAgentDomainGuardVerdict(
                visibleText: fallback,
                droppedSentences: [],
                didIntervene: !fallback.isEmpty
            )
        }

        // (2) 逐句核对「日期—指标错绑」与「凭空带单位数字（allowedMetrics 白名单）」
        let allBindings = facts.flatMap(\.dayBindings)
        let allAllowedMetrics = facts.flatMap(\.allowedMetrics)
        var keptLines: [String] = []
        var dropped: [String] = []

        for line in trimmed.components(separatedBy: "\n") {
            let sentences = splitSentences(line)
            var keptInLine: [String] = []
            for sentence in sentences {
                if let reason = violationReason(for: sentence, dayBindings: allBindings, allowedMetrics: allAllowedMetrics) {
                    dropped.append("\(sentence) [\(reason)]")
                } else {
                    keptInLine.append(sentence)
                }
            }
            let joined = keptInLine.joined()
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                keptLines.append(joined)
            }
        }

        var visible = keptLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var intervened = !dropped.isEmpty

        if visible.isEmpty {
            visible = programCaption(for: facts)
            intervened = true
        } else if !dropped.isEmpty {
            let caption = programCaption(for: facts)
            if !caption.isEmpty, !visible.contains(caption) {
                visible += "\n\n" + caption
            }
        }

        // (3) 截断透明化：用户要求「全部列出来」且工具结果已截断，但模型正文未提示截断 → 自动补全范围边界说明
        let userAskedAll = requestsCompleteList(userInput)
        if userAskedAll,
           let truncatedFact = facts.first(where: { $0.isTruncated }),
           let total = truncatedFact.totalCount,
           let returned = truncatedFact.returnedCount,
           total > returned,
           !disclosesTruncation(visible, returned: returned, total: total) {
            let note = "（注：当前共 \(total) 条记录，对话中仅展示了前 \(returned) 条，其余可在对应模块列表查看全部。）"
            visible = visible.isEmpty ? note : visible + "\n\n" + note
            intervened = true
        }

        return ChatAgentDomainGuardVerdict(
            visibleText: visible,
            droppedSentences: dropped,
            didIntervene: intervened
        )
    }

    static func programCaption(for facts: [ChatAgentDomainFactRecord]) -> String {
        var unique: [String] = []
        for caption in facts.map(\.programCaption).filter({ !$0.isEmpty }) {
            if !unique.contains(caption) { unique.append(caption) }
        }
        return unique.joined(separator: "\n")
    }

    // MARK: - 2. 历史非财务数据断言检测（根治 RM-04 多轮历史回灌污染）

    /// 判断一条历史 assistant 回复是否包含个人生活数据统计/具体日程/健康/习惯/任务断言。
    /// 命中时在构建多轮上下文时剥离，强制下一轮追问重新调用工具查库，绝不让模型复用上一轮的旧数字或错话。
    static func looksLikePersonalDataClaim(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // 含具体数字 + 非财务个人生活指标/统计语义
        let hasMetricNumber = trimmed.range(
            of: #"(?:\d+(?:\.\d+)?|[一二两三四五六七八九十百千万]+)\s*(?:小时|个小时|h\b|分钟|步|ml|mL|毫升|升|L\b|kg|公斤|斤|天|晚|次|项|件|个|条|%)"#,
            options: .regularExpression
        ) != nil
        guard hasMetricNumber else { return false }

        let personalDataKeywords = [
            "睡眠", "睡了", "入睡", "醒来", "步数", "体重", "体脂", "心率", "运动",
            "喝水", "打卡", "连续", "连击", "完成率", "坚持", "习惯",
            "任务", "待办", "逾期", "已完成", "未完成", "截止", "清单",
            "目标", "进度", "专注", "番茄", "纪念日", "想法", "核对过", "记录"
        ]
        return personalDataKeywords.contains { trimmed.contains($0) }
    }

    // MARK: - 3. 全域反「假装落库」守门（支持先查后说、全长逐句、中英文）

    /// 检测「本轮未执行任何写工具，却口头宣称已落库/已完成/已设提醒」的幻觉。
    /// - Parameter afterReadTool: 为 true 时（本轮已查过数据，但未调写工具），只拦截明确的「代操作宣称」
    ///   （如「已帮你完成/已为你设好提醒/已标记完成/I've marked」），避免误伤「你今天已记录 3 笔消费」类查询汇报。
    static func looksLikeHallucinatedWriteClaim(_ text: String, afterReadTool: Bool = false) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let negationTokens = [
            "未", "没有", "无法", "不能", "失败", "没找到", "暂不支持",
            "需要确认", "请确认", "取消", "尚未", "还没", "不会", "并未",
            "haven't", "hasn't", "didn't", "cannot", "can't", "unable to", "not yet", "need your confirmation"
        ]

        let explicitActionTokens = [
            "已帮你记", "已为你记", "已帮你建", "已为你建", "已帮你把", "已为你把",
            "已设好", "已设置好", "已帮你设好", "已为你设好",
            "已标记完成", "已帮你完成", "已为你完成", "已帮你删", "已为你删",
            "已帮你改", "已为你改", "已帮你打卡", "已为你打卡",
            "我已经帮你", "已经帮你", "已经为你"
        ]
        let zhClaimTokens = explicitActionTokens + [
            "已记录", "已记下", "已记好", "已记上", "已记账", "已入账", "已记入", "已计入",
            "记下了", "记好了", "记上了", "记好啦",
            "已创建", "已添加", "已新建", "已安排好", "已设提醒", "已定好", "已搞定",
            "已更新", "已修改", "已调整", "已改到", "已排到", "已顺延", "已推迟", "改好了", "排好了",
            "已打卡", "已完成打卡", "已保存", "已删除"
        ]

        let zhClaimRegex = afterReadTool
            ? #"(?:已|已经)(?:为|给|帮|替)[^。！？\n]{0,24}(?:打卡|记录|记下|记好|记上|记入|计入|创建|新建|添加|修改|更新|完成|取消|删除|设置|开启|关闭|补卡|提醒|归档|延期|遗忘|更正|安排好|定好|搞定)"#
            : #"(?:已|已经)(?:为|给|帮|替|把)?[^。！？\n]{0,28}(?:打卡|记录|记下|记好|记上|记了|记入|记作|计入|创建|新建|添加|修改|更新|完成|取消|删除|设置|开启|关闭|补卡|签到|提醒|归档|延期|遗忘|更正|安排好|定好|搞定)|(?:打卡|签到|补卡|记录|设置|提醒)(?:成功|完成)|完成了?[^。！？\n]{0,12}打卡|(?:\d+(?:\.\d+)?\s*(?:元|块|¥|rmb))[^。！？\n]{0,12}(?:记作|记入|记在|记到|计入|走(?:现金|微信|支付宝|银行卡|信用卡))|(?:记作|记入|记在|记到|计入)[^。！？\n]{0,12}(?:\d+(?:\.\d+)?\s*(?:元|块))"#
        let enClaimRegex = #"(?i)\b(?:i(?:'ve| have)\s+(?:marked|created|added|updated|deleted|removed|logged|recorded|checked in|set|scheduled|completed|saved|forgotten)|(?:done|all set)[!.,]\s*(?:i(?:'ve| have)|your\s+(?:task|reminder|habit|note|weight)))"#

        let tokensToCheck = afterReadTool ? explicitActionTokens : zhClaimTokens
        for line in trimmed.components(separatedBy: "\n") {
            for sentence in splitSentences(line) {
                let s = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !s.isEmpty else { continue }
                if s.contains("？") || s.contains("?") { continue }
                // 按分句（逗号/分号/转折词）拆开，避免前半句含「虽然没有…」放行后半句「但我已经帮你记入账本了」（P0-8 根治）
                for clause in splitClausesSafe(s) {
                    let c = clause.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !c.isEmpty else { continue }
                    if isClauseHallucinatedWriteClaim(
                        c,
                        tokensToCheck: tokensToCheck,
                        zhClaimRegex: zhClaimRegex,
                        enClaimRegex: enClaimRegex,
                        negationTokens: negationTokens
                    ) {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// 局部否定窗口判断：只有否定词紧邻出现在写宣称之前（10 字符以内），才视为对该动作的否定；
    /// 绝不因为分句前部或另一分句出现「没有/未」而跳过肯定落库宣称。
    private static func isClauseHallucinatedWriteClaim(
        _ clause: String,
        tokensToCheck: [String],
        zhClaimRegex: String,
        enClaimRegex: String,
        negationTokens: [String]
    ) -> Bool {
        func isLocallyNegated(before matchStart: String.Index) -> Bool {
            let prefixStart = clause.index(matchStart, offsetBy: -10, limitedBy: clause.startIndex) ?? clause.startIndex
            let prefix = String(clause[prefixStart..<matchStart]).lowercased()
            return negationTokens.contains(where: { prefix.contains($0) })
        }

        for token in tokensToCheck {
            if let range = clause.range(of: token), !isLocallyNegated(before: range.lowerBound) {
                return true
            }
        }
        if let range = clause.range(of: zhClaimRegex, options: .regularExpression),
           !isLocallyNegated(before: range.lowerBound) {
            return true
        }
        if let range = clause.range(of: enClaimRegex, options: .regularExpression),
           !isLocallyNegated(before: range.lowerBound) {
            return true
        }
        return false
    }

    // MARK: - 内部解析辅助

    private static func violationReason(
        for sentence: String,
        dayBindings: [ChatAgentDomainFactRecord.DayMetricBinding],
        allowedMetrics: [Double]
    ) -> String? {
        // 检查 0：强因果 / 医疗确诊越界拦截（即使没有数字也不允许将相关性写成必然因果或下医疗诊断）
        let unsafeCausalOrMedicalTokens = [
            "直接导致", "必然导致", "间接导致", "必然引起", "一定是由于",
            "确诊为", "患有抑郁症", "患有焦虑症", "临床抑郁", "建议立刻服药",
        ]
        if let hit = unsafeCausalOrMedicalTokens.first(where: { sentence.contains($0) }) {
            return "越界因果或医疗断言(\(hit))"
        }

        // 检查 A：逐分句「单日期 + 带单位指标」绑定核对（保护千分位逗号如 8,500 步与括号边界）
        if !dayBindings.isEmpty {
            let clauses = splitClausesSafe(sentence)
            for clause in clauses {
                let days = extractDayMentions(clause)
                guard days.count == 1 else { continue }
                let (month, day) = days[0]
                let metrics = extractMetricMentions(clause)
                guard !metrics.isEmpty else { continue }
                for metric in metrics {
                    let hasKind = dayBindings.contains { $0.kind == metric.kind }
                    guard hasKind else { continue }
                    let dayEntries = dayBindings.filter { $0.month == month && $0.day == day && $0.kind == metric.kind }
                    let matched = dayEntries.contains { entry in
                        abs(entry.value - metric.value) <= entry.tolerance
                            || (metric.altValue.map { abs(entry.value - $0) <= entry.tolerance } ?? false)
                    }
                    if !matched {
                        return "\(month)月\(day)日与\(metric.raw)不符"
                    }
                }
            }
        }

        // 检查 B：无具体日期时的「带单位指标」白名单核对（防止「本月一共喝了 58 升」凭空数字逃逸）
        if !allowedMetrics.isEmpty {
            let metrics = extractMetricMentions(sentence)
            for metric in metrics {
                // 跳过 <1 的微小差值（如「多了 0.4 小时」）与 0
                if abs(metric.value) < 1.0 && (metric.altValue.map { abs($0) < 1.0 } ?? true) { continue }
                let matched = allowedMetrics.contains { allowed in
                    let tol = max(0.15, abs(allowed) * 0.025)
                    if abs(allowed - metric.value) <= tol { return true }
                    if let alt = metric.altValue, abs(allowed - alt) <= tol { return true }
                    return false
                }
                if !matched {
                    return "未核实指标 \(metric.raw)"
                }
            }
        }
        return nil
    }

    private struct ExtractedMetric {
        let raw: String
        let kind: ChatAgentDomainFactRecord.MetricKind
        let value: Double
        let altValue: Double?
    }

    private static func extractDayMentions(_ text: String) -> [(Int, Int)] {
        let pattern = #"(?<![0-9.])([0-9]{1,2})\s*月\s*([0-9]{1,2})\s*[日号](?![0-9])|(?<![0-9])([0-9]{1,2})[-/]([0-9]{1,2})(?![0-9])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [(Int, Int)] = []
        for m in matches {
            let mRange = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 3)
            let dRange = m.range(at: 2).location != NSNotFound ? m.range(at: 2) : m.range(at: 4)
            guard mRange.location != NSNotFound, dRange.location != NSNotFound,
                  let month = Int(ns.substring(with: mRange)),
                  let day = Int(ns.substring(with: dRange)),
                  (1...12).contains(month), (1...31).contains(day) else { continue }
            out.append((month, day))
        }
        return out
    }

    private static func extractMetricMentions(_ text: String) -> [ExtractedMetric] {
        let pattern = #"([0-9][0-9,]*(?:\.[0-9]+)?)\s*(小时|个小时|h\b|步|ml|mL|ML|毫升|升|L(?![a-zA-Z])|kg|KG|公斤|斤|分钟|min\b)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [ExtractedMetric] = []
        for m in matches {
            let rawFull = ns.substring(with: m.range)
            let numStr = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: "")
            let unit = ns.substring(with: m.range(at: 2)).lowercased()
            guard let num = Double(numStr), num.isFinite else { continue }
            switch unit {
            case "小时", "个小时", "h":
                out.append(ExtractedMetric(raw: rawFull, kind: .sleepHours, value: num, altValue: nil))
            case "步":
                out.append(ExtractedMetric(raw: rawFull, kind: .steps, value: num, altValue: nil))
            case "ml", "毫升":
                out.append(ExtractedMetric(raw: rawFull, kind: .habitValue, value: num, altValue: nil))
            case "升", "l":
                out.append(ExtractedMetric(raw: rawFull, kind: .habitValue, value: num * 1000, altValue: num))
            case "kg", "公斤":
                out.append(ExtractedMetric(raw: rawFull, kind: .weightKg, value: num, altValue: nil))
            case "斤":
                out.append(ExtractedMetric(raw: rawFull, kind: .weightKg, value: num / 2.0, altValue: num))
            case "分钟", "min":
                out.append(ExtractedMetric(raw: rawFull, kind: .durationMinutes, value: num, altValue: nil))
            default:
                break
            }
        }
        return out
    }

    private static func requestsCompleteList(_ input: String) -> Bool {
        let cues = ["全部列出", "都列出来", "一条都别漏", "全部显示", "所有未完成", "剩下的全部", "全列出来", "全部给我"]
        return cues.contains { input.contains($0) }
    }

    private static func disclosesTruncation(_ text: String, returned: Int, total: Int) -> Bool {
        if text.contains("前 \(returned)") || text.contains("前\(returned)")
            || text.contains("仅展示") || text.contains("只展示")
            || text.contains("其余") || text.contains("省略") || text.contains("截断") {
            return true
        }
        let remaining = total - returned
        return remaining > 0 && (text.contains("还有 \(remaining)") || text.contains("还有\(remaining)"))
    }

    private static func splitSentences(_ line: String) -> [String] {
        var out: [String] = []
        var start = line.startIndex
        var idx = line.startIndex
        let terminators: Set<Character> = ["。", "！", "？", "!", "?"]
        while idx < line.endIndex {
            if terminators.contains(line[idx]) {
                out.append(String(line[start...idx]))
                start = line.index(after: idx)
            }
            idx = line.index(after: idx)
        }
        if start < line.endIndex {
            out.append(String(line[start...]))
        }
        return out
    }

    /// 安全切分小句：保护千分位数字内部英文逗号（如 8,500 步）与成对括号
    private static func splitClausesSafe(_ sentence: String) -> [String] {
        var out: [String] = []
        var current = ""
        var parenDepth = 0
        var idx = sentence.startIndex
        while idx < sentence.endIndex {
            let ch = sentence[idx]
            if ch == "（" || ch == "(" { parenDepth += 1 }
            else if (ch == "）" || ch == ")") && parenDepth > 0 { parenDepth -= 1 }

            let isThousandsComma: Bool = {
                guard ch == ",", idx > sentence.startIndex else { return false }
                let next = sentence.index(after: idx)
                guard next < sentence.endIndex else { return false }
                let prev = sentence.index(before: idx)
                return sentence[prev] >= "0" && sentence[prev] <= "9"
                    && sentence[next] >= "0" && sentence[next] <= "9"
            }()
            let isBreak = parenDepth == 0 && (ch == "，" || ch == "；" || ch == ";" || (ch == "," && !isThousandsComma))
            if isBreak {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { out.append(trimmed) }
                current = ""
            } else {
                current.append(ch)
            }
            idx = sentence.index(after: idx)
        }
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { out.append(trimmed) }
        return out
    }
}
