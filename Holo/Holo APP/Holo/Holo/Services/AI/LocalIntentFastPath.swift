//
//  LocalIntentFastPath.swift
//  Holo
//
//  高频确定性指令本地快通道（P1 习惯打卡/简单建任务/完成任务 + P2 简单记账）
//  设计原则：宁可漏判回退云端 LLM，绝不误判。
//  命中后产出标准 AIParseBatch，无缝汇入 ConversationCoordinator 原有下游链路
//  （TaskPendingDefaults / 待确认卡 / 冲突提示 / IntentRouter / 分类预览）。
//

import Foundation
import os.log

/// 本地快通道运行所需快照（纯值类型，方便单元测试完全隔离 Core Data 状态）
struct LocalIntentFastPathSnapshot {
    struct HabitCandidate: Equatable {
        let name: String
        let isNumericType: Bool
        let unitText: String
    }

    struct TaskCandidate: Equatable {
        let title: String
    }

    let activeHabits: [HabitCandidate]
    let activeTasks: [TaskCandidate]
    let accountNames: [String]
    let activeProjectNames: [String]
    let referenceDate: Date
    let resolveExpenseCategory: (@MainActor (String) async -> (primary: String, sub: String)?)?
}

@MainActor
enum LocalIntentFastPath {

    private static let logger = Logger(subsystem: "com.holo.app", category: "LocalIntentFastPath")

    private static let dueDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static let dueDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    // MARK: - 线上入口

    /// 从当前活跃仓库拉取轻量快照并尝试本地高置信匹配。
    /// 返回 nil 表示未命中或存在歧义，调用方应无感回退云端 LLM。
    static func matchLive(text: String, referenceDate: Date = Date()) async -> AIParseBatch? {
        guard passesGlobalGuardrails(text) else { return nil }

        HabitRepository.shared.setup()
        let habits = HabitRepository.shared.activeHabits
            .filter { !$0.isArchived }
            .map {
                LocalIntentFastPathSnapshot.HabitCandidate(
                    name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines),
                    isNumericType: $0.isNumericType,
                    unitText: $0.unitText.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            .filter { !$0.name.isEmpty }

        let tasks = TodoRepository.shared.activeTasks
            .filter { !$0.completed && !$0.deletedFlag }
            .map {
                LocalIntentFastPathSnapshot.TaskCandidate(
                    title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            .filter { !$0.title.isEmpty }

        let accounts = FinanceRepository.shared
            .getAccounts(includeArchived: false)
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let projects = FinanceProjectRepository.shared
            .activeProjects()
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let snapshot = LocalIntentFastPathSnapshot(
            activeHabits: habits,
            activeTasks: tasks,
            accountNames: accounts,
            activeProjectNames: projects,
            referenceDate: referenceDate,
            resolveExpenseCategory: { candidate in
                await resolveLiveExpenseCategory(note: candidate, referenceDate: referenceDate)
            }
        )

        let batch = await match(text: text, snapshot: snapshot)
        if let first = batch?.first {
            logger.info("本地快通道命中：intent=\(first.intent.rawValue, privacy: .public), reason=\(first.routeReasonCode ?? "", privacy: .public)")
        }
        return batch
    }

    /// 纯确定性匹配入口（供单元测试直接注入 snapshot 验证）
    static func match(text: String, snapshot: LocalIntentFastPathSnapshot) async -> AIParseBatch? {
        guard passesGlobalGuardrails(text) else { return nil }
        let cleaned = normalizedInput(text)

        // 1. P1 习惯打卡
        if let habitItem = matchHabitCheckIn(cleaned, snapshot: snapshot) {
            return makeBatch(item: habitItem)
        }

        // 2. P1 完成任务
        if let completeItem = matchCompleteTask(cleaned, snapshot: snapshot) {
            return makeBatch(item: completeItem)
        }

        // 3. P2 简单记账（单笔支出 + 高置信分类）
        if let expenseItem = await matchSimpleExpense(cleaned, snapshot: snapshot) {
            return makeBatch(item: expenseItem)
        }

        // 4. P1 简单建任务（单句明确提醒/待办）
        if let createTaskItem = matchCreateTask(cleaned, snapshot: snapshot) {
            return makeBatch(item: createTaskItem)
        }

        return nil
    }

    // MARK: - 全局防误判护栏

    private static let multiActionTokens: [String] = [
        "，", "、", "；", ";", "然后", "顺便", "并且", "而且", "还要", "以及", "同时",
        "再帮我", "再去", "再买", "再记", "还有", "另外", "接着"
    ]

    private static let blockedGlobalTokens: [String] = [
        "？", "?", "吗", "呢", "怎么", "为什么", "为何", "多少", "有没有", "能不能", "是不是",
        "帮我分析", "分析一下", "帮我规划", "规划一下", "帮我整理", "总结", "回顾", "回放", "减负",
        "不要", "不用", "别", "取消", "删除", "删掉", "删了", "修改", "改一下", "改成", "改到", "改为", "改在", "改至", "改期", "改时间",
        "调整到", "调整", "调到", "调至", "换到", "推迟", "推后", "推到", "挪到", "延后", "延期", "延到", "顺延",
        "排到", "排在", "排期", "移到", "移至", "放到", "放至", "往后", "提前", "提早", "重新安排", "把",
        "好累", "不想", "其实", "感觉", "觉得", "但是", "不过", "如果", "要是", "假设", "好像", "可能", "大概", "或者"
    ]

    static func passesGlobalGuardrails(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains("\r") else { return false }

        let cleaned = normalizedInput(trimmed)
        guard cleaned.count >= 2, cleaned.count <= 28 else { return false }

        // 拒绝英文逗号（数字千分位在简单短句中也保守回退云端）
        if cleaned.contains(",") { return false }

        // 拒绝句中句号（保留小数点，如 35.5）
        if cleaned.contains("。") { return false }

        for token in multiActionTokens where cleaned.contains(token) {
            return false
        }
        for token in blockedGlobalTokens where cleaned.contains(token) {
            return false
        }
        return true
    }

    private static func normalizedInput(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉末尾单个标点（。！!）
        while let last = text.last, "。！!".contains(last) {
            text.removeLast()
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func makeBatch(item: AIParseItem) -> AIParseBatch {
        AIParseBatch(
            mode: .singleAction,
            items: [item],
            needsClarification: false,
            clarificationQuestion: nil,
            fallbackResponseText: nil
        )
    }

    // MARK: - P1-A 习惯打卡

    private static let habitPastDateTokens = ["昨天", "前天", "大前天", "上周", "上个月", "补卡", "补记", "补打"]
    private static let habitCheckInSuffixes = ["打卡了", "打卡", "签到啦", "签到了", "签到", "完成了", "完成", "已做", "做了", "搞定了", "搞定"]
    private static let habitCheckInPrefixes = ["帮我打卡", "打卡", "签到", "记录习惯", "记录"]
    private static let currencyTokens = ["¥", "￥", "元", "块钱", "块", "rmb", "RMB"]

    private static func matchHabitCheckIn(_ text: String, snapshot: LocalIntentFastPathSnapshot) -> AIParseItem? {
        guard !snapshot.activeHabits.isEmpty else { return nil }
        guard !habitPastDateTokens.contains(where: { text.contains($0) }) else { return nil }
        guard !currencyTokens.contains(where: { text.contains($0) }) else { return nil }

        let taskTitleSet = Set(snapshot.activeTasks.map { $0.title.lowercased() })

        // 检查是否命中某个活跃习惯（收集所有命中的习惯，严格要求唯一命中）
        var matched: [(habit: LocalIntentFastPathSnapshot.HabitCandidate, value: String?, unit: String?)] = []

        for habit in snapshot.activeHabits {
            let name = habit.name
            guard !name.isEmpty else { continue }

            // 1) 「习惯名 + 打卡/完成/做了...」
            if let rest = stripPrefix(text, prefix: name) {
                if habitCheckInSuffixes.contains(rest) {
                    guard !habit.isNumericType else { continue } // 数值型习惯不带数值时交云端或原有追问
                    matched.append((habit, nil, nil))
                    continue
                }
                // 2) 数值型习惯：「习惯名 + 数值(+可选单位)」如「喝水 500ml」「跑步 5公里」
                if habit.isNumericType, let parsed = parseLeadingNumberAndUnit(rest) {
                    matched.append((habit, parsed.value, parsed.unit))
                    continue
                }
            }

            // 3) 「打卡 + 习惯名」
            for prefix in habitCheckInPrefixes {
                if let rest = stripPrefix(text, prefix: prefix), rest == name {
                    guard !habit.isNumericType else { continue }
                    matched.append((habit, nil, nil))
                    break
                }
            }
        }

        // 去重（按习惯名）并严格要求唯一命中
        var uniqueByName: [String: (habit: LocalIntentFastPathSnapshot.HabitCandidate, value: String?, unit: String?)] = [:]
        for item in matched {
            uniqueByName[item.habit.name] = item
        }
        guard uniqueByName.count == 1, let winner = uniqueByName.values.first else {
            return nil
        }

        // 防习惯与未完成任务同名歧义（如同时有习惯「背单词」和任务「背单词」，说「背单词完成了」交云端）
        if taskTitleSet.contains(winner.habit.name.lowercased()),
           !text.contains("打卡"), !text.contains("签到"), winner.value == nil {
            return nil
        }

        var data: [String: String] = ["habitName": winner.habit.name]
        if let value = winner.value {
            data["value"] = value
        }
        if let unit = winner.unit, !unit.isEmpty {
            data["unit"] = unit
        }

        return AIParseItem(
            intent: .checkIn,
            confidence: 0.96,
            extractedData: data,
            responseText: nil,
            routeSource: "local_fast_path",
            routeReasonCode: "local_habit_check_in"
        )
    }

    private static func stripPrefix(_ text: String, prefix: String) -> String? {
        guard text.hasPrefix(prefix) else { return nil }
        let rest = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }

    private static func parseLeadingNumberAndUnit(_ text: String) -> (value: String, unit: String?)? {
        let pattern = #"^(\d+(?:\.\d{1,2})?)\s*([a-zA-Z\p{Han}%]{0,6})$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let numRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let numStr = String(text[numRange])
        guard let num = Double(numStr), num > 0, num < 100_000 else { return nil }

        var unit: String? = nil
        if let unitRange = Range(match.range(at: 2), in: text) {
            let candidate = String(text[unitRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                guard !currencyTokens.contains(candidate) else { return nil }
                unit = candidate
            }
        }
        return (numStr, unit)
    }

    // MARK: - P1-B 完成任务

    private static let completeTaskNegations = ["还没", "没完成", "未完成", "没做完", "没搞定"]
    private static let completeTaskPrefixes = ["帮我完成", "完成了", "完成", "做完了", "做完", "搞定了", "搞定"]
    private static let completeTaskSuffixes = ["完成了", "做完了", "搞定了", "已完成"]

    private static func matchCompleteTask(_ text: String, snapshot: LocalIntentFastPathSnapshot) -> AIParseItem? {
        guard !snapshot.activeTasks.isEmpty else { return nil }
        guard !completeTaskNegations.contains(where: { text.contains($0) }) else { return nil }

        var keyword: String? = nil
        for prefix in completeTaskPrefixes {
            if let rest = stripPrefix(text, prefix: prefix) {
                keyword = rest
                break
            }
        }
        if keyword == nil {
            for suffix in completeTaskSuffixes {
                if text.hasSuffix(suffix) {
                    let rest = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rest.isEmpty {
                        keyword = rest
                        break
                    }
                }
            }
        }

        guard let rawKeyword = keyword?.trimmingCharacters(in: CharacterSet(charactersIn: " 「」\"'")),
              rawKeyword.count >= 2, rawKeyword.count <= 24 else {
            return nil
        }

        // 若该关键词与活跃习惯精确重名，保守回退云端
        let lowerKeyword = rawKeyword.lowercased()
        if snapshot.activeHabits.contains(where: { $0.name.lowercased() == lowerKeyword }) {
            return nil
        }

        // 先精确匹配，再唯一包含匹配
        let exactMatches = snapshot.activeTasks.filter { $0.title.lowercased() == lowerKeyword }
        let matchedTask: LocalIntentFastPathSnapshot.TaskCandidate?
        if exactMatches.count == 1 {
            matchedTask = exactMatches[0]
        } else if exactMatches.isEmpty {
            let containsMatches = snapshot.activeTasks.filter { $0.title.lowercased().contains(lowerKeyword) }
            matchedTask = containsMatches.count == 1 ? containsMatches[0] : nil
        } else {
            matchedTask = nil
        }

        guard let task = matchedTask else { return nil }

        return AIParseItem(
            intent: .completeTask,
            confidence: 0.96,
            extractedData: ["taskKeyword": task.title],
            responseText: nil,
            routeSource: "local_fast_path",
            routeReasonCode: "local_complete_task"
        )
    }

    // MARK: - P2 简单记账（支出）

    private static let blockedFinanceTokens = [
        "收入", "工资", "奖金", "红包", "报销", "退款", "退货", "分期", "转账",
        "AA", "aa", "均摊", "分摊", "借给", "借了", "还给", "还了", "还款", "入账", "收款", "赚了", "发了", "预算"
    ]
    private static let financePastDateTokens = ["昨天", "前天", "大前天", "上周", "上个月", "去年", "号"]
    private static let financeChannelKeywords = ["支付宝", "微信", "信用卡", "储蓄卡", "花呗", "白条", "现金", "银行卡", "零钱"]
    private static let financeTimeTokens = ["明天", "后天", "下周", "点", "上午", "下午", "晚上", "今晚", "明早", "明晚"]

    private static func matchSimpleExpense(_ text: String, snapshot: LocalIntentFastPathSnapshot) async -> AIParseItem? {
        guard let resolveCategory = snapshot.resolveExpenseCategory else { return nil }
        guard !blockedFinanceTokens.contains(where: { text.contains($0) }) else { return nil }
        guard !financePastDateTokens.contains(where: { text.contains($0) }) else { return nil }
        guard !financeTimeTokens.contains(where: { text.contains($0) }) else { return nil }

        // 提及账户名或支付渠道关键词或进行中财务项目 → 回退云端
        for channel in financeChannelKeywords where text.contains(channel) {
            return nil
        }
        for accountName in snapshot.accountNames where accountName.count >= 2 && text.contains(accountName) {
            return nil
        }
        for projectName in snapshot.activeProjectNames where projectName.count >= 2 && text.contains(projectName) {
            return nil
        }

        // 严格只允许文本中出现 1 处数字（防「2杯咖啡 56」「午饭35咖啡28」）
        guard countNumberRuns(in: text) == 1 else { return nil }

        guard let parsed = parseSimpleExpensePattern(text) else { return nil }
        let note = parsed.note
        let amountStr = parsed.amount

        // 高置信分类校验：必须本地明确命中非「待分类」的真实分类
        guard let matchedCategory = await resolveCategory(note),
              !matchedCategory.primary.isEmpty,
              matchedCategory.primary != FinancePendingCategory.currentName else {
            return nil
        }

        var data: [String: String] = [
            "amount": amountStr,
            "note": note,
            "categoryCandidate": note,
            "primaryCategory": matchedCategory.primary
        ]
        if !matchedCategory.sub.isEmpty {
            data["subCategory"] = matchedCategory.sub
        }

        return AIParseItem(
            intent: .recordExpense,
            confidence: 0.96,
            extractedData: data,
            responseText: nil,
            routeSource: "local_fast_path",
            routeReasonCode: "local_simple_expense"
        )
    }

    private static func countNumberRuns(in text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?"#) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func parseSimpleExpensePattern(_ text: String) -> (note: String, amount: String)? {
        // 去掉常见前缀「记一笔」「记账」
        var body = text
        for prefix in ["帮我记一笔", "记一笔", "记账", "支出"] {
            if let rest = stripPrefix(body, prefix: prefix) {
                body = rest
                break
            }
        }

        // 模式 1：描述 + [花了/花/买了/付了/消费/用了]? + [¥/￥]? + 金额 + [元/块/块钱]?
        // 如「咖啡 28」「打车 35.5」「午饭花了 42」「买咖啡28元」
        let pattern1 = #"^([\p{Han}a-zA-Z]{1,10}?)\s*(?:花了|花|付了|消费了|消费|用了)?\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*(?:块钱|块|元)?$"#
        if let match = firstRegexGroups(pattern: pattern1, in: body), match.count == 2 {
            let note = cleanExpenseNote(match[0])
            let amount = match[1]
            if isValidExpense(note: note, amount: amount) {
                return (note, amount)
            }
        }

        // 模式 2：[花了/花/付了/消费] + [¥/￥]? + 金额 + [元/块/块钱]? + [买了/买/吃/喝]? + 描述
        // 如「花了 28 买咖啡」「花35.5打车」
        let pattern2 = #"^(?:花了|花|付了|消费了|消费)\s*[¥￥]?\s*(\d+(?:\.\d{1,2})?)\s*(?:块钱|块|元)?\s*(?:买了|买|吃了|吃|喝了|喝)?\s*([\p{Han}a-zA-Z]{1,10})$"#
        if let match = firstRegexGroups(pattern: pattern2, in: body), match.count == 2 {
            let amount = match[0]
            let note = cleanExpenseNote(match[1])
            if isValidExpense(note: note, amount: amount) {
                return (note, amount)
            }
        }

        return nil
    }

    private static func cleanExpenseNote(_ raw: String) -> String {
        var note = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["买了", "买", "吃了", "吃", "喝了", "喝"] {
            if note.hasPrefix(prefix), note.count > prefix.count {
                note = String(note.dropFirst(prefix.count))
                break
            }
        }
        return note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isValidExpense(note: String, amount: String) -> Bool {
        guard note.count >= 1, note.count <= 10 else { return false }
        guard let value = Decimal(string: amount), value > 0, value < 100_000 else { return false }
        return true
    }

    /// 生产环境高置信分类解析：优先查用户学习映射，再走 FinanceTransactionDraftResolver（禁止回落待分类）
    private static func resolveLiveExpenseCategory(note: String, referenceDate: Date) async -> (primary: String, sub: String)? {
        FinanceRepository.shared.setup()
        let hour = Calendar.current.component(.hour, from: referenceDate)

        // 1. 优先精确/规则学习映射
        if let learned = CategoryLearnedMapping.lookup(candidate: note, type: .expense) {
            if CategoryCandidateResolver.timeSensitivePrimaries.contains(learned.primary),
               CategoryCandidateResolver.mealSlotSubCategories.contains(learned.sub) {
                return (learned.primary, CategoryCandidateResolver.mealSubCategoryForHour(hour))
            }
            return learned
        }

        // 2. 复用 IntentRouter.previewCategoryMatch（内部统一走 FinanceTransactionDraftResolver + 真实父子科目名）
        let candidates = CategoryCandidateResolver.orderedCandidates(
            categoryCandidate: note,
            normalizedCategoryCandidate: nil,
            semanticCategoryHint: nil,
            note: note,
            hour: hour
        )
        var previewData: [String: String] = [
            "note": note,
            "categoryCandidate": candidates.first ?? note
        ]
        if let second = candidates.dropFirst().first {
            previewData["normalizedCategoryCandidate"] = second
        }
        guard let preview = try? await IntentRouter.shared.previewCategoryMatch(
            extractedData: previewData,
            type: .expense
        ),
              let primary = preview.primary,
              !primary.isEmpty,
              primary != FinancePendingCategory.currentName else {
            return nil
        }

        return (primary, preview.sub ?? "")
    }

    // MARK: - P1-C 简单建任务

    private static let repeatTaskTokens = ["每天", "每日", "每周", "每月", "每年", "工作日", "每隔", "重复"]
    /// 「抢提醒」= 输入法把 qiang 选成「抢」的同音误写，与「强提醒」同义（2026-12-22）
    private static let strongReminderTokens = [
        "强提醒", "抢提醒", "闹钟提醒", "设个闹钟", "定个闹钟", "响铃提醒", "全屏提醒", "叫醒我", "闹钟"
    ]
    private static let blockedCreateTaskTokens = [
        "安排一下", "帮我安排", "规划", "计划一下", "有什么", "有哪些", "看看", "查一下",
        "昨天", "前天", "大前天", "刚才", "刚刚", "已经", "花了", "买了", "消费", "付了", "收入", "报销", "退款", "¥", "￥", "块钱",
        // 否定、暂缓与状态陈述（绝不在本地快通道抢答建任务）
        "先别", "别记", "不用记", "不要记", "先不", "没空", "没时间", "不去了", "算了", "不用了", "不用提醒", "取消"
    ]
    private static let reminderPrefixes = ["帮我提醒我", "请提醒我", "提醒我", "帮我提醒"]
    private static let createTaskPrefixes = reminderPrefixes + [
        "记得", "待办：", "待办:", "待办 ", "建个任务", "加个待办", "新建任务",
        "记一下：", "记一下:", "记一下 "
    ]
    /// 剥离时间表达后若仅剩空壳提醒词（如「明天下午三点提醒我」→「提醒我」），说明缺事项内容，必须回退云端追问
    private static let emptyTaskContentTokens: Set<String> = [
        "提醒我", "提醒", "帮我提醒", "帮我提醒我", "请提醒我", "叫我", "通知我",
        "记得", "记一下", "待办", "任务", "一下", "我"
    ]
    /// 无显式建任务前缀、无具体钟点且不含未来日期词时，纯时段词多为当日记账/心情陈述（如「早上买包子豆浆12」）
    private static let bareTodayPeriodTokens = ["早上", "上午", "中午", "下午", "傍晚", "晚上", "夜里", "清晨"]
    private static let futureDayTokens = [
        "明天", "明日", "明儿", "明早", "明晚", "后天", "后儿", "大后天",
        "下周", "下个周", "下星期", "下个星期", "下礼拜", "下个礼拜", "下下",
        "周一", "周二", "周三", "周四", "周五", "周六", "周日", "周天",
        "星期", "礼拜", "月", "月底"
    ]

    private static let existingTaskReferenceTokens = ["任务", "待办", "日程", "事项"]
    private static let incompleteActionSuffixes = ["排到", "排在", "改到", "改在", "调到", "放到", "移到", "挪到", "延到", "推到", "顺延到", "到", "至", "在"]
    /// 无显式建任务前缀时，含完成态/过去式助词（如「今天给猫换水了」「今天去健身了」）绝不是新建未来任务
    private static let completedOrPastStateTokens = ["了", "过", "完了", "好了", "做完", "打完"]
    private static let todayAmbiguousDayTokens = ["今天", "今日", "今早", "今晚"]

    private static func matchCreateTask(_ text: String, snapshot: LocalIntentFastPathSnapshot) -> AIParseItem? {
        guard !repeatTaskTokens.contains(where: { text.contains($0) }) else { return nil }
        guard !strongReminderTokens.contains(where: { text.contains($0) }) else { return nil }
        guard !blockedCreateTaskTokens.contains(where: { text.contains($0) }) else { return nil }

        // 1. 检查是否有显式提醒/待办前缀
        var body = text
        var hasExplicitPrefix = false
        var hasReminderRequest = false
        for prefix in createTaskPrefixes {
            if let rest = stripPrefix(body, prefix: prefix) {
                body = rest
                hasExplicitPrefix = true
                hasReminderRequest = reminderPrefixes.contains(prefix)
                break
            }
        }

        // 无显式建任务前缀时，过去式/完成态陈述（如「今天给猫换水了」「明天要降温了」）绝不本地抢答建任务
        if !hasExplicitPrefix {
            if completedOrPastStateTokens.contains(where: { body.contains($0) }) { return nil }
        }

        // 2. 解析时间表达与模糊时段
        var parsedDate = NLDateParser.parse(body, referenceDate: snapshot.referenceDate)
        let timeWindow = TaskTimeWindow.detect(in: body)
        let hasExplicitClock = NLDateParser.hasExplicitClock(body)
        if hasExplicitClock, let date = parsedDate {
            parsedDate = NLDateParser.adjustEarlyMorningFutureRollover(
                date: date,
                originalInput: body,
                referenceDate: snapshot.referenceDate
            )
        }

        // 若没有显式前缀，必须同时有明确的未来/今日日期或时段，避免把普通陈述句误建成任务；
        // 且「今天/今日/今早/今晚」或仅含今日时段词（「早上/中午/晚上」）而无具体钟点与未来日期词时，
        // 多为记账/打卡/心情陈述（如「早上买包子豆浆12」），必须回退云端 AI 判断。
        if !hasExplicitPrefix {
            guard parsedDate != nil || timeWindow != .unspecified else { return nil }
            if !hasExplicitClock && todayAmbiguousDayTokens.contains(where: { body.contains($0) }) {
                return nil
            }
            if !hasExplicitClock
                && bareTodayPeriodTokens.contains(where: { body.contains($0) })
                && !futureDayTokens.contains(where: { body.contains($0) }) {
                return nil
            }
        }

        // 日期校验：具体钟点必须严格晚于当前时刻（绝不在本地快通道静默建出已过期提醒）；
        // 全天日期保持不早于今天 00:00。
        if let date = parsedDate {
            if hasExplicitClock {
                guard date > snapshot.referenceDate else { return nil }
            } else {
                let startOfToday = Calendar.current.startOfDay(for: snapshot.referenceDate)
                guard date >= startOfToday else { return nil }
            }
        }

        // 3. 剥离时间表达，提取干净的任务标题
        var title = stripTimeExpression(from: body)
        if !hasReminderRequest, parsedDate != nil {
            for prefix in reminderPrefixes {
                if title == prefix {
                    // 纯「时间 + 提醒我」没有事项内容，交云端追问「提醒你做什么」
                    return nil
                }
                if let rest = stripPrefix(title, prefix: prefix) {
                    title = rest
                    hasReminderRequest = true
                    break
                }
            }
        }
        // 有多个钟点时交给完整解析区分截止时间和提醒时间。
        if hasExplicitClock, NLDateParser.hasExplicitClock(title) { return nil }
        guard !emptyTaskContentTokens.contains(title) else { return nil }
        guard title.count >= 2, title.count <= 20 else { return nil }

        // 无显式建任务前缀时，严防把「修改/排期已有任务」「习惯打卡」或「消费记录」误判成新建任务：
        // 1) 标题含「任务/待办/日程/事项」等指代词；2) 剥离时间后以介词/动补残缺结尾；
        // 3) 像消费记录（「买包子豆浆12」「午饭35」）；
        // 4) 与已有未完成任务标题重叠；5) 与已有活跃习惯名称重叠（如「给猫换水」↔「猫咪换水」）。
        if !hasExplicitPrefix {
            if existingTaskReferenceTokens.contains(where: { title.contains($0) }) { return nil }
            if incompleteActionSuffixes.contains(where: { title.hasSuffix($0) }) { return nil }
            if parseSimpleExpensePattern(title) != nil { return nil }
            if overlapsExistingTask(title, activeTasks: snapshot.activeTasks) { return nil }
            if overlapsExistingHabit(title, activeHabits: snapshot.activeHabits) { return nil }
        }

        // 防止残留纯数字或金额词（如「明天 30元」）
        if title.contains("元") && countNumberRuns(in: title) > 0 { return nil }

        var data: [String: String] = ["title": title]
        if let date = parsedDate {
            if hasExplicitClock {
                let clock = dueDateTimeFormatter.string(from: date)
                data["dueDate"] = clock
                if hasReminderRequest {
                    data["reminderDate"] = clock
                }
            } else {
                let dayStr = dueDayFormatter.string(from: date)
                data["dueDate"] = dayStr
                if hasReminderRequest {
                    // 显式「提醒我 + 未来日期（无具体钟点）」默认保留当天 09:00 提醒时刻
                    data["reminderDate"] = "\(dayStr) 09:00"
                }
            }
        }

        return AIParseItem(
            intent: .createTask,
            confidence: 0.95,
            extractedData: data,
            responseText: nil,
            routeSource: "local_fast_path",
            routeReasonCode: "local_create_task"
        )
    }

    /// 剥离中文时间前缀/短语，得到干净的任务标题（如「明天下午3点复查」→「复查」）
    private static func stripTimeExpression(from text: String) -> String {
        var result = text
        let patterns = [
            #"(?:大后天|后天|后儿|明天|明日|明儿|今天|今日|下下个?(?:周|星期|礼拜)[一二三四五六日天]|下个?(?:周|星期|礼拜)[一二三四五六日天]|(?:本|这)个?(?:周|星期|礼拜)[一二三四五六日天]|(?:周|星期|礼拜)[一二三四五六日天])?\s*(?:今早|明早|今晚|明晚|凌晨|午夜|半夜|深夜|清晨|黎明|早上|上午|中午|下午|傍晚|晚上|夜里)?\s*(?:\#(NLDateParser.colonClockPattern)|\#(NLDateParser.pointClockPattern)|\#(NLDateParser.chinesePointClockPattern))"#,
            #"(?:大后天|后天|后儿|明天|明日|明儿|今天|今日|下下个?(?:周|星期|礼拜)[一二三四五六日天]|下个?(?:周|星期|礼拜)[一二三四五六日天]|(?:本|这)个?(?:周|星期|礼拜)[一二三四五六日天]|(?:周|星期|礼拜)[一二三四五六日天])\s*(?:凌晨|午夜|半夜|深夜|清晨|黎明|早上|上午|中午|下午|傍晚|晚上|夜里)?"#,
            #"(?:今早|明早|今晚|明晚|凌晨|午夜|半夜|深夜|清晨|黎明|早上|上午|中午|下午|傍晚|晚上|夜里)"#
        ]

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            if let match = regex.firstMatch(in: result, range: range),
               let swiftRange = Range(match.range, in: result),
               !result[swiftRange].trimmingCharacters(in: .whitespaces).isEmpty {
                result.removeSubrange(swiftRange)
                break
            }
        }

        return result
            .trimmingCharacters(in: CharacterSet(charactersIn: " ：:，,"))
    }

    /// 检查候选标题是否与已有未完成任务重叠（如「客户投诉报表」匹配已有「客户投诉报表-数字人需求撰写」），
    /// 命中时回退云端 AI 判断是改期/修改已有任务还是新建，绝不盲目新建重复任务。
    private static func overlapsExistingTask(
        _ candidate: String,
        activeTasks: [LocalIntentFastPathSnapshot.TaskCandidate]
    ) -> Bool {
        let normalizedCandidate = candidate
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedCandidate.count >= 2 else { return false }

        for task in activeTasks {
            let existing = task.title
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard existing.count >= 2 else { continue }
            if existing.contains(normalizedCandidate) || normalizedCandidate.contains(existing) {
                return true
            }
        }
        return false
    }

    /// 检查候选标题是否与已有活跃习惯存在语义/子串重叠（如「给猫换水」与「猫咪换水」共享「换水」），
    /// 命中时回退云端 AI 判断是否为习惯打卡，绝不盲目新建成任务。
    private static func overlapsExistingHabit(
        _ candidate: String,
        activeHabits: [LocalIntentFastPathSnapshot.HabitCandidate]
    ) -> Bool {
        let normalizedCandidate = candidate
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedCandidate.count >= 2 else { return false }

        // 若带明确数量词（如「50个俯卧撑」），说明可能是单次未来量化待办，不按无前缀习惯重叠拦截
        if countNumberRuns(in: normalizedCandidate) > 0 { return false }

        let candidateChars = Array(normalizedCandidate)
        for habit in activeHabits {
            let name = habit.name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count >= 2 else { continue }
            if name.contains(normalizedCandidate) || normalizedCandidate.contains(name) {
                return true
            }
            // 共享任意连续 2 个字符（如「给猫换水」与「猫咪换水」共享「换水」）
            if candidateChars.count >= 2 {
                for i in 0..<(candidateChars.count - 1) {
                    let bigram = String(candidateChars[i...(i + 1)])
                    if name.contains(bigram) {
                        return true
                    }
                }
            }
        }
        return false
    }

    // MARK: - Regex Helper

    private static func firstRegexGroups(pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        var groups: [String] = []
        for idx in 1..<match.numberOfRanges {
            guard let range = Range(match.range(at: idx), in: text) else { return nil }
            groups.append(String(text[range]))
        }
        return groups
    }
}
