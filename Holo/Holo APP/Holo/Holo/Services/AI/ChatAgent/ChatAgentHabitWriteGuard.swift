//
//  ChatAgentHabitWriteGuard.swift
//  Holo
//
//  习惯打卡写入前的原句核对（确定性规则，不依赖模型自述）。
//  模型发起 check_in_habit / cancel_check_in 时，必须能在用户本轮原话里找到「完成了这个习惯」的依据；
//  找不到、被否定、是计划或疑问时一律不写。相同对象不代表相同行为：「喂了猫」不能当作「猫咪换水」。
//  纯函数、无 CoreData 依赖，供 IntentRouter.recordHabitCheckIn 与运行时纠偏闸共用。
//

import Foundation

nonisolated enum ChatAgentHabitWriteGuard {

    enum CheckInVerdict: Equatable, Sendable {
        /// 原话明确说了完成了该习惯
        case confirmed
        /// 原话说的是没做，或要取消
        case contradicted
        /// 原话说的是之后要做
        case planned
        /// 原话是在问要不要做、做了没有
        case questioned
        /// 原话里找不到这个习惯的完成依据
        case unverified
    }

    // MARK: - 打卡核对

    /// 在用户本轮原话里找「完成了 `habitName`」的依据。同一句里先说没做、后说做了时，以最后一句为准。
    /// - Parameters:
    ///   - contextConfirmed: 上一轮助手刚就这个习惯问过「要打卡吗」，且用户本轮是明确答复
    ///   - isOnlyActiveHabit: 用户只说了一句光杆打卡指令，且库里只有一个活跃习惯
    static func checkInVerdict(
        habitName: String,
        userText: String,
        contextConfirmed: Bool = false,
        isOnlyActiveHabit: Bool = false
    ) -> CheckInVerdict {
        let normalized = normalize(userText)
        guard !normalized.isEmpty else { return .unverified }
        if contextConfirmed, isBareConfirmation(userText) { return .confirmed }
        if isOnlyActiveHabit, isBareCheckInCommand(userText) { return .confirmed }

        let name = normalize(habitName)
        guard !name.isEmpty else { return .unverified }

        var sawMention = false
        var latestDecisive: CheckInVerdict?
        var fallback: CheckInVerdict?
        for clause in splitClauses(normalized) {
            guard let evidence = evidenceRange(of: name, in: clause) else { continue }
            sawMention = true
            let verdict = clauseVerdict(clause, evidence: evidence)
            switch verdict {
            case .confirmed, .contradicted:
                latestDecisive = verdict
                fallback = nil
            case .planned, .questioned, .unverified:
                if latestDecisive == nil { fallback = fallback ?? verdict }
            }
        }
        guard sawMention else { return .unverified }
        return latestDecisive ?? fallback ?? .unverified
    }

    /// 数值型习惯（保留逐笔语义）：对象由模型按语义归位（「抽了五根烟」→「戒烟」），
    /// 所以不核对习惯名，核对的是数值与否定、计划、疑问——记的数必须出现在原话里，
    /// 或者这一轮是对上一轮追问的明确答复。`valueText` 为 nil 表示模型没带数值，交给原有的追问流程。
    static func numericRecordVerdict(valueText: String?, userText: String, contextConfirmed: Bool) -> CheckInVerdict {
        let normalized = normalize(userText)
        guard !normalized.isEmpty else { return .unverified }
        if contextConfirmed, isBareConfirmation(userText) || isBareNumber(userText) { return .confirmed }
        // 数值型无法按习惯名定位分句：整句里出现否定 / 疑问 / 计划就不写
        if normalized.range(of: negationPattern, options: .regularExpression) != nil
            || negationTokens.contains(where: { normalized.contains($0) }) {
            return .contradicted
        }
        if questionSuffixes.contains(where: { normalized.hasSuffix($0) })
            || questionPrefixTokens.contains(where: { normalized.contains($0) }) {
            return .questioned
        }
        if planPrefixTokens.contains(where: { normalized.contains($0) }) { return .planned }
        guard let valueText, let value = Double(valueText), numberAppears(value, in: normalized) else {
            return .unverified
        }
        return .confirmed
    }

    /// 补卡是独立动作：用户原话里明确说补卡、补记才执行（「今天没吃维生素」不能被当成补卡）
    static func userRequestedRetroactiveCheckIn(_ text: String) -> Bool {
        let normalized = normalize(text)
        return ["补卡", "补记", "补打", "补签", "补上", "补一下", "补个"].contains { normalized.contains($0) }
    }

    /// 被拦下时给用户看的一句话（如实说明没有打卡，不替用户下结论）
    static func blockedMessage(verdict: CheckInVerdict, habitName: String) -> String {
        switch verdict {
        case .contradicted:
            return String(localized: "你说的是「\(habitName)」还没做或要取消，这次没有打卡。")
        case .planned:
            return String(localized: "「\(habitName)」是之后要做的事，这次没有打卡。")
        case .questioned:
            return String(localized: "你是在确认「\(habitName)」要不要打卡吗？")
        case .confirmed, .unverified:
            return String(localized: "没能从你的话里确认「\(habitName)」已经完成，这次没有打卡。")
        }
    }

    /// 用户本轮是在明确答复「要」，且没有带别的内容（别名、指代经上一轮确认后走这里）
    static func isBareConfirmation(_ text: String) -> Bool {
        let normalized = normalize(text).filter { !"，,。！!？?、；;：:".contains($0) }
        guard !normalized.isEmpty, normalized.count <= 8 else { return false }
        return normalized.range(
            of: #"^(好|好的|好呀|好啊|对|对的|对啊|是的|嗯|嗯嗯|行|可以|确认|要|打卡|记|记上)(打卡|签到|记一下|记录|吧|呀|啊|呢|的|了)*$"#,
            options: .regularExpression
        ) != nil
    }

    /// 这一轮只回了一个数（「10」「5 支」）：对上一轮「记多少」的答复
    static func isBareNumber(_ text: String) -> Bool {
        normalize(text).range(of: #"^\d+(\.\d+)?[^\d]{0,3}$"#, options: .regularExpression) != nil
    }

    /// 光杆打卡指令（只有库里唯一一个活跃习惯时才有明确去向）
    static func isBareCheckInCommand(_ text: String) -> Bool {
        let normalized = normalize(text)
        return ["打卡", "打卡了", "签到", "签到啦", "签到了", "checkin"].contains { normalized == $0 }
    }

    /// 取消打卡是独立动作：用户原话里明确要取消/撤回才执行
    static func userRequestedCancel(_ text: String) -> Bool {
        let normalized = normalize(text)
        return ["取消", "撤销", "撤回", "不算", "别算", "别记", "不用记", "不要记", "点错", "误打", "误点", "删掉", "去掉", "还原"]
            .contains { normalized.contains($0) }
    }

    /// 用户本轮是否明确表达了「写入」意图——运行时「口头声称已记录」的纠偏只在此时允许一次。
    /// 带数字、带写入动词，或明确说了完成了某个活跃习惯，都算。
    static func declaresWriteIntent(_ text: String, habitNames: [String]) -> Bool {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return false }
        if normalized.contains(where: { $0.isASCII && $0.isNumber }) { return true }
        let writeVerbs = [
            "记一", "记下", "记个", "记上", "记账", "帮我记", "打卡", "签到",
            "花了", "买了", "付了", "支付", "收款", "收入", "收到", "转账", "退款", "报销",
            "新建", "创建", "建个", "建一", "添加", "加个", "提醒",
            "删除", "删掉", "改成", "改到", "改为", "改一下", "调整", "完成",
            "延期", "推到", "推迟", "顺延", "暂停", "恢复", "归档",
            "设为", "设个", "设置", "开启", "打开", "关闭", "开始", "启动", "结束",
            "忘记", "遗忘", "称了", "量了",
        ]
        if writeVerbs.contains(where: { normalized.contains($0) }) { return true }
        return habitNames.contains { checkInVerdict(habitName: $0, userText: text) == .confirmed }
    }

    /// 极简明确写指令（如「买烟 25」「记一笔账 买烟 25」「午饭 32」「喝水打卡」「明天下午3点开会」「体重 68.5」）：
    /// 短句、不含问号与查询/分析词、不含情绪倾诉词，且命中明确写结构（而非泛泛含数字的闲聊如「睡了6小时有点困」）。
    /// 用于：① 跳过无关对话前直觉记忆召回防干扰；② 模型 0 工具且无澄清提问时兜底触发强制工具纠偏；③ 清洗未落库短确认毒化历史。
    static func isDirectWriteCommand(_ text: String, habitNames: [String]) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 28 else { return false }
        let nonDirectPattern = #"[？?]|多少|几笔|几次|几天|怎么样|如何|咋样|为什么|为啥|分析|复盘|总结|对比|统计|查询|查一下|查下|看看|看下|有没有|是不是|要不要|能不能|买贵|比价|补货|什么时候|多久|哪几样|哪三样|排行|趋势|吗$|呢$|么$"#
        guard trimmed.range(of: nonDirectPattern, options: .regularExpression) == nil else { return false }

        let emotionalChatPattern = #"好累|好困|累死|困死|压力大|烦死|焦虑|难过|难受|失眠|没睡好|睡不着|撑不住|无聊|郁闷|崩溃|想哭|头疼|有点困|有点累"#
        guard trimmed.range(of: emotionalChatPattern, options: .regularExpression) == nil else { return false }

        let normalized = normalize(trimmed)
        let explicitWriteVerbs = [
            "记一", "记下", "记个", "记上", "记账", "帮我记", "打卡", "签到",
            "花了", "买了", "付了", "支付", "收款", "收入", "收到", "转账", "退款", "报销",
            "新建", "创建", "建个", "建一", "添加", "加个", "提醒",
            "删除", "删掉", "改成", "改到", "改为", "改一下", "调整", "完成",
            "延期", "推到", "推迟", "顺延", "暂停", "恢复", "归档",
            "设为", "设个", "设置", "称了", "量了", "体重",
        ]
        if explicitWriteVerbs.contains(where: { normalized.contains($0) }) { return true }

        // 极简「品名 + 金额」或「金额 + 品名」（如「买烟 25」「午饭 32」「咖啡18」「28.5买菜」「打车45块」），
        // 明确排除时长/年龄/频次等非金额单位（「睡了6小时」「今年30岁」「连续3天」）。
        let nonMoneyNumberPattern = #"\d+(?:\.\d+)?\s*(?:小时|分钟|分|秒|天|周|星期|个月|月|年|岁|次|遍|个|条|篇|步|公里|km|米|杯|斤|两|kg|g|ml|l)\b"#
        let hasBareAmount = (
            trimmed.range(of: #"^[^\d]{1,12}\s*\d+(?:\.\d{1,2})?\s*(?:元|块|块钱|¥|rmb)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || trimmed.range(of: #"^(?:¥|rmb)?\s*\d+(?:\.\d{1,2})?\s*(?:元|块|块钱)?\s*[^\d]{1,12}$"#, options: [.regularExpression, .caseInsensitive]) != nil
        ) && trimmed.range(of: nonMoneyNumberPattern, options: [.regularExpression, .caseInsensitive]) == nil
        if hasBareAmount { return true }

        // 极简未来日程/时间任务（如「明天下午3点开会」「今晚8点拿快递」）
        let futureSchedulePattern = #"(?:今天|今晚|明天|后天|大后天|下周|周[一二三四五六日末]).*(?:\d{1,2}\s*[点时:：]|上午|下午|晚上).{2,}"#
        if trimmed.range(of: futureSchedulePattern, options: .regularExpression) != nil { return true }

        return habitNames.contains { checkInVerdict(habitName: $0, userText: trimmed) == .confirmed }
    }

    // MARK: - 分句与判定

    private static let clauseSeparators: Set<Character> = Set("，。！？；,.!?;、\n")
    private static let contrastConjunctions = ["但是", "但", "不过", "可是", "然而", "只是", "结果"]

    private static let cancelTokens = ["取消", "撤销", "撤回", "不算", "别算", "别记", "不用记", "不要记", "点错", "误打", "误点", "删掉"]
    /// 疑问标记：出现在习惯名之前，或整句以其收尾
    private static let questionPrefixTokens = ["有没有", "是不是", "要不要", "该不该", "需不需要", "能不能", "吃没", "做没", "去没", "喝没"]
    private static let questionSuffixes = ["吗", "呢", "么", "?", "？", "了没", "了没有", "没有", "没"]
    /// 计划标记：出现在习惯名之前，或紧跟在习惯名之后
    private static let planPrefixTokens = [
        "待会", "待会儿", "等会", "等会儿", "等下", "等一下", "晚点", "晚些", "过会", "稍后",
        "明天", "后天", "下次", "改天", "以后", "周末", "打算", "准备", "计划",
    ]
    private static let planVerbPattern = #"(想要|想|要|打算|准备|计划)(.{0,3})$"#
    private static let planSuffixTokens = ["明天", "待会", "等会", "再", "回头", "晚点", "下次", "也"]
    private static let negationPattern = #"(没|没有|未|并不|不去|不做)(.{0,5})(吃|喝|做|练|跑|走|读|写|背|学|冥想|换|喂|洗|打扫|去|来|称|量|抽|戒|看|玩|用|花|买|完成|打卡|签到|坚持|动)"#
    private static let negationTokens = ["忘了", "忘记", "落了", "漏了", "跳过"]
    /// 说的是存货或购买，不是完成了这件事
    private static let supplyTokens = ["过期", "没了", "用完", "吃完", "吃光", "喝完", "喝光", "用光", "不够", "剩下", "快没"]
    private static let purchaseSuffixes = ["买了", "买到", "收到", "下单", "囤了", "订了", "拿了", "带了", "找到了", "为了", "除了", "关于", "至于", "通过", "经过", "度过", "路过", "错过"]
    private static let completionParticles = ["了", "过", "完", "好", "掉"]
    private static let completionVerbPattern = #"(吃|喝|做|练|跑|走|读|写|背|学|冥想|换|喂|洗|打扫|称|量|游|骑|拉|伸|画|弹|唱|记|去|来)(了|完|好|掉)"#
    private static let commandTokens = ["打卡", "签到", "记一下", "记录一下", "帮我记", "记上", "搞定", "完成", "做好", "做完"]
    /// 英文完成指令须是独立单词（避免 took、broken 里的 ok 被误认）
    private static let latinCommandPattern = #"(^|[^a-z])(ok|done|checked|checkin)($|[^a-z])"#
    private static let timeFillerTokens = [
        "今天早上", "今天下午", "今天晚上", "昨天早上", "昨天下午", "昨天晚上", "今晚", "今早",
        "今天", "昨天", "早上", "早晨", "上午", "中午", "下午", "晚上", "昨晚", "刚刚", "已经", "刚",
    ]
    private static let pronounTokens = ["我", "你", "他", "她", "它", "咱", "自己"]

    /// 归一化：去空白、转小写、去掉首尾的句读。问号保留——它是判定「在问」的依据。
    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .filter { !$0.isWhitespace }
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！!，,；;：:"))
    }

    private static let digitCharacters: [Character] = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
    private static let digitPlaceValues: [(value: Int, character: Character)] = [(1000, "千"), (100, "百"), (10, "十")]

    /// 数值在原话里出现过：阿拉伯数字（独立成数，整数优先按无小数点匹配）或中文数字（零到九千九百九十九的常规写法，含「两」）
    static func numberAppears(_ value: Double, in normalizedText: String) -> Bool {
        var arabicCandidates: [String] = []
        if value.isFinite, value.rounded() == value,
           value >= Double(Int.min), value <= Double(Int.max) {
            arabicCandidates.append(String(Int(value)))
        }
        let rawString = String(value)
        if !arabicCandidates.contains(rawString) {
            arabicCandidates.append(rawString)
        }
        for token in arabicCandidates {
            let escaped = NSRegularExpression.escapedPattern(for: token)
            if normalizedText.range(of: #"(^|[^0-9.])\#(escaped)([^0-9.]|$)"#, options: .regularExpression) != nil {
                return true
            }
        }
        guard value >= 0, value.rounded() == value, value < 10000 else { return false }
        let integer = Int(value)
        if integer == 0 { return normalizedText.contains("零") }
        if integer == 2, normalizedText.contains("两") { return true }
        var remaining = integer
        var chinese = ""
        for place in digitPlaceValues {
            let digit = remaining / place.value
            if digit > 0 {
                // 「十」「十二」省略开头的「一」，「二十」「三十」不省
                if digit != 1 || !chinese.isEmpty || place.character != "十" { chinese.append(digitCharacters[digit]) }
                chinese.append(place.character)
                remaining -= digit * place.value
            } else if !chinese.isEmpty && remaining > 0 && remaining < place.value {
                chinese.append("零")
            }
        }
        chinese = chinese.replacingOccurrences(of: "零零", with: "零")
        if !chinese.hasSuffix("零"), remaining > 0 { chinese.append(digitCharacters[remaining]) }
        var candidates = [chinese]
        if chinese.hasPrefix("十") { candidates.append("一" + chinese) }
        // 必须是完整的一个数：「十一」里的「一」、「二十五」里的「十五」都不算
        let numeralCharacters = Set<Character>(["零", "十", "百", "千", "两"]).union(digitCharacters)
        return candidates.contains { candidate in
            guard let range = normalizedText.range(of: candidate) else { return false }
            guard range.lowerBound > normalizedText.startIndex else { return true }
            return !numeralCharacters.contains(normalizedText[normalizedText.index(before: range.lowerBound)])
        }
    }

    private static func splitClauses(_ text: String) -> [Substring] {
        var clauses: [Substring] = []
        var start = text.startIndex
        var cursor = text.startIndex
        while cursor < text.endIndex {
            if clauseSeparators.contains(text[cursor]) {
                if start < cursor { clauses.append(text[start..<cursor]) }
                start = text.index(after: cursor)
            } else if let conjunction = contrastConjunctions.first(where: { text[cursor...].hasPrefix($0) }) {
                if start < cursor { clauses.append(text[start..<cursor]) }
                cursor = text.index(cursor, offsetBy: conjunction.count)
                start = cursor
                continue
            }
            cursor = text.index(after: cursor)
        }
        if start < text.endIndex { clauses.append(text[start..<text.endIndex]) }
        return clauses
    }

    /// 习惯名在分句里的出现范围：完整出现优先；否则要求习惯名的字至少出现 75%
    /// （「猫咪换水」对「给猫换了水」成立，对「喂了猫」「换了猫砂」不成立）。
    private static func evidenceRange(of name: String, in text: Substring) -> Range<Substring.Index>? {
        if let full = text.range(of: name) { return full }
        let nameChars = Set(name)
        guard nameChars.count >= 3 else { return nil }
        let hitIndices = text.indices.filter { nameChars.contains(text[$0]) }
        guard !hitIndices.isEmpty,
              Double(Set(hitIndices.map { text[$0] }).count) >= Double(nameChars.count) * 0.75 - 0.0001 else { return nil }
        return hitIndices.first!..<text.index(after: hitIndices.last!)
    }

    /// 以离习惯名最近的标记为准：习惯名之前紧挨着的标记最可信；
    /// 已有「吃了/做了」之后才出现的否定或计划，说的是同一句里的另一件事（「吃了维生素没喂猫」）。
    private static func clauseVerdict(
        _ clause: Substring,
        evidence: Range<Substring.Index>
    ) -> CheckInVerdict {
        let lowered = clause.lowercased()
        let before = String(clause[clause.startIndex..<evidence.lowerBound]).lowercased()
        let after = String(clause[evidence.upperBound...]).lowercased()

        if cancelTokens.contains(where: { lowered.contains($0) }) { return .contradicted }

        // 「有没有吃」「是不是没吃」里的否定字属于提问，先判疑问再判否定
        let askedBefore = questionPrefixTokens.contains { before.contains($0) }
        let askedAfter = questionSuffixes.contains { lowered.hasSuffix($0) }
        if askedBefore || askedAfter { return .questioned }

        let negatedBefore = before.range(of: negationPattern, options: .regularExpression) != nil
            || negationTokens.contains { before.contains($0) }
        if negatedBefore { return .contradicted }

        let nonCompletionBefore = purchaseSuffixes.contains { before.hasSuffix($0) }
        let particleBefore = !nonCompletionBefore && completionParticles.contains { before.hasSuffix($0) }
        let plannedBefore = planPrefixTokens.contains { before.contains($0) }
            || before.range(of: planVerbPattern, options: .regularExpression) != nil
            // 「吃完饭去健身」是要去做；「去健身了」才是做了
            || (before.hasSuffix("去") && !after.hasPrefix("了"))
        let plannedAfter = planSuffixTokens.contains { after.hasPrefix($0) }
        if !particleBefore, plannedBefore || plannedAfter { return .planned }

        let negatedAfter = after.range(of: negationPattern, options: .regularExpression) != nil
            || negationTokens.contains { after.contains($0) }
        if negatedAfter && !particleBefore { return .contradicted }

        if nonCompletionBefore { return .unverified }
        if particleBefore { return .confirmed }
        if supplyTokens.contains(where: { lowered.contains($0) }) { return .unverified }
        if commandTokens.contains(where: { lowered.contains($0) })
            || lowered.range(of: latinCommandPattern, options: .regularExpression) != nil { return .confirmed }
        // 习惯名在后、动作在前（吃了维生素）已由前面的标记判定；这里认「健身去了」「维生素吃了」
        if after.prefix(3).range(of: completionVerbPattern, options: .regularExpression) != nil
            || String(clause[evidence]).lowercased().range(of: completionVerbPattern, options: .regularExpression) != nil {
            return .confirmed
        }
        if completionParticles.contains(where: { after.hasPrefix($0) }) { return .confirmed }

        var leftover = lowered
        for token in (timeFillerTokens + pronounTokens) where !token.isEmpty {
            leftover = leftover.replacingOccurrences(of: token, with: "")
        }
        let evidenceChars = Set(clause[evidence].lowercased())
        let remaining = leftover.filter { !evidenceChars.contains($0) }
        if remaining.contains(where: { $0.isNumber }) { return .confirmed }
        let hadTimeFiller = timeFillerTokens.contains { lowered.contains($0) }
        if remaining.isEmpty, hadTimeFiller { return .confirmed }
        return .unverified
    }
}
