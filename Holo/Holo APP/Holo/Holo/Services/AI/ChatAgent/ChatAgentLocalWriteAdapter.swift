//
//  ChatAgentLocalWriteAdapter.swift
//  Holo
//
//  Holo 1.2.3+ 原生 Tool Calling 写操作本地适配器（iOS + Mac 共享核心）。
//  严格执行「三档风险门控」：
//  - 绿灯（明确单条记账 / 习惯打卡 / 记心情 / 记笔记 / 记体重 / 建任务 / 建纪念日 / 完成任务）：
//    直接复用 IntentRouter 落库并返回精准回执（支持撤销与原样展示）。
//  - 黄灯（批量修改 / 目标有歧义的账单或任务修改）：
//    不静默盲改，返回 awaiting_user_confirmation + 候选清单供短回执收口。
//  - 红灯（任何删除操作：delete / batch_delete / delete_transaction）：
//    绝对禁止静默删库，强制拦截返回 awaiting_user_confirmation（risk_tier: "red"）。
//

import Foundation

enum ChatAgentLocalWriteAdapter {

    @Sendable
    static func handle(
        toolName: ChatAgentToolName,
        args: [String: Any],
        toolCall: ChatAgentToolCall
    ) async -> ChatAgentToolExecutionOutput {
        switch toolName {
        case .manageTasks:
            return await handleManageTasks(args: args)
        case .manageFinance:
            return await handleManageFinance(args: args)
        case .manageLifeRecords:
            return await handleManageLifeRecords(args: args)
        case .queryLifeData, .launchDeepAnalysis:
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON(["status": "error", "message": "非写操作工具"])
            )
        }
    }

    // MARK: - 任务与日程（manage_tasks）

    @MainActor
    private static func handleManageTasks(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let action = ((args["action"] as? String) ?? "").lowercased()

        // 红灯门控（删除）与黄灯门控（批量修改）：先查本地真实命中条目，绝不对不存在的任务弹确认！
        if action == "delete" || action == "batch_delete" || action == "batch_update" {
            let isRed = (action == "delete" || action == "batch_delete")
            let keyword = (args["target_keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let timeScope = ((args["target_time_scope"] as? String) ?? "all").lowercased()

            TodoRepository.shared.loadActiveTasks()
            let filter = TaskQueryEngine.parseFilter(
                extractedData: [
                    "timeScope": timeScope,
                    "keyword": keyword ?? "",
                ],
                originalInput: keyword
            )
            let sourceTasks: [TaskQuerySourceTask] = TodoRepository.shared.activeTasks
                .filter { !$0.deletedFlag }
                .map { task in
                    TaskQuerySourceTask(
                        id: task.id,
                        title: task.title,
                        desc: task.desc,
                        dueDate: task.dueDate,
                        isAllDay: task.isAllDay,
                        completed: task.completed,
                        completedAt: task.completedAt,
                        isHighPriority: task.taskPriority == .high || task.importance == .p1,
                        reminderSummary: task.remindersArray.first?.displayTitle,
                        listName: task.list?.name
                    )
                }
            let previewPayload = TaskQueryEngine.buildPayload(filter: filter, tasks: sourceTasks)
            let matchedItems = previewPayload.sections.flatMap(\.items)
            let targetDesc = (keyword?.isEmpty == false) ? "「\(keyword!)」" : "指定范围内"

            if matchedItems.isEmpty {
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON([
                        "status": "not_found",
                        "action": action,
                        "matched_count": 0,
                        "target": targetDesc,
                        "message": "本地未找到匹配\(targetDesc)的未完成任务，无需删除或修改。请如实告知用户未查到相关待办，并可询问是否换个关键词或时间范围查找。",
                    ])
                )
            }

            let sampleTitles = matchedItems.prefix(8).map(\.title)
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": isRed ? "red" : "yellow",
                    "action": action,
                    "matched_count": matchedItems.count,
                    "matched_titles": sampleTitles,
                    "card_rendered": true,
                    "message": isRed
                        ? "已查到 \(matchedItems.count) 条匹配任务并展示在下方卡片中。删除属于高风险操作，客户端已拦截，请简短引导用户在卡片上确认或逐条处理，切勿声称已删除。"
                        : "已查到 \(matchedItems.count) 条匹配任务并展示在下方卡片中。批量调整需要用户勾选确认，请简短引导用户点击卡片底部的「批量语音调整」确认。",
                ]),
                paperCard: previewPayload
            )
        }

        // 绿灯：单条新建 / 更新 / 完成 / 清单增删条目 → 复用 IntentRouter
        let intent: AIIntent
        switch action {
        case "create": intent = .createTask
        case "complete": intent = .completeTask
        case "update": intent = .updateTask
        case "modify_items": intent = .modifyTaskItems
        default:
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON(["status": "error", "message": "不支持的任务操作类型：\(action)"])
            )
        }

        var fields = buildManageTasksFields(action: action, args: args)

        // modify_items 需提前解析目标任务 ID（IntentRouter.handleModifyTaskItems 强依赖 taskId）
        if action == "modify_items", fields["taskId"] == nil {
            let kw = (fields["taskKeyword"] ?? fields["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !kw.isEmpty else {
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON(["status": "needs_clarification", "action": action, "message": "请告诉我要修改哪个清单或任务的条目。"])
                )
            }
            TodoRepository.shared.loadActiveTasks()
            let lowerKw = kw.lowercased()
            let active = TodoRepository.shared.activeTasks.filter { !$0.completed && !$0.deletedFlag }
            let exact = active.filter { $0.title.lowercased() == lowerKw }
            var matches = exact.isEmpty ? active.filter { $0.title.lowercased().contains(lowerKw) } : exact
            if matches.isEmpty {
                for suffix in ["的清单", "的任务", "的待办", "清单", "任务", "待办"] where lowerKw.hasSuffix(suffix) {
                    let core = String(lowerKw.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if core.count >= 2 {
                        matches = active.filter { $0.title.lowercased().contains(core) }
                        if !matches.isEmpty { break }
                    }
                }
            }
            if matches.isEmpty {
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON(["status": "not_found", "action": action, "message": "未找到匹配「\(kw)」的未完成任务或清单。"])
                )
            }
            if matches.count > 1 {
                let titles = matches.prefix(5).map(\.title)
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON([
                        "status": "needs_clarification",
                        "action": action,
                        "matched_titles": titles,
                        "message": "找到多个匹配的任务：\(titles.joined(separator: "、"))，请向用户确认要修改哪一个。",
                    ])
                )
            }
            fields["taskId"] = matches[0].id.uuidString
            fields["targetTaskTitle"] = matches[0].title
        }

        return await routeThroughIntentRouter(intent: intent, fields: fields, action: action)
    }

    /// 将 `manage_tasks` 工具参数映射为 `IntentRouter` 字段。
    /// 注意：`update` 操作绝不拿 `target_keyword` 填充 `title`，否则会把已有任务原名覆盖成搜索简称。
    nonisolated static func buildManageTasksFields(action: String, args: [String: Any]) -> [String: String] {
        var fields: [String: String] = [:]
        if let title = args["title"] as? String, !title.isEmpty { fields["title"] = title }
        if let kw = args["target_keyword"] as? String, !kw.isEmpty {
            fields["taskKeyword"] = kw
            if action == "create", fields["title"] == nil { fields["title"] = kw }
        }
        if let due = args["due_date"] as? String, !due.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["dueDate"] = normalizeRelativeDateToken(due)
        }
        if let prio = args["priority"] as? String, !prio.isEmpty { fields["priority"] = prio }
        if let quad = args["quadrant"] as? String, !quad.isEmpty {
            switch quad.lowercased() {
            case "q1": fields["quadrant"] = "doFirst"
            case "q2": fields["quadrant"] = "scheduleTime"
            case "q3": fields["quadrant"] = "batchHandle"
            case "q4": fields["quadrant"] = "reviewLater"
            default: fields["quadrant"] = quad
            }
        }
        if let subtasks = args["subtasks"] as? [String] {
            let cleaned = subtasks
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !cleaned.isEmpty {
                fields["subtasks"] = cleaned.joined(separator: ",")
            }
        }
        if let listName = args["list_name"] as? String, !listName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["listName"] = listName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let addItems = args["add_items"] as? [String] {
            let cleaned = addItems.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !cleaned.isEmpty { fields["addItems"] = cleaned.joined(separator: ",") }
        }
        if let removeItems = args["remove_items"] as? [String] {
            let cleaned = removeItems.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !cleaned.isEmpty { fields["removeItems"] = cleaned.joined(separator: ",") }
        }
        // 重复任务规则映射（ISO 1=周一..7=周日 → CoreData Weekday 1=周日,2=周一..7=周六）
        if let repeatRaw = (args["repeat_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !repeatRaw.isEmpty {
            let rawWeekdays: [Int] = {
                if let ints = args["repeat_weekdays"] as? [Int] { return ints }
                if let nums = args["repeat_weekdays"] as? [NSNumber] { return nums.map(\.intValue) }
                return []
            }()
            let mappedWeekdays: [Int] = rawWeekdays.compactMap { isoDay -> Int? in
                guard (1...7).contains(isoDay) else { return nil }
                return isoDay == 7 ? 1 : (isoDay + 1)
            }
            fields["repeatEnabled"] = "true"
            if repeatRaw == "weekdays" {
                fields["repeatType"] = "custom"
                fields["repeatWeekdays"] = "2,3,4,5,6"
                fields["repeatSummary"] = "每工作日"
            } else if (repeatRaw == "custom" || repeatRaw == "weekly"), !mappedWeekdays.isEmpty {
                let sortedDays = Array(Set(mappedWeekdays)).sorted()
                fields["repeatType"] = "custom"
                fields["repeatWeekdays"] = sortedDays.map(String.init).joined(separator: ",")
                let names = sortedDays.compactMap { Weekday(rawValue: $0)?.displayTitle }
                if !names.isEmpty {
                    fields["repeatSummary"] = "每\(names.joined(separator: "、"))"
                }
            } else {
                fields["repeatType"] = repeatRaw
                switch repeatRaw {
                case "daily": fields["repeatSummary"] = "每天"
                case "weekly": fields["repeatSummary"] = "每周"
                case "monthly":
                    if let md = formattedNumericString(args["repeat_month_day"]) {
                        fields["repeatSummary"] = "每月\(md)日"
                    } else {
                        fields["repeatSummary"] = "每月"
                    }
                case "yearly": fields["repeatSummary"] = "每年"
                default: break
                }
            }
            if let intervalStr = formattedNumericString(args["repeat_interval"]) {
                fields["repeatInterval"] = intervalStr
            }
            if let monthDayStr = formattedNumericString(args["repeat_month_day"]) {
                fields["repeatMonthDay"] = monthDayStr
            }
        }
        if let notes = args["notes"] as? String, !notes.isEmpty {
            fields["notes"] = notes
            fields["description"] = notes
        }
        if let reminder = args["enable_reminder"] as? Bool {
            fields["enableReminder"] = reminder ? "true" : "false"
            if reminder, let due = fields["dueDate"], due.contains(":") {
                fields["reminderDate"] = due
            }
        }
        return fields
    }

    // MARK: - 财务账单与预算（manage_finance）

    @MainActor
    private static func handleManageFinance(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let action = ((args["action"] as? String) ?? "").lowercased()

        // 红灯门控（删除账单）与黄灯门控（修改已有账单 / 账户转账）：
        // 先查本地真实匹配账单，不编造不存在的确认卡片，如实告知命中情况并引导去财务页操作。
        if action == "delete_transaction" || action == "update_transaction" {
            let kw = ((args["target_keyword"] as? String) ?? (args["note"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerKw = kw.lowercased()
            let calendar = Calendar.current
            let now = Date()
            let start = calendar.date(byAdding: .day, value: -90, to: now) ?? now
            let recent = (try? await FinanceRepository.shared.getTransactions(from: start, to: now)) ?? []
            let matched = recent.filter { tx in
                guard !lowerKw.isEmpty else { return true }
                let noteHit = (tx.note ?? "").lowercased().contains(lowerKw)
                let catHit = (tx.category?.name ?? "").lowercased().contains(lowerKw)
                return noteHit || catHit
            }
            if matched.isEmpty {
                let targetDesc = kw.isEmpty ? "指定账单" : "「\(kw)」"
                let isDelete = (action == "delete_transaction")
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON([
                        "status": "not_found",
                        "risk_tier": isDelete ? "red" : "yellow",
                        "action": action,
                        "matched_count": 0,
                        "message": "近 90 天内未找到匹配\(targetDesc)的账单记录。请如实告知用户未找到，并可询问是否换个关键词或时间范围。",
                    ])
                )
            }
            let sampleSummaries = matched.prefix(5).map { tx -> String in
                let amt = tx.amount.doubleValue
                let note = (tx.note?.isEmpty == false) ? tx.note! : (tx.category?.name ?? "账单")
                return "\(note) ¥\(String(format: "%.2f", amt))"
            }
            let isDelete = (action == "delete_transaction")
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": isDelete ? "red" : "yellow",
                    "action": action,
                    "matched_count": matched.count,
                    "matched_samples": sampleSummaries,
                    "card_rendered": false,
                    "message": isDelete
                        ? "已查到 \(matched.count) 笔相关账单。删除账单属于高风险操作，当前对话页不会直接删除，请如实列出匹配到的账单并引导用户在「财务」明细中删除，切勿声称已删除或提及不存在的确认卡片。"
                        : "已查到 \(matched.count) 笔相关账单。当前对话页暂不直接覆写已有账单，请如实列出匹配到的账单并引导用户在「财务」明细中修改，切勿声称已修改或提及不存在的确认卡片。",
                ])
            )
        }

        if action == "record_transfer" {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "yellow",
                    "action": action,
                    "card_rendered": false,
                    "message": "账户间转账涉及双向余额变动，请引导用户在「财务」页的记一笔中切换到「转账」完成核对与保存，切勿声称已入账或提及不存在的确认卡片。",
                ])
            )
        }

        // 绿灯：单笔支出 / 收入 / 设预算 → 复用 IntentRouter
        let intent: AIIntent
        switch action {
        case "record_expense": intent = .recordExpense
        case "record_income": intent = .recordIncome
        case "set_budget": intent = .setBudget
        default:
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON(["status": "error", "message": "不支持的财务操作类型：\(action)"])
            )
        }

        let fields = buildManageFinanceFields(action: action, args: args)
        return await routeThroughIntentRouter(intent: intent, fields: fields, action: action)
    }

    /// 将 `manage_finance` 工具参数映射为 `IntentRouter` 字段。
    /// 关键对齐：`category` 同步写入 `categoryCandidate`，确保触发四级智能分类匹配而非直接落待分类。
    nonisolated static func buildManageFinanceFields(action: String, args: [String: Any]) -> [String: String] {
        var fields: [String: String] = [:]
        if let amountStr = formattedNumericString(args["amount"]) {
            fields["amount"] = amountStr
        }
        if let cat = args["category"] as? String, !cat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = cat.trimmingCharacters(in: .whitespacesAndNewlines)
            fields["category"] = trimmed
            fields["categoryCandidate"] = trimmed
            fields["semanticCategoryHint"] = trimmed
        }
        if let note = args["note"] as? String, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["note"] = note.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let date = args["date"] as? String, !date.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalized = normalizeRelativeDateToken(date)
            fields["date"] = normalized
            fields["transactionDate"] = normalized
        }
        if let account = args["account"] as? String, !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
            fields["account"] = trimmed
            fields["accountName"] = trimmed
            fields["accountCandidate"] = trimmed
        }
        if let period = args["budget_period"] as? String, !period.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["period"] = period.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let project = args["project"] as? String, !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["projectCandidate"] = project.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let periodsStr = formattedNumericString(args["installment_periods"]),
           let periods = Int(periodsStr), periods > 1 {
            fields["installmentEnabled"] = "true"
            fields["installmentPeriods"] = String(periods)
            if let feeStr = formattedNumericString(args["installment_fee_per_period"]) {
                fields["installmentFeePerPeriod"] = feeStr
            }
            if let firstDue = args["installment_first_due_date"] as? String,
               !firstDue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fields["installmentFirstDueDate"] = normalizeRelativeDateToken(firstDue)
            }
        }
        _ = action
        return fields
    }

    // MARK: - 生活轻记录（manage_life_records）

    @MainActor
    private static func handleManageLifeRecords(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let action = ((args["action"] as? String) ?? "").lowercased()
        let intent: AIIntent
        switch action {
        case "check_in_habit": intent = .checkIn
        case "record_mood": intent = .recordMood
        case "create_note": intent = .createNote
        case "record_weight": intent = .recordWeight
        case "create_anniversary": intent = .createAnniversary
        case "update_anniversary": intent = .updateAnniversary
        case "update_goal": intent = .updateGoalField
        case "toggle_goal_visibility": intent = .toggleGoalVisibility
        case "link_task_to_goal": intent = .linkTaskToGoal
        case "link_habit_to_goal": intent = .linkHabitToGoal
        case "log_metric_value": intent = .logMetricValue
        default:
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON(["status": "error", "message": "不支持的生活记录操作：\(action)"])
            )
        }

        let fields = buildManageLifeRecordsFields(action: action, args: args)
        return await routeThroughIntentRouter(intent: intent, fields: fields, action: action)
    }

    nonisolated static func buildManageLifeRecordsFields(action: String, args: [String: Any]) -> [String: String] {
        var fields: [String: String] = [:]
        if let title = args["title"] as? String, !title.isEmpty {
            fields["title"] = title
            fields["habitName"] = title
        }
        if let content = args["content"] as? String, !content.isEmpty {
            fields["content"] = content
            fields["note"] = content
            if action == "create_note" {
                fields["noteContent"] = content
            }
        } else if action == "create_note", let title = fields["title"], !title.isEmpty {
            fields["noteContent"] = title
        }
        if let numStr = formattedNumericString(args["value"]) {
            fields["weight"] = numStr
            fields["habitValue"] = numStr
            fields["value"] = numStr
            if action == "record_weight" {
                fields["unit"] = "kg"
            }
        }
        if let mood = args["mood"] as? String, !mood.isEmpty {
            fields["mood"] = mood
            if action == "record_mood", fields["content"] == nil {
                fields["content"] = localizedMoodFallback(mood)
            }
        }
        if let date = args["date"] as? String, !date.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalized = normalizeRelativeDateToken(date)
            fields["date"] = normalized
            if action == "create_anniversary" || action == "update_anniversary" {
                fields["anniversaryDate"] = normalized
            }
        }
        if (action == "create_anniversary" || action == "update_anniversary"),
           let title = fields["title"] {
            fields["anniversaryTitle"] = title
            if action == "update_anniversary" {
                fields["anniversaryKeyword"] = title
            }
        }
        if let goalTitle = args["goal_title"] as? String, !goalTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["goalTitle"] = goalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let goalField = args["goal_field"] as? String, !goalField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["field"] = goalField.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let goalValue = args["goal_value"] as? String, !goalValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = goalValue.trimmingCharacters(in: .whitespacesAndNewlines)
            fields["value"] = (fields["field"] == "deadline") ? normalizeRelativeDateToken(trimmed) : trimmed
        }
        if let targetTitle = args["target_title"] as? String, !targetTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = targetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            fields["taskTitle"] = trimmed
            fields["habitName"] = trimmed
            fields["targetHint"] = trimmed
        }
        if let tags = args["tags"] as? [String] {
            let cleaned = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !cleaned.isEmpty { fields["tags"] = cleaned.joined(separator: ",") }
        } else if let tagsStr = args["tags"] as? String, !tagsStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["tags"] = tagsStr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let anniType = args["anniversary_type"] as? String, !anniType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["typeCandidate"] = anniType.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let repeatYearly = args["repeat_yearly"] as? Bool {
            fields["repeatYearly"] = repeatYearly ? "true" : "false"
        }
        if let enable = args["enable"] as? Bool {
            fields["enable"] = enable ? "true" : "false"
        }
        return fields
    }

    nonisolated private static func localizedMoodFallback(_ mood: String) -> String {
        switch mood.lowercased() {
        case "great": return "很开心"
        case "good": return "心情不错"
        case "okay": return "心情平静"
        case "low": return "有点低落"
        case "stressed": return "压力有点大"
        case "tired": return "有点累"
        case "anxious": return "有点焦虑"
        default: return mood
        }
    }

    /// 将工具 schema 允许的英文相对日期（如 `tomorrow 11:00`、`yesterday`、`this_friday`、`next_monday 09:30`）
    /// 规范化为 `YYYY-MM-DD` / `YYYY-MM-DD HH:mm`，防止 `NLDateParser` 不识英文导致改期或补记失效。
    /// 中文或 ISO 日期原样透传。
    nonisolated static func normalizeRelativeDateToken(_ raw: String, referenceDate: Date = Date()) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).map(String.init)
        let dateToken = parts[0].lowercased()
        let timeSuffix = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : nil

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        calendar.firstWeekday = 2 // 周一为一周起点
        let todayStart = calendar.startOfDay(for: referenceDate)

        let resolvedDay: Date?
        switch dateToken {
        case "today":
            resolvedDay = todayStart
        case "tomorrow":
            resolvedDay = calendar.date(byAdding: .day, value: 1, to: todayStart)
        case "yesterday":
            resolvedDay = calendar.date(byAdding: .day, value: -1, to: todayStart)
        case "day_after_tomorrow":
            resolvedDay = calendar.date(byAdding: .day, value: 2, to: todayStart)
        default:
            resolvedDay = resolveEnglishWeekdayToken(dateToken, todayStart: todayStart, calendar: calendar)
        }

        guard let targetDay = resolvedDay else {
            return trimmed
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let dayString = formatter.string(from: targetDay)
        if let timeSuffix, !timeSuffix.isEmpty {
            return "\(dayString) \(timeSuffix)"
        }
        return dayString
    }

    nonisolated private static func resolveEnglishWeekdayToken(
        _ token: String,
        todayStart: Date,
        calendar: Calendar
    ) -> Date? {
        let weekOffset: Int
        let dayName: String
        if token.hasPrefix("this_") {
            weekOffset = 0
            dayName = String(token.dropFirst(5))
        } else if token.hasPrefix("next_") {
            weekOffset = 7
            dayName = String(token.dropFirst(5))
        } else {
            return nil
        }

        // 周一=0 .. 周日=6
        let targetIndex: Int
        switch dayName {
        case "monday", "mon": targetIndex = 0
        case "tuesday", "tue": targetIndex = 1
        case "wednesday", "wed": targetIndex = 2
        case "thursday", "thu": targetIndex = 3
        case "friday", "fri": targetIndex = 4
        case "saturday", "sat": targetIndex = 5
        case "sunday", "sun": targetIndex = 6
        default: return nil
        }

        // Calendar.weekday: Sunday=1, Monday=2, ..., Saturday=7 → 转为 Monday=0..Sunday=6
        let currentWeekday = calendar.component(.weekday, from: todayStart)
        let currentIndex = (currentWeekday + 5) % 7
        let deltaDays = weekOffset + (targetIndex - currentIndex)
        return calendar.date(byAdding: .day, value: deltaDays, to: todayStart)
    }

    /// 避免 JSON Double 直接 `String(double)` 产生浮点尾数（如 `28.540000000000003`）。
    nonisolated private static func formattedNumericString(_ raw: Any?) -> String? {
        if let intVal = raw as? Int {
            return String(intVal)
        }
        if let num = raw as? NSNumber {
            let decimal = num.decimalValue
            return NSDecimalNumber(decimal: decimal).stringValue
        }
        if let doubleVal = raw as? Double {
            return NSDecimalNumber(value: doubleVal).stringValue
        }
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    // MARK: - 统一落库桥接

    @MainActor
    private static func routeThroughIntentRouter(
        intent: AIIntent,
        fields: [String: String],
        action: String
    ) async -> ChatAgentToolExecutionOutput {
        let parsed = ParsedResult(
            intent: intent,
            confidence: 0.92,
            extractedData: fields.isEmpty ? nil : fields,
            needsClarification: false,
            clarificationQuestion: nil,
            responseText: nil
        )
        do {
            let routeResult = try await IntentRouter.shared.route(parsed)
            let expectsPersistedEntity: Bool = {
                switch intent {
                case .recordExpense, .recordIncome, .createTask, .updateTask, .completeTask, .deleteTask, .checkIn, .createNote:
                    return true
                default:
                    return false
                }
            }()
            let hasPersistedEntity = routeResult.linkedEntity != nil
                || routeResult.transactionId != nil
                || routeResult.taskId != nil
                || routeResult.habitId != nil
                || routeResult.thoughtId != nil
            let status = (expectsPersistedEntity && !hasPersistedEntity) ? "needs_clarification" : "applied"
            let writtenAction: ChatAgentWrittenAction?
            if status == "applied",
               let renderData = ConversationCoordinator.buildRenderData(
                intent: intent,
                parsedData: fields,
                routeResult: routeResult
               ),
               !renderData.isEmpty {
                writtenAction = ChatAgentWrittenAction(
                    intentRawValue: intent.rawValue,
                    summaryText: routeResult.text,
                    renderData: renderData,
                    linkedEntityType: routeResult.linkedEntity?.type.rawValue,
                    linkedEntityId: routeResult.linkedEntity?.id.uuidString
                )
            } else {
                writtenAction = nil
            }
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": status,
                    "risk_tier": "green",
                    "action": action,
                    "card_rendered": writtenAction != nil,
                    "summary": routeResult.text,
                ]),
                writtenAction: writtenAction
            )
        } catch {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "error",
                    "action": action,
                    "message": error.localizedDescription,
                ])
            )
        }
    }

    private static func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"status\":\"ok\"}"
        }
        return str
    }
}
