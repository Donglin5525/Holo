//
//  ChatAgentLocalToolDispatcher.swift
//  Holo
//
//  Holo 1.2.3+ 原生 Tool Calling 本地工具调度器（iOS + Mac 共享核心）。
//  职责：
//  1. 确定性规则归代码：时间范围换算、截至当前已发生截断、净额聚合、隐私过滤全部在本地完成。
//  2. 全 Holo 用户数据全域可查：
//     - 分域深度查询：tasks / habits / anniversaries / finance / goals / thoughts / health / focus / overview
//     - 跨模块全域检索：all（一次横扫全部模块，含备注/子步骤/标签/对象/项目/主题/历史记录）
//  3. 统一 V2 纸面查询卡：有真实命中时产出编辑部纸面卡，查无数据时不贴空卡。
//  4. 深度分析闸门：透传 explicit_request 供上层按「明确直启 / 模糊先弹确认卡」执行。
//  5. 写操作热插拔：预留 writeHandler 接入 M3 三档风险门控与无损撤销引擎。
//

import Foundation

final class ChatAgentLocalToolDispatcher: ChatAgentToolDispatcher, @unchecked Sendable {
    typealias WriteHandler = @Sendable (ChatAgentToolName, [String: Any], ChatAgentToolCall) async -> ChatAgentToolExecutionOutput
    typealias MemorySearchHandler = @Sendable (String, Int) async -> [ChatThinkingMemoryRef]

    private let writeHandler: WriteHandler?
    private let dataProvider: any ChatAgentLifeDataProviding
    private let nowProvider: @Sendable () -> Date
    private let memorySearchHandler: MemorySearchHandler

    init(
        writeHandler: WriteHandler? = nil,
        dataProvider: any ChatAgentLifeDataProviding = LiveChatAgentLifeDataProvider.shared,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        memorySearchHandler: MemorySearchHandler? = nil
    ) {
        self.writeHandler = writeHandler
        self.dataProvider = dataProvider
        self.nowProvider = nowProvider
        self.memorySearchHandler = memorySearchHandler ?? { query, limit in
            await ChatMemoryRecallCoordinator.deepSearchMemories(query: query, limit: limit)
        }
    }

    func statusHint(for toolCall: ChatAgentToolCall) -> String {
        guard let name = ChatAgentToolName(rawValue: toolCall.function.name) else {
            return "正在处理你的请求…"
        }
        let args = Self.parseArguments(toolCall.function.arguments) ?? [:]
        switch name {
        case .queryLifeData:
            let domain = ((args["domain"] as? String) ?? "").lowercased()
            switch domain {
            case "finance": return "正在查看账单、账户与预算…"
            case "tasks": return "正在查看日程与任务详情…"
            case "habits": return "正在查看习惯与打卡记录…"
            case "anniversaries": return "正在查看纪念日…"
            case "goals": return "正在查看目标与进度…"
            case "thoughts": return "正在检索想法与主题…"
            case "health": return "正在查看健康与睡眠数据…"
            case "focus": return "正在查看专注记录…"
            case "memory": return "正在翻看相关记忆…"
            case "matters": return "正在查看长期事情与待解事项…"
            case "all": return "正在全模块检索相关记录…"
            default: return "正在查看今日生活概览…"
            }
        case .manageTasks:
            return "正在处理任务日程…"
        case .manageFinance:
            return "正在处理账单记录…"
        case .manageLifeRecords:
            return "正在记录生活数据…"
        case .manageFocusAndContext:
            return "正在处理专注与上下文…"
        case .launchDeepAnalysis:
            return "正在准备深度分析…"
        }
    }

    func stepDomainLabel(for toolCall: ChatAgentToolCall) -> String? {
        guard let name = ChatAgentToolName(rawValue: toolCall.function.name) else { return nil }
        let args = Self.parseArguments(toolCall.function.arguments) ?? [:]
        switch name {
        case .queryLifeData:
            let domain = ((args["domain"] as? String) ?? "overview").lowercased()
            switch domain {
            case "finance": return "账单"
            case "tasks": return "日程"
            case "habits": return "习惯"
            case "anniversaries": return "纪念日"
            case "goals": return "目标"
            case "thoughts": return "想法"
            case "health": return "健康"
            case "focus": return "专注"
            case "memory": return "记忆"
            case "matters": return "事情"
            case "all": return "全模块"
            default: return "生活概览"
            }
        case .manageTasks: return "日程"
        case .manageFinance: return "账单"
        case .manageLifeRecords: return "生活记录"
        case .manageFocusAndContext: return "专注与记忆"
        case .launchDeepAnalysis: return "深度分析"
        }
    }

    func execute(toolCall: ChatAgentToolCall) async -> ChatAgentToolExecutionOutput {
        guard let toolName = ChatAgentToolName(rawValue: toolCall.function.name) else {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "error",
                    "reason": "unknown_tool",
                    "message": "未知工具名 \(toolCall.function.name)，请仅使用已声明的 5 个工具。",
                ]),
                isError: true
            )
        }

        guard let args = Self.parseArguments(toolCall.function.arguments) else {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "error",
                    "reason": "invalid_arguments_json",
                    "message": "工具参数不是合法 JSON，请修正参数后重试或直接用自然语言回复。",
                ]),
                isError: true
            )
        }

        let rawOutput: ChatAgentToolExecutionOutput
        switch toolName {
        case .queryLifeData:
            rawOutput = await executeQueryLifeData(args: args)
        case .launchDeepAnalysis:
            rawOutput = executeLaunchDeepAnalysis(args: args)
        case .manageTasks, .manageFinance, .manageLifeRecords, .manageFocusAndContext:
            if let writeHandler {
                rawOutput = await writeHandler(toolName, args, toolCall)
            } else {
                rawOutput = ChatAgentToolExecutionOutput(
                    modelResultJSON: Self.encodeJSON([
                        "status": "pending_confirmation",
                        "message": "写操作执行器尚未挂载，请温和提示用户可在对应模块确认操作。",
                    ])
                )
            }
        }
        return Self.enrichTraceMetadata(output: rawOutput, toolCall: toolCall, domainLabel: stepDomainLabel(for: toolCall))
    }

    // MARK: - 1. 统一生活数据查询路由

    private func executeQueryLifeData(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let domain = ((args["domain"] as? String) ?? "overview").lowercased()
        let timeScope = ((args["time_scope"] as? String) ?? "today").lowercased()
        let queryMode = ((args["query_mode"] as? String) ?? "summary").lowercased()
        let rawKeyword = (args["keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyword = (rawKeyword?.isEmpty == false) ? rawKeyword : nil
        let rawExclude = (args["exclude_keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let excludeKeyword = (rawExclude?.isEmpty == false) ? rawExclude : nil

        switch domain {
        case "tasks":
            return await queryTasks(timeScope: timeScope, queryMode: queryMode, keyword: keyword)
        case "habits":
            return await queryHabits(timeScope: timeScope, queryMode: queryMode, keyword: keyword)
        case "anniversaries":
            return await queryAnniversaries(timeScope: timeScope, keyword: keyword)
        case "finance":
            return await queryFinance(
                timeScope: timeScope,
                queryMode: queryMode,
                keyword: keyword,
                excludeKeyword: excludeKeyword
            )
        case "goals":
            return await queryGoals(keyword: keyword)
        case "thoughts":
            return await queryThoughts(timeScope: timeScope, queryMode: queryMode, keyword: keyword)
        case "health":
            return await queryHealth(timeScope: timeScope, keyword: keyword)
        case "focus":
            return await queryFocus(timeScope: timeScope, keyword: keyword)
        case "memory":
            return await queryMemories(keyword: keyword)
        case "matters":
            return await queryMatters(keyword: keyword)
        case "overview":
            return await queryOverview(timeScope: timeScope, queryMode: queryMode, keyword: keyword)
        case "all":
            if let keyword {
                return await queryAllDomains(keyword: keyword, timeScope: timeScope)
            }
            return await queryOverview(timeScope: timeScope, queryMode: queryMode, keyword: nil)
        default:
            if let keyword {
                return await queryAllDomains(keyword: keyword, timeScope: timeScope)
            }
            return await queryOverview(timeScope: timeScope, queryMode: queryMode, keyword: nil)
        }
    }

    // MARK: - 1.1 任务（含备注/子步骤/清单/优先级/已完成历史）

    private func queryTasks(
        timeScope: String,
        queryMode: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let lowerKw = keyword?.lowercased()
        let wantsHistoryOrAll = Self.shouldIncludeCompletedTasks(timeScope: timeScope, queryMode: queryMode, keyword: keyword)
        let allTasks = await dataProvider.fetchTasks(includeArchived: wantsHistoryOrAll || lowerKw != nil, now: now)

        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        let isExplicitDateWindow = (timeScope != "all")

        func matchesKeyword(_ task: ChatAgentTaskSnapshot) -> Bool {
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            if task.title.lowercased().contains(lowerKw) { return true }
            if task.desc?.lowercased().contains(lowerKw) == true { return true }
            if task.listName?.lowercased().contains(lowerKw) == true { return true }
            if task.goalTitle?.lowercased().contains(lowerKw) == true { return true }
            if task.tags.contains(where: { $0.lowercased().contains(lowerKw) }) { return true }
            if task.subtasks.contains(where: { $0.title.lowercased().contains(lowerKw) }) { return true }
            return false
        }

        let keywordMatched = allTasks.filter(matchesKeyword)
        var scoped = Self.filterTasksByWindow(
            keywordMatched,
            timeScope: timeScope,
            window: window,
            includeCompleted: wantsHistoryOrAll,
            now: now,
            calendar: calendar
        )

        var expandedToAllTime = false
        if scoped.isEmpty, lowerKw != nil, isExplicitDateWindow {
            scoped = keywordMatched
            expandedToAllTime = !scoped.isEmpty
        }

        let sortedTasks = scoped.sorted { lhs, rhs in
            if lhs.completed != rhs.completed { return !lhs.completed }
            let lDate = lhs.completed ? (lhs.completedAt ?? lhs.dueDate ?? .distantPast) : (lhs.dueDate ?? .distantFuture)
            let rDate = rhs.completed ? (rhs.completedAt ?? rhs.dueDate ?? .distantPast) : (rhs.dueDate ?? .distantFuture)
            return lhs.completed ? (lDate > rDate) : (lDate < rDate)
        }

        let pendingTasks = sortedTasks.filter { !$0.completed }
        let completedTasks = sortedTasks.filter(\.completed)
        let startOfToday = calendar.startOfDay(for: now)
        let overdueCount = pendingTasks.filter { ($0.dueDate ?? .distantFuture) < startOfToday }.count

        let taskItemsJSON: [[String: Any]] = sortedTasks.prefix(20).map { task in
            Self.serializeTask(task, now: now, calendar: calendar)
        }

        // 生成 V2 纸面卡（有真实命中才挂卡，查无数据时不贴空卡）
        let cardPayload = Self.buildTaskPaperCard(
            tasks: sortedTasks,
            timeScope: timeScope,
            queryMode: queryMode,
            keyword: keyword,
            scopeLabel: expandedToAllTime ? "全部时间" : window.label,
            now: now,
            calendar: calendar
        )
        let finalCard = cardPayload.isEmpty ? nil : cardPayload

        var result: [String: Any] = [
            "status": "ok",
            "domain": "tasks",
            "time_scope": timeScope,
            "scope_label": expandedToAllTime ? "全部时间" : window.label,
            "keyword": keyword ?? "",
            "card_rendered": finalCard != nil,
            "total_count": sortedTasks.count,
            "pending_count": pendingTasks.count,
            "completed_count": completedTasks.count,
            "overdue_count": overdueCount,
            "tasks": taskItemsJSON,
        ]
        if expandedToAllTime {
            result["expanded_to_all_time"] = true
        }
        return ChatAgentToolExecutionOutput(modelResultJSON: Self.encodeJSON(result), paperCard: finalCard)
    }

    // MARK: - 1.2 习惯（含备注/完成率/历史打卡与打卡备注）

    private func queryHabits(
        timeScope: String,
        queryMode: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let effectiveScope = (timeScope == "today" && queryMode != "list") ? "recent_30d" : timeScope
        let window = Self.resolveDateWindow(timeScope: effectiveScope, now: now, calendar: calendar)
        let allHabits = await dataProvider.fetchHabits(windowStart: window.start ?? calendar.startOfDay(for: now), windowEnd: window.end, now: now)

        let lowerKw = keyword?.lowercased()
        let filtered = allHabits.filter { habit in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            if habit.name.lowercased().contains(lowerKw) { return true }
            if habit.descriptionText?.lowercased().contains(lowerKw) == true { return true }
            if habit.recentRecords.contains(where: { $0.note?.lowercased().contains(lowerKw) == true }) { return true }
            return false
        }

        let completedTodayCount = filtered.filter(\.isCompletedToday).count
        let habitsJSON: [[String: Any]] = filtered.prefix(15).map { habit in
            Self.serializeHabit(habit)
        }

        let cardItems: [TaskQueryCardItem] = filtered.prefix(12).map { habit in
            var subtitleParts: [String] = []
            if habit.streakDays > 0 { subtitleParts.append("连续 \(habit.streakDays) 天") }
            subtitleParts.append("近7天 \(Int(habit.completionRate7d.rounded()))%")
            if let desc = Self.clip(habit.descriptionText, max: 24) {
                subtitleParts.append(desc)
            }
            return TaskQueryCardItem(
                id: habit.id.uuidString,
                entityID: habit.id.uuidString,
                kind: .habit,
                title: habit.name,
                timeText: habit.isCompletedToday ? "今日已打卡" : "今日未打卡",
                isImportant: false,
                reminderText: nil,
                isCompleted: habit.isCompletedToday,
                isOverdue: false,
                subtitleTag: subtitleParts.joined(separator: " · ")
            )
        }

        let paperCard: TaskQueryCardPayload? = cardItems.isEmpty ? nil : TaskQueryCardPayload(
            kicker: "习惯打卡 · \(window.label)",
            title: keyword != nil ? "「\(keyword!)」相关习惯" : "当前习惯",
            heroValue: "\(completedTodayCount)/\(filtered.count)",
            heroUnit: "今日完成",
            heroAccent: completedTodayCount > 0,
            progressRatio: filtered.isEmpty ? nil : Double(completedTodayCount) / Double(filtered.count),
            sections: [
                TaskQueryCardSection(id: "habits", title: "习惯状态与近况", countText: "\(filtered.count) 项", items: cardItems),
            ],
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "共 \(filtered.count) 个习惯，今日已完成 \(completedTodayCount) 个。",
            groupVoiceLabel: "习惯"
        )

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "habits",
            "time_scope": timeScope,
            "scope_label": window.label,
            "keyword": keyword ?? "",
            "card_rendered": paperCard != nil,
            "total_count": filtered.count,
            "completed_today_count": completedTodayCount,
            "habits": habitsJSON,
        ])
        return ChatAgentToolExecutionOutput(modelResultJSON: summaryJSON, paperCard: paperCard)
    }

    // MARK: - 1.3 纪念日（含备注/原始年份/周年数）

    private func queryAnniversaries(
        timeScope: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let allAnniversaries = await dataProvider.fetchAnniversaries(now: now)
        let lowerKw = keyword?.lowercased()

        let filtered = allAnniversaries.filter { ann in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return ann.title.lowercased().contains(lowerKw)
                || (ann.note?.lowercased().contains(lowerKw) == true)
                || ann.typeLabel.lowercased().contains(lowerKw)
        }
        .sorted { lhs, rhs in
            abs(lhs.daysFromToday) < abs(rhs.daysFromToday)
        }

        let itemsJSON: [[String: Any]] = filtered.prefix(15).map { ann in
            Self.serializeAnniversary(ann)
        }

        let dateFmt = Self.shortDateFormatter
        let cardItems: [TaskQueryCardItem] = filtered.prefix(12).map { ann in
            let dayDesc: String
            if ann.daysFromToday == 0 {
                dayDesc = "就是今天"
            } else if ann.daysFromToday > 0 {
                dayDesc = "还有 \(ann.daysFromToday) 天"
            } else {
                dayDesc = "已过 \(-ann.daysFromToday) 天"
            }
            var tagParts: [String] = [ann.typeLabel, dateFmt.string(from: ann.nextOccurrenceDate)]
            if ann.repeatYearly && ann.anniversaryNumber > 0 {
                tagParts.append("\(ann.originalYear)年起 · 第\(ann.anniversaryNumber)周年")
            }
            if let note = Self.clip(ann.note, max: 20) {
                tagParts.append(note)
            }
            return TaskQueryCardItem(
                id: ann.id.uuidString,
                entityID: ann.id.uuidString,
                kind: .anniversary,
                title: ann.title,
                timeText: dayDesc,
                isImportant: ann.daysFromToday >= 0 && ann.daysFromToday <= 7,
                reminderText: ann.reminderEnabled ? "已设提醒" : nil,
                isCompleted: false,
                isOverdue: false,
                subtitleTag: tagParts.joined(separator: " · ")
            )
        }

        let paperCard: TaskQueryCardPayload? = cardItems.isEmpty ? nil : TaskQueryCardPayload(
            kicker: "纪念日与重要日期",
            title: keyword != nil ? "「\(keyword!)」相关纪念日" : "纪念日清单",
            heroValue: "\(filtered.count)",
            heroUnit: "个",
            heroAccent: filtered.contains(where: { $0.daysFromToday >= 0 && $0.daysFromToday <= 7 }),
            progressRatio: nil,
            sections: [
                TaskQueryCardSection(id: "anniversaries", title: nil, countText: "\(filtered.count)", items: cardItems),
            ],
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "共找到 \(filtered.count) 个纪念日。",
            groupVoiceLabel: "纪念日"
        )

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "anniversaries",
            "time_scope": timeScope,
            "keyword": keyword ?? "",
            "card_rendered": paperCard != nil,
            "count": filtered.count,
            "anniversaries": itemsJSON,
        ])
        return ChatAgentToolExecutionOutput(modelResultJSON: summaryJSON, paperCard: paperCard)
    }

    // MARK: - 1.4 财务（含明细/备注/账户余额/项目/标签与对象/预算，严守 asOf: now）

    private func queryFinance(
        timeScope: String,
        queryMode: String,
        keyword: String?,
        excludeKeyword: String? = nil
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        let cappedEnd = min(window.end, now)

        let dataset: ChatAgentFinanceDataset
        do {
            dataset = try await dataProvider.fetchFinance(
                startDate: window.start,
                endDate: cappedEnd,
                asOf: now,
                budgetKeyword: keyword
            )
        } catch {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "error",
                    "domain": "finance",
                    "message": "读取本地账单失败，请稍后重试。",
                ])
            )
        }

        let lowerKw = keyword?.lowercased()
        let excludeTerms = Self.parseExcludeTerms(excludeKeyword)

        var excludedTransactions: [ChatAgentTransactionSnapshot] = []
        let filteredTransactions = dataset.transactions.filter { tx in
            if let lowerKw, !lowerKw.isEmpty, !Self.transactionMatches(tx, lowerKeyword: lowerKw) {
                return false
            }
            if !excludeTerms.isEmpty,
               excludeTerms.contains(where: { Self.transactionMatches(tx, lowerKeyword: $0) }) {
                excludedTransactions.append(tx)
                return false
            }
            return true
        }
        .sorted { $0.date > $1.date }

        let matchedAccounts = dataset.accounts.filter { acc in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return acc.name.lowercased().contains(lowerKw)
                || acc.typeLabel.lowercased().contains(lowerKw)
                || (acc.notes?.lowercased().contains(lowerKw) == true)
        }

        let matchedProjects = dataset.projects.filter { proj in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return proj.name.lowercased().contains(lowerKw)
                || (proj.note?.lowercased().contains(lowerKw) == true)
        }

        let expenseItems = filteredTransactions.filter(\.isExpense)
        let refundItems = filteredTransactions.filter(\.isRefund)
        let incomeItems = filteredTransactions.filter(\.isIncome)
        let grossExpense = expenseItems.reduce(0.0) { $0 + $1.amount }
        let totalRefund = refundItems.reduce(0.0) { $0 + $1.amount }
        // 净支出口径：退款冲减支出，与全 App 财务统计一致
        let totalExpense = max(0.0, grossExpense - totalRefund)
        let totalIncome = incomeItems.reduce(0.0) { $0 + $1.amount }
        let avgExpense = expenseItems.isEmpty ? 0.0 : totalExpense / Double(expenseItems.count)

        let excludedExpenseItems = excludedTransactions.filter(\.isExpense)
        let excludedRefundTotal = excludedTransactions.filter(\.isRefund).reduce(0.0) { $0 + $1.amount }
        let excludedExpenseTotal = max(0.0, excludedExpenseItems.reduce(0.0) { $0 + $1.amount } - excludedRefundTotal)

        // 确定性日均支出：基于时间窗真实天数（如 10 月 = 31 天；当月截至今）
        let windowDays: Int = {
            guard let start = window.start else { return 0 }
            let startDay = calendar.startOfDay(for: start)
            let endDay = calendar.startOfDay(for: cappedEnd)
            let diff = calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0
            return max(1, diff + 1)
        }()
        let dailyAvgExpense = windowDays > 0 ? totalExpense / Double(windowDays) : 0.0

        // 确定性全量分类汇总（覆盖全部过滤后支出，不依赖前 20 笔明细截断）
        var categoryTotals: [String: (amount: Double, count: Int)] = [:]
        for tx in expenseItems {
            let name = tx.categoryName.isEmpty ? "未分类" : tx.categoryName
            let existing = categoryTotals[name] ?? (0.0, 0)
            categoryTotals[name] = (existing.amount + tx.amount, existing.count + 1)
        }
        let categoryBreakdownJSON: [[String: Any]] = categoryTotals
            .sorted { lhs, rhs in
                if lhs.value.amount != rhs.value.amount { return lhs.value.amount > rhs.value.amount }
                return lhs.key < rhs.key
            }
            .map { name, stats in
                let ratio = grossExpense > 0 ? (stats.amount / grossExpense) * 100.0 : 0.0
                return [
                    "category": name,
                    "amount": Self.round2(stats.amount),
                    "count": stats.count,
                    "ratio_percent": Self.round2(ratio),
                ]
            }

        let dateFmt = Self.shortDateFormatter
        let isIncomeFocus = expenseItems.isEmpty && !incomeItems.isEmpty
        let displayTransactions = isIncomeFocus ? incomeItems : expenseItems
        let cardItems: [TaskQueryCardItem] = displayTransactions
            .prefix(12)
            .map { tx in
                let fallbackTitle = isIncomeFocus ? "收入" : "支出"
                let title = Self.clip(tx.note, max: 32) ?? tx.categoryName
                var subParts: [String] = [dateFmt.string(from: tx.date), tx.categoryName]
                if let account = tx.accountName, !account.isEmpty { subParts.append(account) }
                if let project = tx.projectName, !project.isEmpty { subParts.append("项目:\(project)") }
                if !tx.tags.isEmpty { subParts.append(tx.tags.prefix(2).joined(separator: "/")) }
                return TaskQueryCardItem(
                    id: tx.id.uuidString,
                    entityID: tx.id.uuidString,
                    kind: .transaction,
                    title: title.isEmpty ? fallbackTitle : title,
                    timeText: "¥\(String(format: "%.2f", tx.amount))",
                    isImportant: false,
                    reminderText: nil,
                    isCompleted: false,
                    isOverdue: false,
                    subtitleTag: subParts.joined(separator: " · ")
                )
            }

        let titlePrefix = (keyword != nil) ? "\(window.label)「\(keyword!)」" : window.label
        let excludeSuffix = (excludeKeyword != nil && !excludedExpenseItems.isEmpty)
            ? "（已剔除「\(excludeKeyword!)」\(excludedExpenseItems.count) 笔）"
            : ""
        let heroAmount = isIncomeFocus ? totalIncome : totalExpense
        let heroFormatted = String(format: "%.0f", heroAmount)
        let kindLabel = isIncomeFocus ? "收入" : "支出"

        // 仅在查到真实账单明细时展示默认纸面卡，查无数据时不贴空卡
        let paperCard: TaskQueryCardPayload? = cardItems.isEmpty ? nil : TaskQueryCardPayload(
            kicker: dataset.budgetSummary != nil ? "财务与预算 · 截至今天" : "财务轻查询 · 截至今天",
            title: "\(titlePrefix)\(kindLabel)\(excludeKeyword != nil ? "（已剔除\(excludeKeyword!)）" : "")",
            heroValue: "¥\(heroFormatted)",
            heroUnit: "\(displayTransactions.count) 笔",
            heroAccent: heroAmount > 0,
            progressRatio: dataset.budgetSummary?.progressRatio,
            sections: [
                TaskQueryCardSection(
                    id: "finance-recent",
                    title: "近期明细",
                    countText: "\(displayTransactions.count) 笔",
                    items: cardItems
                ),
            ],
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "\(titlePrefix)共 \(displayTransactions.count) 笔\(kindLabel)，合计 ¥\(String(format: "%.2f", heroAmount))\(excludeSuffix)",
            groupVoiceLabel: "\(titlePrefix)账单"
        )

        let transactionsJSON: [[String: Any]] = filteredTransactions.prefix(20).map { tx in
            Self.serializeTransaction(tx, objectTagNames: dataset.objectTagNames)
        }
        let accountsJSON: [[String: Any]] = matchedAccounts.prefix(10).map { acc in
            var dict: [String: Any] = [
                "name": acc.name,
                "type": acc.typeLabel,
                "balance": Self.round2(acc.balance),
                "is_default": acc.isDefault,
            ]
            if let notes = Self.clip(acc.notes, max: 80) {
                dict["notes"] = notes
            }
            return dict
        }
        let projectsJSON: [[String: Any]] = matchedProjects.prefix(8).map { proj in
            var dict: [String: Any] = [
                "name": proj.name,
                "status": proj.statusLabel,
                "total_expense": Self.round2(proj.totalExpense),
                "total_income": Self.round2(proj.totalIncome),
            ]
            if let budget = proj.budgetAmount { dict["budget"] = Self.round2(budget) }
            if let note = Self.clip(proj.note, max: 80) { dict["note"] = note }
            return dict
        }

        let isTrulyEmpty = filteredTransactions.isEmpty
            && (keyword != nil ? (matchedAccounts.isEmpty && matchedProjects.isEmpty) : dataset.accounts.isEmpty)

        var summaryDict: [String: Any] = [
            "status": "ok",
            "domain": "finance",
            "time_scope": timeScope,
            "scope_label": window.label,
            "query_mode": queryMode,
            "keyword": keyword ?? "",
            "exclude_keyword": excludeKeyword ?? "",
            "excluded_count": excludedExpenseItems.count,
            "excluded_expense_total": Self.round2(excludedExpenseTotal),
            "card_rendered": paperCard != nil,
            "expense_total": Self.round2(totalExpense),
            "expense_count": expenseItems.count,
            "expense_avg": Self.round2(avgExpense),
            "daily_avg_expense": Self.round2(dailyAvgExpense),
            "window_days": windowDays,
            "refund_total": Self.round2(totalRefund),
            "income_total": Self.round2(totalIncome),
            "income_count": incomeItems.count,
            "category_breakdown": categoryBreakdownJSON,
            "transactions_total_count": filteredTransactions.count,
            "transactions_truncated": filteredTransactions.count > 20,
            "is_empty": isTrulyEmpty,
            "transactions": transactionsJSON,
        ]
        if !accountsJSON.isEmpty {
            summaryDict["accounts"] = accountsJSON
            summaryDict["total_net_balance"] = Self.round2(dataset.accounts.reduce(0.0) { $0 + $1.balance })
        }
        if !projectsJSON.isEmpty {
            summaryDict["projects"] = projectsJSON
        }
        if let budget = dataset.budgetSummary {
            summaryDict["budget_limit"] = Self.round2(budget.limit)
            summaryDict["budget_remaining"] = Self.round2(budget.remaining)
            summaryDict["budget_exceeded"] = budget.remaining < 0
            summaryDict["budget_scope"] = budget.label
        } else if queryMode == "budget" {
            summaryDict["budget_configured"] = false
        }

        return ChatAgentToolExecutionOutput(modelResultJSON: Self.encodeJSON(summaryDict), paperCard: paperCard)
    }

    // MARK: - 1.5 目标（含描述/备注/进度/截止时间/关联任务与习惯）

    private func queryGoals(keyword: String?) async -> ChatAgentToolExecutionOutput {
        let allGoals = await dataProvider.fetchGoals()
        let lowerKw = keyword?.lowercased()
        let goals = allGoals.filter { goal in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return Self.goalMatches(goal, lowerKeyword: lowerKw)
        }

        let dateFmt = Self.fullDateFormatter
        let items: [TaskQueryCardItem] = goals.prefix(10).map { goal in
            var subtitleParts: [String] = []
            if let metric = goal.metricSummary, !metric.isEmpty {
                subtitleParts.append(metric)
            }
            if !goal.progressStateLabel.isEmpty {
                subtitleParts.append(goal.progressStateLabel)
            }
            if let dl = goal.deadline {
                subtitleParts.append("截止 \(dateFmt.string(from: dl))")
            }
            let rightLabel: String
            if let pct = goal.progressPercent {
                rightLabel = "\(pct)%"
            } else {
                rightLabel = Self.localizedGoalStatus(goal.status)
            }
            return TaskQueryCardItem(
                id: goal.id.uuidString,
                entityID: goal.id.uuidString,
                kind: .goal,
                title: goal.title,
                timeText: rightLabel,
                isImportant: false,
                reminderText: Self.localizedGoalStatus(goal.status),
                isCompleted: goal.status.lowercased() == "completed",
                isOverdue: false,
                subtitleTag: subtitleParts.joined(separator: " · ")
            )
        }

        let paperCard: TaskQueryCardPayload? = items.isEmpty ? nil : TaskQueryCardPayload(
            kicker: "目标概览",
            title: keyword != nil ? "「\(keyword!)」相关目标" : "当前目标",
            heroValue: "\(goals.count)",
            heroUnit: "项",
            heroAccent: false,
            progressRatio: nil,
            sections: [TaskQueryCardSection(id: "goals", title: nil, countText: "\(items.count)", items: items)],
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "",
            groupVoiceLabel: "目标"
        )

        let goalsJSON: [[String: Any]] = goals.prefix(12).map { goal in
            Self.serializeGoal(goal)
        }

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "goals",
            "keyword": keyword ?? "",
            "card_rendered": paperCard != nil,
            "count": goals.count,
            "goals": goalsJSON,
        ])
        return ChatAgentToolExecutionOutput(modelResultJSON: summaryJSON, paperCard: paperCard)
    }

    // MARK: - 1.6 想法（含日期/心情/标签/主题 + 严格 aiVisible 隐私过滤）

    private func queryThoughts(
        timeScope: String,
        queryMode: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let lowerKw = keyword?.lowercased()
        let visibleThoughts = await dataProvider.fetchAIVisibleThoughts()

        let keywordMatched = visibleThoughts.filter { thought in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return Self.thoughtMatches(thought, lowerKeyword: lowerKw)
        }

        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        var scoped: [ChatAgentThoughtSnapshot]
        if let start = window.start, timeScope != "all" {
            scoped = keywordMatched.filter { $0.createdAt >= start && $0.createdAt <= window.end }
        } else {
            scoped = keywordMatched
        }

        var expandedToAllTime = false
        if scoped.isEmpty, lowerKw != nil, timeScope != "all" {
            scoped = keywordMatched
            expandedToAllTime = !scoped.isEmpty
        }

        let sorted = scoped.sorted { $0.createdAt > $1.createdAt }
        let itemsJSON: [[String: Any]] = sorted.prefix(12).map { thought in
            Self.serializeThought(thought, maxContentLength: 240)
        }

        var result: [String: Any] = [
            "status": "ok",
            "domain": "thoughts",
            "time_scope": timeScope,
            "scope_label": expandedToAllTime ? "全部时间" : window.label,
            "query_mode": queryMode,
            "keyword": keyword ?? "",
            "card_rendered": false,
            "privacy_filtered": true,
            "count": sorted.count,
            "thoughts": itemsJSON,
        ]
        if expandedToAllTime {
            result["expanded_to_all_time"] = true
        }
        return ChatAgentToolExecutionOutput(modelResultJSON: Self.encodeJSON(result))
    }

    // MARK: - 1.7 健康（睡眠/运动/身体负荷/心率/HRV/体重/情绪，零新增权限 + macOS 降级）

    private func queryHealth(
        timeScope: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let effectiveScope = (timeScope == "all") ? "recent_30d" : timeScope
        let window = Self.resolveDateWindow(timeScope: effectiveScope, now: now, calendar: calendar)
        let startDate = window.start ?? calendar.startOfDay(for: now)
        let cappedEnd = min(window.end, now)

        let health = await dataProvider.fetchHealth(startDate: startDate, endDate: cappedEnd, now: now)

        var dict: [String: Any] = [
            "status": health.availability == .available ? "ok" : health.availability.rawValue,
            "domain": "health",
            "time_scope": effectiveScope,
            "scope_label": window.label,
            "keyword": keyword ?? "",
            "has_data": health.hasAnyData,
            "card_rendered": false,
        ]
        if let msg = health.message { dict["message"] = msg }
        if let totalSteps = health.totalSteps { dict["total_steps"] = totalSteps }
        if let avgSteps = health.avgDailySteps { dict["avg_daily_steps"] = avgSteps }
        if let avgActive = health.avgActiveMinutes { dict["avg_active_minutes"] = avgActive }
        if let avgStand = health.avgStandHours { dict["avg_stand_hours"] = avgStand }
        if let weight = health.latestWeightKg { dict["latest_weight_kg"] = weight }
        if let bodyFat = health.latestBodyFatPercent { dict["latest_body_fat_percent"] = bodyFat }
        if let rhr = health.avgRestingHeartRate { dict["avg_resting_heart_rate_bpm"] = rhr }
        if let hrv = health.avgHrvMs { dict["avg_hrv_ms"] = hrv }
        if let bodyLoad = health.bodyLoadSummary { dict["body_load_summary"] = bodyLoad }
        if let peak = health.bodyLoadPeakWindow { dict["body_load_peak_window"] = peak }
        if let calibration = health.bodyLoadCalibration { dict["body_load_calibration"] = calibration }

        if !health.sleepNights.isEmpty {
            dict["sleep_nights"] = health.sleepNights.map { night in
                var s: [String: Any] = [
                    "date": night.dateText,
                    "asleep_hours": night.asleepHours,
                ]
                if let bed = night.bedTimeText { s["bed_time"] = bed }
                if let wake = night.wakeTimeText { s["wake_time"] = wake }
                if let deep = night.deepHours { s["deep_hours"] = deep }
                if let rem = night.remHours { s["rem_hours"] = rem }
                if let awake = night.awakeInterruptions { s["awake_interruptions"] = awake }
                return s
            }
        }

        if !health.workouts.isEmpty {
            dict["workouts"] = health.workouts.map { w in
                var item: [String: Any] = [
                    "date": w.dateText,
                    "type": w.typeName,
                    "duration_minutes": w.durationMinutes,
                    "source": w.sourceName,
                ]
                if let km = w.distanceKm { item["distance_km"] = km }
                if let kcal = w.kilocalories { item["kilocalories"] = kcal }
                if let hr = w.averageHeartRate { item["avg_heart_rate_bpm"] = hr }
                return item
            }
        }

        if !health.moodDistribution.isEmpty {
            dict["mood_distribution"] = health.moodDistribution
            dict["recent_mood_records"] = health.recentMoodRecords.map { m in
                [
                    "date": m.dateText,
                    "mood": m.mood,
                    "snippet": m.snippet,
                ] as [String: Any]
            }
        }

        return ChatAgentToolExecutionOutput(modelResultJSON: Self.encodeJSON(dict), paperCard: nil)
    }

    // MARK: - 1.8 专注记录

    private func queryFocus(
        timeScope: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        let sessions = await dataProvider.fetchFocusSessions(startDate: window.start, endDate: min(window.end, now))

        let lowerKw = keyword?.lowercased()
        let filtered = sessions.filter { s in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return (s.bindingTitle?.lowercased().contains(lowerKw) == true)
                || s.bindingKind.lowercased().contains(lowerKw)
                || s.themeLabel.lowercased().contains(lowerKw)
        }

        let totalMinutes = filtered.reduce(0) { $0 + $1.spentMinutes }
        let completedCount = filtered.filter(\.completed).count
        let dateTimeFmt = Self.dateTimeFormatter

        let sessionsJSON: [[String: Any]] = filtered.prefix(15).map { s in
            var item: [String: Any] = [
                "started_at": dateTimeFmt.string(from: s.startedAt),
                "spent_minutes": s.spentMinutes,
                "planned_minutes": s.plannedMinutes,
                "completed": s.completed,
                "binding_kind": s.bindingKind,
            ]
            if let title = s.bindingTitle, !title.isEmpty {
                item["binding_title"] = title
            }
            return item
        }

        let cardItems: [TaskQueryCardItem] = filtered.prefix(10).map { s in
            TaskQueryCardItem(
                id: s.id.uuidString,
                entityID: s.id.uuidString,
                kind: .task,
                title: s.bindingTitle?.isEmpty == false ? s.bindingTitle! : "自由专注",
                timeText: "\(s.spentMinutes) 分钟",
                isImportant: false,
                reminderText: nil,
                isCompleted: s.completed,
                isOverdue: false,
                subtitleTag: "\(dateTimeFmt.string(from: s.startedAt)) · \(s.bindingKind)"
            )
        }

        let paperCard: TaskQueryCardPayload? = cardItems.isEmpty ? nil : TaskQueryCardPayload(
            kicker: "专注记录 · \(window.label)",
            title: keyword != nil ? "「\(keyword!)」专注统计" : "\(window.label)专注记录",
            heroValue: "\(totalMinutes)",
            heroUnit: "分钟",
            heroAccent: totalMinutes > 0,
            progressRatio: nil,
            sections: [
                TaskQueryCardSection(id: "focus-sessions", title: "专注明细", countText: "\(filtered.count) 次", items: cardItems),
            ],
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "\(window.label)共专注 \(filtered.count) 次，累计 \(totalMinutes) 分钟。",
            groupVoiceLabel: "专注记录"
        )

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "focus",
            "time_scope": timeScope,
            "scope_label": window.label,
            "keyword": keyword ?? "",
            "card_rendered": paperCard != nil,
            "session_count": filtered.count,
            "completed_count": completedCount,
            "total_minutes": totalMinutes,
            "sessions": sessionsJSON,
        ])
        return ChatAgentToolExecutionOutput(modelResultJSON: summaryJSON, paperCard: paperCard)
    }

    // MARK: - 1.9 今日生活概览（含今日重点安排 + 待办 + 习惯 + 纪念日 + 今日财务/专注简况）

    private func queryOverview(
        timeScope: String,
        queryMode: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        let start = window.start ?? calendar.startOfDay(for: now)
        let cappedEnd = min(window.end, now)

        async let tasksFuture = dataProvider.fetchTasks(includeArchived: false, now: now)
        async let habitsFuture = dataProvider.fetchHabits(windowStart: start, windowEnd: window.end, now: now)
        async let anniversariesFuture = dataProvider.fetchAnniversaries(now: now)
        async let todayPlanFuture = dataProvider.fetchTodayPlan(now: now, calendar: calendar)
        async let focusFuture = dataProvider.fetchFocusSessions(startDate: start, endDate: cappedEnd)
        async let financeFuture: ChatAgentFinanceDataset? = try? dataProvider.fetchFinance(
            startDate: start,
            endDate: cappedEnd,
            asOf: now,
            budgetKeyword: nil
        )

        let tasks = await tasksFuture
        let habits = await habitsFuture
        let anniversaries = await anniversariesFuture
        let todayPlan = await todayPlanFuture
        let focusSessions = await focusFuture
        let financeDataset = await financeFuture

        var filter = TaskQueryEngine.parseFilter(
            extractedData: [
                "timeScope": timeScope,
                "queryMode": queryMode,
                "keyword": keyword ?? "",
            ],
            originalInput: keyword
        )
        filter.includeHabits = true
        filter.includeAnniversaries = true

        let sourceTasks = tasks.map { task in
            TaskQuerySourceTask(
                id: task.id,
                title: task.title,
                desc: task.desc,
                dueDate: task.dueDate,
                isAllDay: task.isAllDay,
                completed: task.completed,
                completedAt: task.completedAt,
                isHighPriority: task.isHighPriority,
                reminderSummary: task.reminderSummary,
                listName: task.listName
            )
        }
        let sourceHabits = habits.map { h in
            TaskQuerySourceHabit(id: h.id, name: h.name, isCompletedToday: h.isCompletedToday, streakDays: h.streakDays)
        }
        let sourceAnniversaries = anniversaries.map { ann in
            TaskQuerySourceAnniversary(
                id: ann.id,
                title: ann.title,
                occurrenceDate: ann.nextOccurrenceDate,
                reminderText: ann.reminderEnabled ? "已设提醒" : nil
            )
        }

        let payload = TaskQueryEngine.buildPayload(
            filter: filter,
            tasks: sourceTasks,
            habits: sourceHabits,
            anniversaries: sourceAnniversaries,
            now: now,
            calendar: calendar
        )
        let finalCard = payload.isEmpty ? nil : payload

        let scopedTasks = Self.filterTasksByWindow(
            tasks,
            timeScope: timeScope,
            window: window,
            includeCompleted: true,
            now: now,
            calendar: calendar
        )

        var todayPlanDict: [String: Any] = [
            "state": todayPlan.stateLabel,
            "has_active_plan": todayPlan.hasActivePlan,
        ]
        if todayPlan.hasActivePlan {
            todayPlanDict["focus_entries"] = todayPlan.focusEntries.prefix(10).map { entry in
                var item: [String: Any] = [
                    "task_title": entry.taskTitle,
                    "completed": entry.isCompleted,
                    "is_must": entry.isMust,
                ]
                if let step = entry.stepTitle { item["step_title"] = step }
                return item
            }
            if !todayPlan.deferredTaskTitles.isEmpty {
                todayPlanDict["deferred_tasks"] = Array(todayPlan.deferredTaskTitles.prefix(6))
            }
        }

        let todayExpense = (financeDataset?.transactions ?? []).filter(\.isExpense).reduce(0.0) { $0 + $1.amount }
        let todayExpenseCount = (financeDataset?.transactions ?? []).filter(\.isExpense).count
        let focusMinutes = focusSessions.reduce(0) { $0 + $1.spentMinutes }

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "overview",
            "time_scope": timeScope,
            "scope_label": window.label,
            "card_rendered": finalCard != nil,
            "today_plan": todayPlanDict,
            "tasks_count": scopedTasks.count,
            "overdue_count": payload.overdueItems.count,
            "tasks": scopedTasks.prefix(12).map { Self.serializeTask($0, now: now, calendar: calendar) },
            "habits_completed_today": habits.filter(\.isCompletedToday).count,
            "habits_total": habits.count,
            "habits": habits.prefix(8).map { Self.serializeHabit($0, maxRecords: 2) },
            "upcoming_anniversaries": anniversaries.filter { $0.daysFromToday >= 0 && $0.daysFromToday <= 14 }.prefix(5).map { Self.serializeAnniversary($0) },
            "finance_expense_total": Self.round2(todayExpense),
            "finance_expense_count": todayExpenseCount,
            "focus_minutes": focusMinutes,
            "focus_sessions_count": focusSessions.count,
        ])
        return ChatAgentToolExecutionOutput(modelResultJSON: summaryJSON, paperCard: finalCard)
    }

    // MARK: - 1.10 跨模块全域检索（domain = "all"）

    private func queryAllDomains(
        keyword: String,
        timeScope: String
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let lowerKw = keyword.lowercased()
        let useTimeWindow = (timeScope != "all" && timeScope != "today")
        let window = Self.resolveDateWindow(timeScope: useTimeWindow ? timeScope : "all", now: now, calendar: calendar)
        let habitWindowStart = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now)) ?? now

        async let tasksFuture = dataProvider.fetchTasks(includeArchived: true, now: now)
        async let financeFuture: ChatAgentFinanceDataset? = try? dataProvider.fetchFinance(
            startDate: useTimeWindow ? window.start : nil,
            endDate: now,
            asOf: now,
            budgetKeyword: nil
        )
        async let thoughtsFuture = dataProvider.fetchAIVisibleThoughts()
        async let goalsFuture = dataProvider.fetchGoals()
        async let habitsFuture = dataProvider.fetchHabits(windowStart: habitWindowStart, windowEnd: now, now: now)
        async let anniversariesFuture = dataProvider.fetchAnniversaries(now: now)
        async let focusFuture = dataProvider.fetchFocusSessions(startDate: useTimeWindow ? window.start : nil, endDate: now)
        async let todayPlanFuture = dataProvider.fetchTodayPlan(now: now, calendar: calendar)

        let allTasks = await tasksFuture
        let financeDataset = await financeFuture
        let allThoughts = await thoughtsFuture
        let allGoals = await goalsFuture
        let allHabits = await habitsFuture
        let allAnniversaries = await anniversariesFuture
        let allFocus = await focusFuture
        let todayPlan = await todayPlanFuture

        // 1. 任务命中（标题/备注/子步骤/清单/目标/标签；有显式时间窗口时按窗口过滤，0 命中再扩全时间）
        let allMatchedTasks = allTasks.filter { task in
            task.title.lowercased().contains(lowerKw)
                || (task.desc?.lowercased().contains(lowerKw) == true)
                || (task.listName?.lowercased().contains(lowerKw) == true)
                || (task.goalTitle?.lowercased().contains(lowerKw) == true)
                || task.tags.contains(where: { $0.lowercased().contains(lowerKw) })
                || task.subtasks.contains(where: { $0.title.lowercased().contains(lowerKw) })
        }
        let scopedMatchedTasks: [ChatAgentTaskSnapshot]
        if useTimeWindow {
            scopedMatchedTasks = Self.filterTasksByWindow(
                allMatchedTasks,
                timeScope: timeScope,
                window: window,
                includeCompleted: true,
                now: now,
                calendar: calendar
            )
        } else {
            scopedMatchedTasks = allMatchedTasks
        }
        let matchedTasks = (scopedMatchedTasks.isEmpty && useTimeWindow ? allMatchedTasks : scopedMatchedTasks)
            .sorted { !$0.completed && $1.completed }

        // 2. 财务命中（分类/商户/补充备注/账户/项目/标签与对象）
        let matchedTransactions = (financeDataset?.transactions ?? [])
            .filter { Self.transactionMatches($0, lowerKeyword: lowerKw) }
            .sorted { $0.date > $1.date }
        let matchedProjects = (financeDataset?.projects ?? []).filter {
            $0.name.lowercased().contains(lowerKw) || ($0.note?.lowercased().contains(lowerKw) == true)
        }
        let matchedAccounts = (financeDataset?.accounts ?? []).filter {
            $0.name.lowercased().contains(lowerKw) || ($0.notes?.lowercased().contains(lowerKw) == true)
        }

        // 3. 想法命中（已由 provider 严守 ThoughtAIAudience.aiVisibleOnly；有显式时间窗口时优先按窗口过滤）
        let allMatchedThoughts = allThoughts.filter { Self.thoughtMatches($0, lowerKeyword: lowerKw) }
        let scopedMatchedThoughts: [ChatAgentThoughtSnapshot]
        if useTimeWindow, let start = window.start {
            scopedMatchedThoughts = allMatchedThoughts.filter { $0.createdAt >= start && $0.createdAt <= window.end }
        } else {
            scopedMatchedThoughts = allMatchedThoughts
        }
        let matchedThoughts = (scopedMatchedThoughts.isEmpty && useTimeWindow ? allMatchedThoughts : scopedMatchedThoughts)
            .sorted { $0.createdAt > $1.createdAt }

        // 4. 目标命中
        let matchedGoals = allGoals.filter { Self.goalMatches($0, lowerKeyword: lowerKw) }

        // 5. 习惯命中（名称/备注/打卡备注）
        let matchedHabits = allHabits.filter { habit in
            habit.name.lowercased().contains(lowerKw)
                || (habit.descriptionText?.lowercased().contains(lowerKw) == true)
                || habit.recentRecords.contains(where: { $0.note?.lowercased().contains(lowerKw) == true })
        }

        // 6. 纪念日命中
        let matchedAnniversaries = allAnniversaries.filter { ann in
            ann.title.lowercased().contains(lowerKw)
                || (ann.note?.lowercased().contains(lowerKw) == true)
        }

        // 7. 专注命中
        let matchedFocus = allFocus.filter { s in
            (s.bindingTitle?.lowercased().contains(lowerKw) == true)
                || s.themeLabel.lowercased().contains(lowerKw)
        }

        // 8. 今日重点安排命中
        let matchedTodayEntries = todayPlan.focusEntries.filter { entry in
            entry.taskTitle.lowercased().contains(lowerKw)
                || (entry.stepTitle?.lowercased().contains(lowerKw) == true)
        }

        var domainsDict: [String: Any] = [:]
        var matchedDomains: [String] = []
        var cardSections: [TaskQueryCardSection] = []
        let dateFmt = Self.shortDateFormatter

        if !matchedTasks.isEmpty {
            matchedDomains.append("tasks")
            domainsDict["tasks"] = [
                "count": matchedTasks.count,
                "items": matchedTasks.prefix(5).map { Self.serializeTask($0, now: now, calendar: calendar) },
            ]
            cardSections.append(TaskQueryCardSection(
                id: "all-tasks",
                title: "任务与日程",
                countText: "\(matchedTasks.count) 项",
                items: matchedTasks.prefix(4).map { t in
                    TaskQueryCardItem(
                        id: t.id.uuidString,
                        entityID: t.id.uuidString,
                        kind: .task,
                        title: t.title,
                        timeText: t.completed ? "已完成" : (t.dueDate.map { dateFmt.string(from: $0) } ?? "未设日期"),
                        isImportant: t.isHighPriority,
                        reminderText: nil,
                        isCompleted: t.completed,
                        isOverdue: false,
                        subtitleTag: Self.clip(t.desc, max: 24) ?? t.listName
                    )
                }
            ))
        }

        if !matchedTransactions.isEmpty || !matchedProjects.isEmpty || !matchedAccounts.isEmpty {
            matchedDomains.append("finance")
            let expSum = matchedTransactions.filter(\.isExpense).reduce(0.0) { $0 + $1.amount }
            let incSum = matchedTransactions.filter(\.isIncome).reduce(0.0) { $0 + $1.amount }
            var finBucket: [String: Any] = [
                "transaction_count": matchedTransactions.count,
                "expense_total": Self.round2(expSum),
                "income_total": Self.round2(incSum),
                "transactions": matchedTransactions.prefix(5).map {
                    Self.serializeTransaction($0, objectTagNames: financeDataset?.objectTagNames ?? [])
                },
            ]
            if !matchedProjects.isEmpty {
                finBucket["projects"] = matchedProjects.prefix(4).map { proj in
                    ["name": proj.name, "total_expense": Self.round2(proj.totalExpense), "note": proj.note ?? ""] as [String: Any]
                }
            }
            if !matchedAccounts.isEmpty {
                finBucket["accounts"] = matchedAccounts.prefix(4).map { acc in
                    ["name": acc.name, "balance": Self.round2(acc.balance), "notes": acc.notes ?? ""] as [String: Any]
                }
            }
            domainsDict["finance"] = finBucket

            if !matchedTransactions.isEmpty {
                cardSections.append(TaskQueryCardSection(
                    id: "all-finance",
                    title: "账单明细",
                    countText: "\(matchedTransactions.count) 笔",
                    items: matchedTransactions.prefix(4).map { tx in
                        TaskQueryCardItem(
                            id: tx.id.uuidString,
                            entityID: tx.id.uuidString,
                            kind: .transaction,
                            title: Self.clip(tx.note, max: 28) ?? tx.categoryName,
                            timeText: "¥\(String(format: "%.2f", tx.amount))",
                            isImportant: false,
                            reminderText: nil,
                            isCompleted: false,
                            isOverdue: false,
                            subtitleTag: "\(dateFmt.string(from: tx.date)) · \(tx.categoryName)"
                        )
                    }
                ))
            }
        }

        if !matchedThoughts.isEmpty {
            matchedDomains.append("thoughts")
            domainsDict["thoughts"] = [
                "count": matchedThoughts.count,
                "privacy_filtered": true,
                "items": matchedThoughts.prefix(5).map { Self.serializeThought($0, maxContentLength: 180) },
            ]
        }

        if !matchedGoals.isEmpty {
            matchedDomains.append("goals")
            domainsDict["goals"] = [
                "count": matchedGoals.count,
                "items": matchedGoals.prefix(4).map { Self.serializeGoal($0) },
            ]
            cardSections.append(TaskQueryCardSection(
                id: "all-goals",
                title: "目标",
                countText: "\(matchedGoals.count) 项",
                items: matchedGoals.prefix(3).map { g in
                    TaskQueryCardItem(
                        id: g.id.uuidString,
                        entityID: g.id.uuidString,
                        kind: .goal,
                        title: g.title,
                        timeText: Self.localizedGoalStatus(g.status),
                        isImportant: false,
                        reminderText: nil,
                        isCompleted: g.status.lowercased() == "completed",
                        isOverdue: false,
                        subtitleTag: g.progressPercent.map { "进度 \($0)%" } ?? g.progressStateLabel
                    )
                }
            ))
        }

        if !matchedHabits.isEmpty {
            matchedDomains.append("habits")
            domainsDict["habits"] = [
                "count": matchedHabits.count,
                "items": matchedHabits.prefix(4).map { Self.serializeHabit($0, maxRecords: 3) },
            ]
        }

        if !matchedAnniversaries.isEmpty {
            matchedDomains.append("anniversaries")
            domainsDict["anniversaries"] = [
                "count": matchedAnniversaries.count,
                "items": matchedAnniversaries.prefix(4).map { Self.serializeAnniversary($0) },
            ]
            cardSections.append(TaskQueryCardSection(
                id: "all-anniversaries",
                title: "纪念日",
                countText: "\(matchedAnniversaries.count) 个",
                items: matchedAnniversaries.prefix(3).map { ann in
                    TaskQueryCardItem(
                        id: ann.id.uuidString,
                        entityID: ann.id.uuidString,
                        kind: .anniversary,
                        title: ann.title,
                        timeText: ann.daysFromToday >= 0 ? "还有 \(ann.daysFromToday) 天" : "已过 \(-ann.daysFromToday) 天",
                        isImportant: false,
                        reminderText: nil,
                        isCompleted: false,
                        isOverdue: false,
                        subtitleTag: ann.typeLabel
                    )
                }
            ))
        }

        if !matchedFocus.isEmpty {
            matchedDomains.append("focus")
            domainsDict["focus"] = [
                "count": matchedFocus.count,
                "total_minutes": matchedFocus.reduce(0) { $0 + $1.spentMinutes },
                "items": matchedFocus.prefix(4).map { s in
                    [
                        "started_at": Self.dateTimeFormatter.string(from: s.startedAt),
                        "spent_minutes": s.spentMinutes,
                        "binding_title": s.bindingTitle ?? "自由专注",
                    ] as [String: Any]
                },
            ]
        }

        if !matchedTodayEntries.isEmpty {
            matchedDomains.append("today_plan")
            domainsDict["today_plan"] = matchedTodayEntries.prefix(5).map { e in
                [
                    "task_title": e.taskTitle,
                    "step_title": e.stepTitle ?? "",
                    "completed": e.isCompleted,
                    "is_must": e.isMust,
                ] as [String: Any]
            }
        }

        let totalHits = matchedTasks.count
            + matchedTransactions.count
            + matchedProjects.count
            + matchedAccounts.count
            + matchedThoughts.count
            + matchedGoals.count
            + matchedHabits.count
            + matchedAnniversaries.count
            + matchedFocus.count

        let paperCard: TaskQueryCardPayload? = cardSections.isEmpty ? nil : TaskQueryCardPayload(
            kicker: "全域检索 · 跨模块命中",
            title: "关于「\(keyword)」",
            heroValue: "\(totalHits)",
            heroUnit: "条记录",
            heroAccent: totalHits > 0,
            progressRatio: nil,
            sections: cardSections,
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "在 \(matchedDomains.count) 个模块中找到了 \(totalHits) 条与「\(keyword)」相关的记录。",
            groupVoiceLabel: keyword
        )

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "all",
            "keyword": keyword,
            "time_scope": useTimeWindow ? timeScope : "all",
            "card_rendered": paperCard != nil,
            "total_hits": totalHits,
            "matched_domains": matchedDomains,
            "results": domainsDict,
        ])
        return ChatAgentToolExecutionOutput(modelResultJSON: summaryJSON, paperCard: paperCard)
    }

    // MARK: - 2. 深度分析触发闸门

    private func executeLaunchDeepAnalysis(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let analysisType = (args["analysis_type"] as? String) ?? "deep_analysis"
        let question = (args["question"] as? String) ?? ""
        let explicitRequest = (args["explicit_request"] as? Bool) ?? false

        let trigger = ChatAgentDeepAnalysisTrigger(
            analysisType: analysisType,
            question: question,
            explicitRequest: explicitRequest
        )

        let statusText = explicitRequest
            ? "已交由客户端启动云端深度分析，请用 1 句话简短告知用户正在后台分析，无需重复调用。"
            : "已交由客户端弹出深度分析确认卡（明示预计耗时与积分），请用 1 句话温和询问用户是否确认启动，不要声称已开始分析。"

        return ChatAgentToolExecutionOutput(
            modelResultJSON: Self.encodeJSON([
                "status": explicitRequest ? "launched" : "awaiting_user_confirmation",
                "analysis_type": analysisType,
                "explicit_request": explicitRequest,
                "message": statusText,
            ]),
            deepAnalysisRequest: trigger
        )
    }

    // MARK: - 确定性日期窗口解析（支持相对范围与 YYYY-MM-DD 具体日期）

    struct ResolvedDateWindow: Sendable {
        let start: Date?
        let end: Date
        let label: String
    }

    static func resolveDateWindow(
        timeScope: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ResolvedDateWindow {
        let todayStart = calendar.startOfDay(for: now)
        let todayEnd = calendar.date(byAdding: .day, value: 1, to: todayStart)?.addingTimeInterval(-1) ?? now
        let trimmed = timeScope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 支持日期区间 YYYY-MM-DD..YYYY-MM-DD 或 YYYY-MM-DD~YYYY-MM-DD
        if let rangeWindow = Self.parseISODateRange(trimmed, calendar: calendar) {
            return rangeWindow
        }

        // 支持具体日期 YYYY-MM-DD
        if let exactDate = Self.parseISODate(trimmed, calendar: calendar) {
            let dayStart = calendar.startOfDay(for: exactDate)
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)?.addingTimeInterval(-1) ?? dayStart
            return ResolvedDateWindow(start: dayStart, end: dayEnd, label: trimmed)
        }

        // 支持具体月份 YYYY-MM（如 2026-10）
        if let monthWindow = Self.parseISOMonth(trimmed, calendar: calendar) {
            return monthWindow
        }

        // 支持具体年份 YYYY（如 2025）
        if let yearWindow = Self.parseISOYear(trimmed, calendar: calendar) {
            return yearWindow
        }

        switch trimmed {
        case "today":
            return ResolvedDateWindow(start: todayStart, end: todayEnd, label: "今天")
        case "tomorrow":
            let tStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart
            let tEnd = calendar.date(byAdding: .day, value: 2, to: todayStart)?.addingTimeInterval(-1) ?? tStart
            return ResolvedDateWindow(start: tStart, end: tEnd, label: "明天")
        case "yesterday":
            let yStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart
            let yEnd = todayStart.addingTimeInterval(-1)
            return ResolvedDateWindow(start: yStart, end: yEnd, label: "昨天")
        case "this_week":
            let weekInterval = calendar.dateInterval(of: .weekOfYear, for: now)
            return ResolvedDateWindow(start: weekInterval?.start ?? todayStart, end: weekInterval?.end.addingTimeInterval(-1) ?? now, label: "本周")
        case "last_week":
            let thisWeekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? todayStart
            let lastWeekStart = calendar.date(byAdding: .day, value: -7, to: thisWeekStart) ?? thisWeekStart
            return ResolvedDateWindow(start: lastWeekStart, end: thisWeekStart.addingTimeInterval(-1), label: "上周")
        case "next_week":
            let thisWeekEnd = calendar.dateInterval(of: .weekOfYear, for: now)?.end ?? todayStart
            let nextWeekEnd = calendar.date(byAdding: .day, value: 7, to: thisWeekEnd)?.addingTimeInterval(-1) ?? thisWeekEnd
            return ResolvedDateWindow(start: thisWeekEnd, end: nextWeekEnd, label: "下周")
        case "this_month":
            let monthInterval = calendar.dateInterval(of: .month, for: now)
            return ResolvedDateWindow(start: monthInterval?.start ?? todayStart, end: monthInterval?.end.addingTimeInterval(-1) ?? now, label: "本月")
        case "last_month":
            let thisMonthStart = calendar.dateInterval(of: .month, for: now)?.start ?? todayStart
            let lastMonthStart = calendar.date(byAdding: .month, value: -1, to: thisMonthStart) ?? thisMonthStart
            return ResolvedDateWindow(start: lastMonthStart, end: thisMonthStart.addingTimeInterval(-1), label: "上个月")
        case "recent_7d":
            let start = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
            return ResolvedDateWindow(start: start, end: now, label: "近 7 天")
        case "recent_30d":
            let start = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
            return ResolvedDateWindow(start: start, end: now, label: "近 30 天")
        case "this_year":
            let yearStart = calendar.dateInterval(of: .year, for: now)?.start ?? todayStart
            return ResolvedDateWindow(start: yearStart, end: now, label: "今年")
        case "last_year":
            let thisYearStart = calendar.dateInterval(of: .year, for: now)?.start ?? todayStart
            let lastYearStart = calendar.date(byAdding: .year, value: -1, to: thisYearStart) ?? thisYearStart
            return ResolvedDateWindow(start: lastYearStart, end: thisYearStart.addingTimeInterval(-1), label: "去年")
        case "all":
            return ResolvedDateWindow(start: nil, end: Date.distantFuture, label: "全部时间")
        case "overdue":
            return ResolvedDateWindow(start: nil, end: todayStart.addingTimeInterval(-1), label: "已逾期")
        default:
            let start = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
            return ResolvedDateWindow(start: start, end: now, label: "近期")
        }
    }

    // MARK: - 序列化与匹配 Helpers

    nonisolated static func localizedGoalStatus(_ rawStatus: String) -> String {
        switch rawStatus.lowercased() {
        case "active", "in_progress": return "进行中"
        case "completed", "done": return "已完成"
        case "paused": return "已暂停"
        case "archived": return "已归档"
        default: return "进行中"
        }
    }

    private static func shouldIncludeCompletedTasks(timeScope: String, queryMode: String, keyword: String?) -> Bool {
        if queryMode == "search" || queryMode == "summary" || queryMode == "trend" { return true }
        let historicalScopes: Set<String> = ["yesterday", "last_week", "last_month", "recent_7d", "recent_30d", "this_year", "all"]
        if historicalScopes.contains(timeScope) { return true }
        if let kw = keyword, kw.contains("已完成") || kw.contains("做完") || kw.contains("历史") { return true }
        return false
    }

    private static func filterTasksByWindow(
        _ tasks: [ChatAgentTaskSnapshot],
        timeScope: String,
        window: ResolvedDateWindow,
        includeCompleted: Bool,
        now: Date,
        calendar: Calendar
    ) -> [ChatAgentTaskSnapshot] {
        let startOfToday = calendar.startOfDay(for: now)
        return tasks.filter { task in
            if !includeCompleted && task.completed { return false }
            if timeScope == "all" { return true }
            if timeScope == "overdue" {
                guard let due = task.dueDate else { return false }
                return !task.completed && due < startOfToday
            }
            guard let start = window.start else { return true }
            if let due = task.dueDate, due >= start && due <= window.end {
                return true
            }
            if task.completed, let doneAt = task.completedAt, doneAt >= start && doneAt <= window.end {
                return true
            }
            return false
        }
    }

    private static func buildTaskPaperCard(
        tasks: [ChatAgentTaskSnapshot],
        timeScope: String,
        queryMode: String,
        keyword: String?,
        scopeLabel: String,
        now: Date,
        calendar: Calendar
    ) -> TaskQueryCardPayload {
        let startOfToday = calendar.startOfDay(for: now)
        let dateFmt = Self.shortDateFormatter
        let items: [TaskQueryCardItem] = tasks.prefix(12).map { task in
            let isOverdue = !task.completed && (task.dueDate.map { $0 < startOfToday } ?? false)
            var subParts: [String] = []
            if let list = task.listName, !list.isEmpty { subParts.append(list) }
            if !task.subtasks.isEmpty {
                let done = task.subtasks.filter(\.isChecked).count
                subParts.append("子步骤 \(done)/\(task.subtasks.count)")
            }
            if let desc = Self.clip(task.desc, max: 20) { subParts.append(desc) }

            let timeText: String
            if task.completed {
                timeText = task.completedAt.map { "\(dateFmt.string(from: $0)) 完成" } ?? "已完成"
            } else if let due = task.dueDate {
                timeText = dateFmt.string(from: due)
            } else {
                timeText = "无日期"
            }

            return TaskQueryCardItem(
                id: task.id.uuidString,
                entityID: task.id.uuidString,
                kind: .task,
                title: task.title,
                timeText: timeText,
                isImportant: task.isHighPriority,
                reminderText: task.reminderSummary,
                isCompleted: task.completed,
                isOverdue: isOverdue,
                subtitleTag: subParts.isEmpty ? nil : subParts.joined(separator: " · ")
            )
        }

        let pendingCount = tasks.filter { !$0.completed }.count
        let title = keyword != nil ? "「\(keyword!)」相关任务" : "\(scopeLabel)任务"
        return TaskQueryCardPayload(
            kicker: "任务日程 · \(scopeLabel)",
            title: title,
            heroValue: "\(tasks.count)",
            heroUnit: pendingCount == tasks.count ? "项待办" : "项（待办 \(pendingCount)）",
            heroAccent: pendingCount > 0,
            progressRatio: nil,
            sections: items.isEmpty ? [] : [
                TaskQueryCardSection(id: "tasks-list", title: nil, countText: "\(tasks.count) 项", items: items),
            ],
            overdueItems: [],
            isEmpty: items.isEmpty,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "共找到 \(tasks.count) 项任务。",
            groupVoiceLabel: title
        )
    }

    private static func transactionMatches(_ tx: ChatAgentTransactionSnapshot, lowerKeyword: String) -> Bool {
        if tx.categoryName.lowercased().contains(lowerKeyword) { return true }
        if tx.parentCategoryName?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.note?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.remark?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.accountName?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.projectName?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.tags.contains(where: { $0.lowercased().contains(lowerKeyword) }) { return true }
        return false
    }

    private static func thoughtMatches(_ thought: ChatAgentThoughtSnapshot, lowerKeyword: String) -> Bool {
        if thought.content.lowercased().contains(lowerKeyword) { return true }
        if thought.mood?.lowercased().contains(lowerKeyword) == true { return true }
        if thought.tags.contains(where: { $0.lowercased().contains(lowerKeyword) }) { return true }
        if thought.topics.contains(where: { $0.lowercased().contains(lowerKeyword) }) { return true }
        return false
    }

    private static func goalMatches(_ goal: ChatAgentGoalSnapshot, lowerKeyword: String) -> Bool {
        if goal.title.lowercased().contains(lowerKeyword) { return true }
        if goal.summary?.lowercased().contains(lowerKeyword) == true { return true }
        if goal.desiredOutcome?.lowercased().contains(lowerKeyword) == true { return true }
        if goal.motivation?.lowercased().contains(lowerKeyword) == true { return true }
        if goal.linkedTaskSummaries.contains(where: { $0.lowercased().contains(lowerKeyword) }) { return true }
        if goal.linkedHabitSummaries.contains(where: { $0.lowercased().contains(lowerKeyword) }) { return true }
        return false
    }

    private static func serializeTask(_ task: ChatAgentTaskSnapshot, now: Date, calendar: Calendar) -> [String: Any] {
        let startOfToday = calendar.startOfDay(for: now)
        let isOverdue = !task.completed && (task.dueDate.map { $0 < startOfToday } ?? false)
        var dict: [String: Any] = [
            "title": task.title,
            "completed": task.completed,
            "priority": task.priorityLabel,
            "overdue": isOverdue,
        ]
        if let desc = Self.clip(task.desc, max: 160) { dict["desc"] = desc }
        if let due = task.dueDate {
            dict["due_date"] = task.isAllDay ? Self.fullDateFormatter.string(from: due) : Self.dateTimeFormatter.string(from: due)
        }
        if let doneAt = task.completedAt {
            dict["completed_at"] = Self.dateTimeFormatter.string(from: doneAt)
        }
        if let list = task.listName, !list.isEmpty { dict["list"] = list }
        if let goal = task.goalTitle, !goal.isEmpty { dict["goal"] = goal }
        if !task.tags.isEmpty { dict["tags"] = Array(task.tags.prefix(5)) }
        if !task.subtasks.isEmpty {
            dict["subtasks"] = task.subtasks.prefix(8).map { sub in
                ["title": sub.title, "checked": sub.isChecked] as [String: Any]
            }
        }
        return dict
    }

    private static func serializeHabit(_ habit: ChatAgentHabitSnapshot, maxRecords: Int = 7) -> [String: Any] {
        var dict: [String: Any] = [
            "name": habit.name,
            "type": habit.isNumeric ? "数值" : "打卡",
            "frequency": habit.frequencyLabel,
            "completed_today": habit.isCompletedToday,
            "streak_days": habit.streakDays,
            "completion_rate_7d": Int(habit.completionRate7d.rounded()),
            "completion_rate_30d": Int(habit.completionRate30d.rounded()),
            "paused": habit.isPaused,
        ]
        if let desc = Self.clip(habit.descriptionText, max: 120) { dict["description"] = desc }
        if let target = habit.targetSummary { dict["target"] = target }
        if !habit.recentRecords.isEmpty {
            dict["recent_records"] = habit.recentRecords.prefix(maxRecords).map { rec in
                var r: [String: Any] = [
                    "date": Self.fullDateFormatter.string(from: rec.date),
                    "completed": rec.isCompleted,
                ]
                if let val = rec.value { r["value"] = Self.round2(val) }
                if let note = Self.clip(rec.note, max: 100) { r["note"] = note }
                return r
            }
        }
        return dict
    }

    private static func serializeGoal(_ goal: ChatAgentGoalSnapshot) -> [String: Any] {
        var dict: [String: Any] = [
            "title": goal.title,
            "status": Self.localizedGoalStatus(goal.status),
            "progress_state": goal.progressStateLabel,
        ]
        if let summary = Self.clip(goal.summary, max: 160) { dict["summary"] = summary }
        if let outcome = Self.clip(goal.desiredOutcome, max: 120) { dict["desired_outcome"] = outcome }
        if let motivation = Self.clip(goal.motivation, max: 100) { dict["motivation"] = motivation }
        if let deadline = goal.deadline { dict["deadline"] = Self.fullDateFormatter.string(from: deadline) }
        if let pct = goal.progressPercent { dict["progress_percent"] = pct }
        if let metric = goal.metricSummary { dict["metric"] = metric }
        if !goal.linkedTaskSummaries.isEmpty { dict["linked_tasks"] = Array(goal.linkedTaskSummaries.prefix(6)) }
        if !goal.linkedHabitSummaries.isEmpty { dict["linked_habits"] = Array(goal.linkedHabitSummaries.prefix(5)) }
        return dict
    }

    private static func serializeTransaction(
        _ tx: ChatAgentTransactionSnapshot,
        objectTagNames: Set<String>
    ) -> [String: Any] {
        var dict: [String: Any] = [
            "date": Self.fullDateFormatter.string(from: tx.date),
            "type": tx.isRefund ? "退款" : (tx.isExpense ? "支出" : (tx.isIncome ? "收入" : "其他")),
            "amount": Self.round2(tx.amount),
            "category": tx.parentCategoryName != nil ? "\(tx.parentCategoryName!)/\(tx.categoryName)" : tx.categoryName,
        ]
        if let note = Self.clip(tx.note, max: 100) { dict["note"] = note }
        if let remark = Self.clip(tx.remark, max: 120) { dict["remark"] = remark }
        if let account = tx.accountName, !account.isEmpty { dict["account"] = account }
        if let project = tx.projectName, !project.isEmpty { dict["project"] = project }
        if !tx.tags.isEmpty {
            let objects = tx.tags.filter { objectTagNames.contains($0) }
            let normalTags = tx.tags.filter { !objectTagNames.contains($0) }
            if !objects.isEmpty { dict["objects"] = objects }
            if !normalTags.isEmpty { dict["tags"] = normalTags }
        }
        return dict
    }

    private static func serializeThought(_ thought: ChatAgentThoughtSnapshot, maxContentLength: Int) -> [String: Any] {
        var dict: [String: Any] = [
            "date": Self.dateTimeFormatter.string(from: thought.createdAt),
            "content": Self.clip(thought.content, max: maxContentLength) ?? "",
        ]
        if let mood = thought.mood, !mood.isEmpty { dict["mood"] = mood }
        if !thought.tags.isEmpty { dict["tags"] = Array(thought.tags.prefix(6)) }
        if !thought.topics.isEmpty { dict["topics"] = Array(thought.topics.prefix(4)) }
        return dict
    }

    private static func serializeAnniversary(_ ann: ChatAgentAnniversarySnapshot) -> [String: Any] {
        var dict: [String: Any] = [
            "title": ann.title,
            "type": ann.typeLabel,
            "original_date": Self.fullDateFormatter.string(from: ann.originalDate),
            "original_year": ann.originalYear,
            "anniversary_number": ann.anniversaryNumber,
            "next_date": Self.fullDateFormatter.string(from: ann.nextOccurrenceDate),
            "days_from_today": ann.daysFromToday,
            "repeat_yearly": ann.repeatYearly,
            "is_lunar": ann.isLunar,
            "reminder_enabled": ann.reminderEnabled,
        ]
        if let lunar = ann.lunarDateText { dict["lunar_date_text"] = lunar }
        if let note = Self.clip(ann.note, max: 140) { dict["note"] = note }
        return dict
    }

    private static func clip(_ raw: String?, max: Int) -> String? {
        guard let raw else { return nil }
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        if normalized.count <= max { return normalized }
        return String(normalized.prefix(max)) + "…"
    }

    private static func round2(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    private static func parseExcludeTerms(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        let separators = CharacterSet(charactersIn: ",，、;；|/")
        return raw.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    private static func parseISODateRange(_ text: String, calendar: Calendar) -> ResolvedDateWindow? {
        let delimiter = text.contains("..") ? ".." : (text.contains("~") ? "~" : nil)
        guard let delimiter else { return nil }
        let parts = text.components(separatedBy: delimiter).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2,
              let startDate = parseISODate(parts[0], calendar: calendar),
              let endDate = parseISODate(parts[1], calendar: calendar) else {
            return nil
        }
        let s = calendar.startOfDay(for: min(startDate, endDate))
        let eStart = calendar.startOfDay(for: max(startDate, endDate))
        let e = calendar.date(byAdding: .day, value: 1, to: eStart)?.addingTimeInterval(-1) ?? eStart
        return ResolvedDateWindow(start: s, end: e, label: "\(parts[0]) 至 \(parts[1])")
    }

    private static func parseISOMonth(_ text: String, calendar: Calendar) -> ResolvedDateWindow? {
        let parts = text.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              (1900...2100).contains(year),
              (1...12).contains(month),
              let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let interval = calendar.dateInterval(of: .month, for: start) else {
            return nil
        }
        return ResolvedDateWindow(
            start: interval.start,
            end: interval.end.addingTimeInterval(-1),
            label: "\(year)年\(month)月"
        )
    }

    private static func parseISOYear(_ text: String, calendar: Calendar) -> ResolvedDateWindow? {
        guard text.count == 4,
              let year = Int(text),
              (1900...2100).contains(year),
              let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let interval = calendar.dateInterval(of: .year, for: start) else {
            return nil
        }
        return ResolvedDateWindow(
            start: interval.start,
            end: interval.end.addingTimeInterval(-1),
            label: "\(year)年"
        )
    }

    private static func parseISODate(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1900...2100).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    private static var fullDateFormatter: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    private static var shortDateFormatter: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f
    }

    private static var dateTimeFormatter: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }

    // MARK: - 1.10 长期记忆按需深查（domain = "memory"）

    private func queryMatters(keyword: String?) async -> ChatAgentToolExecutionOutput {
        let allMatters = await dataProvider.fetchMatters()
        let lowerKw = keyword?.lowercased()
        let filtered = allMatters.filter { matter in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            if matter.title.lowercased().contains(lowerKw) { return true }
            if matter.typeLabel?.lowercased().contains(lowerKw) == true { return true }
            return matter.activeOpenLoops.contains { $0.title.lowercased().contains(lowerKw) }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let serialized: [[String: Any]] = filtered.prefix(20).map { m in
            var dict: [String: Any] = [
                "title": m.title,
                "status": m.lifecycleLabel,
                "open_loops_count": m.activeOpenLoops.count,
                "open_loops": m.activeOpenLoops.prefix(8).map { loop -> [String: Any] in
                    [
                        "title": loop.title,
                        "state": loop.stateLabel,
                        "linked_to_task": loop.isLinkedToTask,
                    ]
                },
            ]
            if let typeLabel = m.typeLabel, !typeLabel.isEmpty { dict["type"] = typeLabel }
            if let targetDate = m.targetDate { dict["target_date"] = formatter.string(from: targetDate) }
            return dict
        }
        return ChatAgentToolExecutionOutput(
            modelResultJSON: Self.encodeJSON([
                "domain": "matters",
                "count": filtered.count,
                "matters": serialized,
            ])
        )
    }

    private func queryMemories(keyword: String?) async -> ChatAgentToolExecutionOutput {
        let query = keyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let refs = await memorySearchHandler(query, 6)
        if refs.isEmpty {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "empty",
                    "domain": "memory",
                    "count": 0,
                    "message": "当前记忆库中未找到与此话题直接相关的历史记忆，请仅基于当前对话回答，不要编造。",
                ]),
                stepDetail: "暂无相关记忆",
                dataSource: nil,
                recalledMemories: []
            )
        }

        let items: [[String: Any]] = refs.map { ref in
            [
                "memory_id": ref.id,
                "title": ref.title,
                "summary": ref.summary,
            ]
        }
        return ChatAgentToolExecutionOutput(
            modelResultJSON: Self.encodeJSON([
                "status": "ok",
                "domain": "memory",
                "count": refs.count,
                "memories": items,
                "instruction": "若在最终回答中实际使用了上述记忆，请在回答末尾追加 [[HOLO_MEMORY_IDS:id1,id2]]。",
            ]),
            stepDetail: "命中 \(refs.count) 条",
            dataSource: nil,
            recalledMemories: refs
        )
    }

    // MARK: - 思考胶囊元数据提炼

    private static func enrichTraceMetadata(
        output: ChatAgentToolExecutionOutput,
        toolCall: ChatAgentToolCall,
        domainLabel: String?
    ) -> ChatAgentToolExecutionOutput {
        // 已显式提供（如 memory 深查或失败）直接保留
        if output.stepDetail != nil || output.dataSource != nil || !output.recalledMemories.isEmpty || output.isError {
            return output
        }

        guard let data = output.modelResultJSON.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return output
        }

        let status = (json["status"] as? String)?.lowercased() ?? "ok"
        let isWriteTool = toolCall.function.name != ChatAgentToolName.queryLifeData.rawValue
            && toolCall.function.name != ChatAgentToolName.launchDeepAnalysis.rawValue
        let failed = (status == "error")
            || (isWriteTool && (status == "needs_clarification" || status == "not_found"))

        var detail: String?
        if status == "needs_clarification" {
            detail = "需补充信息"
        } else if isWriteTool && status == "not_found" {
            detail = "未找到"
        } else if status == "awaiting_user_confirmation" || status == "pending_confirmation" {
            detail = "等待确认"
        } else if status == "already_running" {
            detail = "已有进行中专注"
        } else if status == "error" {
            detail = "未完成"
        } else if domainLabel == "账单",
           let txCount = (json["transactions_total_count"] as? Int) ?? (json["expense_count"] as? Int) {
            let excludedCount = (json["excluded_count"] as? Int) ?? 0
            if txCount == 0 && excludedCount == 0 {
                detail = "无记录"
            } else if excludedCount > 0 {
                detail = "\(txCount) 笔（已剔除 \(excludedCount) 笔）"
            } else {
                detail = "\(txCount) 笔"
            }
        } else if let count = (json["total_count"] as? Int) ?? (json["count"] as? Int) ?? (json["matched_count"] as? Int) {
            if count == 0 {
                detail = "无记录"
            } else if domainLabel == "账单" {
                detail = "\(count) 笔"
            } else {
                detail = "\(count) 条"
            }
        } else if let items = json["items"] as? [[String: Any]] {
            detail = items.isEmpty ? "无记录" : "\(items.count) 条"
        } else if status == "empty" {
            detail = "无记录"
        } else if status == "pending_confirmation" {
            detail = "等待确认"
        } else if status == "ok" {
            detail = "已读取"
        }

        var dataSource: ChatThinkingDataSource?
        if !isWriteTool, let domainLabel, domainLabel != "记忆", domainLabel != "深度分析", !failed {
            let scopeText = readableScopeLabel(from: toolCall)
            let summaryParts = [scopeText, detail].compactMap { $0 }.filter { !$0.isEmpty }
            let summary = summaryParts.isEmpty ? "已查询" : summaryParts.joined(separator: " · ")
            dataSource = ChatThinkingDataSource(domainLabel: domainLabel, summary: summary)
        }

        return ChatAgentToolExecutionOutput(
            modelResultJSON: output.modelResultJSON,
            paperCard: output.paperCard,
            writtenAction: output.writtenAction,
            focusCard: output.focusCard,
            actionReceipt: output.actionReceipt,
            dangerConfirm: output.dangerConfirm,
            deepAnalysisRequest: output.deepAnalysisRequest,
            stepDetail: detail,
            dataSource: dataSource,
            recalledMemories: output.recalledMemories,
            isError: failed,
            didApplyWrite: output.didApplyWrite || (isWriteTool && status == "applied")
        )
    }

    private static func readableScopeLabel(from toolCall: ChatAgentToolCall) -> String? {
        guard let args = parseArguments(toolCall.function.arguments),
              let rawScope = (args["time_scope"] as? String)?.lowercased(),
              !rawScope.isEmpty else {
            return nil
        }
        switch rawScope {
        case "today": return "今日"
        case "tomorrow": return "明日"
        case "yesterday": return "昨日"
        case "this_week": return "本周"
        case "last_week": return "上周"
        case "next_week": return "下周"
        case "this_month": return "本月"
        case "last_month": return "上月"
        case "recent_7d": return "近 7 天"
        case "recent_30d": return "近 30 天"
        case "this_year": return "今年"
        case "last_year": return "去年"
        case "overdue": return "已逾期"
        case "all": return "全部"
        default:
            let parts = rawScope.split(separator: "-")
            if parts.count == 2, let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month) {
                return "\(year)年\(month)月"
            }
            return rawScope
        }
    }

    private static func parseArguments(_ raw: String) -> [String: Any]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let data = trimmed.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return dict
    }

    private static func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"status\":\"ok\"}"
        }
        return str
    }
}
