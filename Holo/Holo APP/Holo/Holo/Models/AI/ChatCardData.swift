//
//  ChatCardData.swift
//  Holo
//
//  AI Chat 卡片数据模型
//  从 intent + extractedData 动态构造，零数据迁移
//

import Foundation

// MARK: - 卡片数据枚举

/// AI Chat 卡片数据
/// 渲染时从 ChatMessage 的 intent + extractedDataJSON 动态构造
nonisolated enum ChatCardData: Equatable {
    case transaction(TransactionCardData)
    case budget(BudgetChatCardData)
    case task(TaskCardData)
    case habitCheckIn(HabitCheckInCardData)
    case mood(MoodCardData)
    case weight(WeightCardData)
    case analysisSummary(AnalysisSummaryCardData)
    case analysisTrend(AnalysisTrendCardData)
    case analysisBreakdown(AnalysisBreakdownCardData)
    case analysisComparison(AnalysisComparisonCardData)
    case analysisHighlights(AnalysisHighlightsCardData)
    case flexibleQuery(FlexibleQueryChatCardData)
    case goalChoice(GoalChoiceCardData)
    case anniversary(AnniversaryChatCardData)
    case taskQuery(TaskQueryCardPayload)

    /// 从 intent + extractedData 构造卡片数据
    /// - Parameters:
    ///   - intent: AI 识别的意图
    ///   - data: 提取的结构化数据
    ///   - itemID: 所属 execution item ID；多卡消息里用于把点击/确认动作定位回「这张卡」，
    ///     单意图旧格式消息无此信息，传 nil（单卡场景无歧义）
    /// - Returns: 对应的卡片数据，无法构造时返回 nil
    nonisolated static func from(intent: AIIntent, data: [String: String]?, itemID: String? = nil) -> ChatCardData? {
        guard let data = data else { return nil }

        switch intent {
        case .weeklyPlanning:
            // 周计划走独立 LifePlanChatCard（.lifePlan 消息类型），不构造领域执行卡
            return nil
        case .contextualPlanning:
            // 个人情境规划走独立 ContextPlanChatCard（.contextPlan 消息类型），不构造领域执行卡
            return nil
        case .todayRelief:
            // 「今天减负」走独立 TodayReliefChatCard（.todayRelief 消息类型），不构造领域执行卡
            return nil
        case .recordExpense:
            guard let amount = data["amount"] else { return nil }
            return .transaction(TransactionCardData(
                amount: amount,
                note: transactionNote(from: data),
                primaryCategory: data["primaryCategory"],
                subCategory: data["subCategory"],
                type: "expense",
                date: transactionDate(from: data),
                confirmationStatus: data["confirmationStatus"],
                confirmationError: data["confirmationError"],
                installmentEnabled: data["installmentEnabled"] == "true",
                installmentTotalAmount: data["installmentTotalAmount"],
                installmentPeriods: data["installmentPeriods"].flatMap { Int($0) },
                installmentFeePerPeriod: data["installmentFeePerPeriod"],
                installmentSummary: data["installmentSummary"],
                installmentPeriodAmounts: data["installmentPeriodAmounts"]?
                    .split(separator: ",").map(String.init) ?? [],
                refundCandidateTitle: nil,
                refundCandidateAmount: nil,
                refundCandidateDate: nil,
                accountName: data["accountName"],
                entityID: linkedEntityId(from: data),
                itemID: itemID,
                receiptItemCount: data["receiptItemCount"].flatMap(Int.init) ?? 0,
                receiptCategorySummary: data["receiptCategorySummary"],
                receiptLineItemsStatus: data["receiptLineItemsStatus"],
                receiptNeedsReviewCount: data["receiptNeedsReviewCount"].flatMap(Int.init) ?? 0,
                receiptWarningReason: data["receiptWarningReason"],
                financeProjectName: data["financeProjectName"] ?? data["projectName"]
            ))

        case .recordIncome:
            guard let amount = data["amount"] else { return nil }
            return .transaction(TransactionCardData(
                amount: amount,
                note: transactionNote(from: data),
                primaryCategory: data["primaryCategory"],
                subCategory: data["subCategory"],
                type: "income",
                date: transactionDate(from: data),
                confirmationStatus: data["confirmationStatus"],
                confirmationError: data["confirmationError"],
                installmentEnabled: data["installmentEnabled"] == "true",
                installmentTotalAmount: data["installmentTotalAmount"],
                installmentPeriods: data["installmentPeriods"].flatMap { Int($0) },
                installmentFeePerPeriod: data["installmentFeePerPeriod"],
                installmentSummary: data["installmentSummary"],
                installmentPeriodAmounts: data["installmentPeriodAmounts"]?
                    .split(separator: ",").map(String.init) ?? [],
                refundCandidateTitle: data["refundCandidateTitle"],
                refundCandidateAmount: data["refundCandidateAmount"],
                refundCandidateDate: data["refundCandidateDate"],
                accountName: data["accountName"],
                entityID: linkedEntityId(from: data),
                itemID: itemID,
                receiptItemCount: data["receiptItemCount"].flatMap(Int.init) ?? 0,
                receiptCategorySummary: data["receiptCategorySummary"],
                receiptLineItemsStatus: data["receiptLineItemsStatus"],
                receiptNeedsReviewCount: data["receiptNeedsReviewCount"].flatMap(Int.init) ?? 0,
                receiptWarningReason: data["receiptWarningReason"],
                financeProjectName: data["financeProjectName"] ?? data["projectName"]
            ))

        case .setBudget:
            guard let amount = data["amount"] else { return nil }
            return .budget(BudgetChatCardData(
                amount: amount,
                primaryCategory: data["primaryCategory"],
                subCategory: data["subCategory"],
                period: data["period"],
                confirmationStatus: data["confirmationStatus"],
                confirmationError: data["errorText"] ?? data["confirmationError"],
                itemID: itemID
            ))

        case .createAnniversary:
            guard let title = data["anniversaryTitle"], !title.isEmpty else { return nil }
            let rawDateText = data["anniversaryDate"]
            let isLunarFromText = rawDateText.map { ChineseLunarCalendar.lunarDate(fromText: $0, reference: Date()) != nil } ?? false
            return .anniversary(AnniversaryChatCardData(
                title: title,
                dateText: rawDateText,
                typeCandidate: data["typeCandidate"],
                confirmationStatus: data["confirmationStatus"],
                confirmationError: data["errorText"] ?? data["confirmationError"],
                anniversaryId: data["anniversaryId"],
                itemID: itemID,
                isLunar: data["isLunar"] == "true" || isLunarFromText,
                repeatYearly: data["repeatYearly"].map { $0.lowercased() == "true" },
                reminderEnabled: data["reminderEnabled"] == "true",
                reminderDaysBefore: data["reminderDaysBefore"].flatMap(Int.init),
                generateTask: data["generateTask"] == "true"
            ))

        case .createTask:
            guard let title = data["title"], !title.isEmpty else { return nil }
            // 用户在确认卡上的编辑（userX 键）优先于 AI 值；口径与 TaskPendingDefaults 一致
            let userDueDate = data[TaskPendingDefaults.userDueDateKey]
            let editedReminders = data[TaskPendingDefaults.userRemindersKey] != nil
                ? (TaskPendingDefaults.decodeReminders(data[TaskPendingDefaults.userRemindersKey]) ?? [])
                : nil
            let (effectiveDue, effectiveHasTime) = TaskPendingDefaults.effectiveDueDate(
                data: data, originalInput: data["originalInput"]
            )
            // 提醒显示用生效值（含「有截止时刻默认提前15分钟」）：所见即所建
            let effectiveReminderTitles: [String]
            if let edited = editedReminders {
                effectiveReminderTitles = edited.map(\.displayTitle)
            } else {
                let reminders = TaskPendingDefaults.effectiveReminders(
                    data: data, dueDate: effectiveDue, hasTime: effectiveHasTime
                ) ?? []
                let absolute = reminders.filter { $0.isAbsolute }
                    .sorted { ($0.triggerDate ?? .distantPast) < ($1.triggerDate ?? .distantPast) }
                let relative = reminders.filter { !$0.isAbsolute }
                    .sorted { $0.offsetMinutes > $1.offsetMinutes }
                effectiveReminderTitles = (absolute + relative).map(\.displayTitle)
            }
            var card = TaskCardData(
                title: title,
                dueDate: userDueDate ?? data["dueDate"],
                priority: data["priority"],
                description: data["description"],
                subtasks: data[TaskPendingDefaults.userSubtasksKey] != nil
                    ? TaskPendingDefaults.effectiveSubtasks(data: data)
                    : SubtaskParser.parse(data["subtasks"]),
                reminderDate: data["reminderDate"],
                reminderDates: effectiveReminderTitles,
                requiresConfirmation: ["pending", "confirming", "failed"]
                    .contains(data["confirmationStatus"] ?? ""),
                repeatEnabled: data["repeatEnabled"] == "true",
                repeatType: data["repeatType"],
                repeatInterval: data["repeatInterval"].flatMap { Int($0) },
                repeatWeekdays: data["repeatWeekdays"]?
                    .split(separator: ",").compactMap { Int($0) } ?? [],
                repeatMonthDay: data["repeatMonthDay"].flatMap { Int($0) },
                repeatSummary: data["repeatSummary"],
                listName: TaskPendingDefaults.effectiveListName(data: data),
                listChosenByUser: data[TaskPendingDefaults.userListNameKey] != nil,
                editedReminders: editedReminders,
                hasTime: effectiveHasTime,
                taskId: data["taskId"].flatMap(UUID.init(uuidString:)),
                itemID: itemID,
                isConfirming: data["confirmationStatus"] == "confirming",
                isFailed: data["confirmationStatus"] == "failed",
                isCancelled: data["confirmationStatus"] == "cancelled",
                confirmationError: data["errorText"] ?? data["confirmationError"]
            )
            card.effectiveDueDate = effectiveHasTime ? effectiveDue : nil
            card.timeWindowRaw = TaskPendingDefaults.effectiveTimeWindow(data: data).rawValue
            card.conflictDismissed = data[TaskPendingDefaults.conflictDismissedKey] == "1"
            card.pendingConflictMoveLabel = TaskPendingDefaults.pendingConflictMove(data: data)?.label
            card.strongReminderEnabled = data["strongReminderEnabled"] == "true"
            card.strongReminderPermissionNeeded = data["strongReminderPermissionNeeded"] == "true"
            card.strongReminderSuggested = data["strongReminderSuggested"] == "true"
            card.plannedTimeRangeText = data["plannedTimeRangeText"]
            card.extraRemindersSummary = data["extraRemindersSummary"]
            return .task(card)

        case .modifyTaskItems:
            // 目标任务标题由 Coordinator 从「最近关联任务」补全到 targetTaskTitle
            let targetTitle = data["targetTaskTitle"] ?? data["title"] ?? ""
            guard !targetTitle.isEmpty else { return nil }
            return .task(TaskCardData(
                title: targetTitle,
                dueDate: nil,
                priority: nil,
                requiresConfirmation: ["pending", "confirming", "failed"]
                    .contains(data["confirmationStatus"] ?? ""),
                cardMode: .modify,
                taskId: data["taskId"].flatMap(UUID.init(uuidString:)),
                addItems: SubtaskParser.parse(data["addItems"], allowsSingle: true),
                removeItems: SubtaskParser.parse(data["removeItems"], allowsSingle: true),
                itemID: itemID,
                isConfirming: data["confirmationStatus"] == "confirming",
                isFailed: data["confirmationStatus"] == "failed",
                isCancelled: data["confirmationStatus"] == "cancelled",
                confirmationError: data["errorText"] ?? data["confirmationError"]
            ))

        case .deleteTask:
            // 删除任务确认卡：taskId + 目标标题由 Coordinator 在匹配唯一任务后补全
            let targetTitle = data["taskTitle"] ?? data["taskKeyword"] ?? ""
            guard !targetTitle.isEmpty else { return nil }
            return .task(TaskCardData(
                title: targetTitle,
                dueDate: nil,
                priority: nil,
                requiresConfirmation: ["pending", "confirming", "failed"]
                    .contains(data["confirmationStatus"] ?? ""),
                cardMode: .delete,
                taskId: data["taskId"].flatMap(UUID.init(uuidString:)),
                itemID: itemID,
                isConfirming: data["confirmationStatus"] == "confirming",
                isFailed: data["confirmationStatus"] == "failed",
                isCancelled: data["confirmationStatus"] == "cancelled",
                confirmationError: data["errorText"] ?? data["confirmationError"]
            ))

        case .checkIn:
            guard let habitName = data["habitName"] else { return nil }
            return .habitCheckIn(HabitCheckInCardData(
                habitName: habitName,
                streak: data["streak"].flatMap { Int($0) },
                completed: data["completed"] != "false",
                recordedValue: data["recordedValue"]
            ))

        case .recordMood:
            let content = data["content"] ?? ""
            guard !content.isEmpty else { return nil }
            return .mood(MoodCardData(
                mood: data["mood"],
                content: content
            ))

        case .recordWeight:
            guard let weight = data["weight"] else { return nil }
            return .weight(WeightCardData(
                weight: weight,
                unit: data["unit"] ?? "kg"
            ))

        case .linkTaskToGoal, .linkHabitToGoal, .updateGoalField, .logMetricValue:
            // 命中多目标歧义时渲染 goalChoice 选择卡；正常执行仍走文本结果
            return goalChoiceCardData(intent: intent, data: data, itemID: itemID).map { .goalChoice($0) }

        case .queryTasks:
            guard let payload = TaskQueryCardPayload.fromJSONString(data["taskQueryPayload"]) else {
                return nil
            }
            return .taskQuery(payload)

        case .updateTask, .completeTask:
            let title = data["title"] ?? data["taskKeyword"] ?? ""
            guard !title.isEmpty else { return nil }
            let (effectiveDue, effectiveHasTime) = TaskPendingDefaults.effectiveDueDate(
                data: data, originalInput: data["originalInput"]
            )
            var card = TaskCardData(
                title: title,
                dueDate: intent == .completeTask ? (data["dueDate"] ?? String(localized: "已完成")) : data["dueDate"],
                priority: data["priority"],
                description: data["description"],
                requiresConfirmation: false,
                hasTime: effectiveHasTime,
                taskId: data["taskId"].flatMap(UUID.init(uuidString:)),
                itemID: itemID
            )
            card.effectiveDueDate = effectiveHasTime ? effectiveDue : nil
            return .task(card)

        case .createNote, .queryHabits, .query, .queryAnalysis, .flexibleDataQuery, .generateMemoryInsight, .unknown, .toggleGoalVisibility, .updateAnniversary:
            return nil
        }
    }

    nonisolated private static func goalChoiceCardData(
        intent: AIIntent,
        data: [String: String],
        itemID: String?
    ) -> GoalChoiceCardData? {
        guard data["pendingKind"] == "goalChoice",
              let json = data["goalChoiceCandidates"]?.data(using: .utf8),
              let candidates = try? JSONDecoder().decode([GoalChoiceCandidate].self, from: json),
              !candidates.isEmpty else {
            return nil
        }
        return GoalChoiceCardData(
            actionLabel: Self.goalChoiceActionLabel(intent),
            subjectTitle: data["taskTitle"] ?? data["habitName"] ?? data["targetHint"] ?? data["goalTitle"],
            candidates: candidates,
            itemID: itemID,
            confirmationStatus: data["confirmationStatus"],
            selectedGoalTitle: data["goalTitle"],
            confirmationError: data["errorText"] ?? data["confirmationError"]
        )
    }

    nonisolated private static func goalChoiceActionLabel(_ intent: AIIntent) -> String {
        switch intent {
        case .linkTaskToGoal: return String(localized: "关联任务")
        case .linkHabitToGoal: return String(localized: "关联习惯")
        case .logMetricValue: return String(localized: "记录数值")
        default: return String(localized: "修改目标")
        }
    }

    nonisolated private static func transactionNote(from data: [String: String]) -> String? {
        for key in ["note", "categoryCandidate"] {
            if let value = data[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    nonisolated private static func transactionDate(from data: [String: String]) -> String? {
        data["transactionDate"] ?? data["date"]
    }

    /// 关联实体 ID（从 extractedData 中获取）
    nonisolated static func linkedEntityId(from data: [String: String]?) -> String? {
        guard let data = data else { return nil }
        // 优先新格式
        if let entityId = data["entityId"] { return entityId }
        // 兜底旧格式
        return data["transactionId"] ?? data["taskId"] ?? data["habitId"] ?? data["thoughtId"]
    }

    /// 从 AIExecutionItem 构建卡片数据
    nonisolated static func from(executionItem: AIExecutionItem) -> ChatCardData? {
        if executionItem.intent == .checkIn || executionItem.intent == .recordWeight {
            guard executionItem.didExecute else { return nil }
        }
        return from(intent: executionItem.intent, data: executionItem.renderData, itemID: executionItem.id)
    }

    /// 从 AIExecutionBatch 构建多个卡片数据
    nonisolated static func multiple(from batch: AIExecutionBatch?) -> [ChatCardData] {
        guard let batch = batch else { return [] }
        return batch.items.compactMap { from(executionItem: $0) }
    }

    nonisolated static func fromFlexibleQueryResult(_ result: FlexibleQueryResult?) -> ChatCardData? {
        guard let result, result.status == .success else { return nil }
        let rows = result.matchedTransactions.compactMap(FlexibleQueryTransactionRow.init(evidence:))
        guard !rows.isEmpty else { return nil }

        let amountText = result.summary.totalAmount.map { FlexibleQueryFormatting.formatAmount($0) }
        let averageAmountText = result.calculationResult.flatMap { calculation -> String? in
            guard calculation.type == .averageAmount, let amount = calculation.amount else { return nil }
            return FlexibleQueryFormatting.formatAmount(amount)
        }
        let averageUnit = result.plan.averageUnit ?? .transaction
        let rawSnapshotIDs = result.allMatchedTransactionIDs
        let snapshotIDs = rawSnapshotIDs?.compactMap(UUID.init(uuidString:))
        let hasCompleteSnapshot: Bool
        if let rawSnapshotIDs, let snapshotIDs {
            hasCompleteSnapshot = snapshotIDs.count == rawSnapshotIDs.count
                && snapshotIDs.count == result.summary.totalMatched
                && Set(snapshotIDs).count == snapshotIDs.count
        } else {
            hasCompleteSnapshot = false
        }
        return .flexibleQuery(FlexibleQueryChatCardData(
            badgeText: AIIntent.flexibleDataQuery.chatDisplayLabel,
            title: flexibleQueryTitle(for: result),
            summaryText: flexibleQuerySummaryText(for: result),
            totalAmountText: amountText,
            totalMatched: result.summary.totalMatched,
            countUnitText: averageUnit.countLabel,
            averageLabelText: String(localized: "平均\(averageUnit.averageLabel)"),
            averageAmountText: averageAmountText,
            searchKeyword: flexibleQuerySearchKeyword(for: result),
            rows: rows,
            resultTransactionIDs: snapshotIDs ?? rows.map(\.transactionId),
            hasCompleteResultSnapshot: hasCompleteSnapshot
        ))
    }

    nonisolated private static func flexibleQueryTitle(for result: FlexibleQueryResult) -> String {
        let subject = flexibleQuerySubject(for: result)
        switch result.plan.operation {
        case .sumAmount:
            if let subject {
                let isIncome = result.plan.filters.type == .income
                return isIncome ? String(localized: "\(subject)收入") : String(localized: "\(subject)消费")
            }
            return String(localized: "这次查询")
        case .countTransactions:
            return subject.map { String(localized: "\($0)记录") } ?? String(localized: "匹配记录")
        case .findLatestTransaction:
            return subject.map { String(localized: "最近一笔\($0)") } ?? String(localized: "最近一笔记录")
        case .findEarliestTransaction:
            return subject.map { String(localized: "最早一笔\($0)") } ?? String(localized: "最早一笔记录")
        case .maxTransaction:
            return String(localized: "金额最高的一笔")
        case .minTransaction:
            return String(localized: "金额最低的一笔")
        case .rankByDay, .listTransactions:
            return subject.map { String(localized: "\($0)明细") } ?? String(localized: "查询明细")
        }
    }

    nonisolated private static func flexibleQuerySummaryText(for result: FlexibleQueryResult) -> String {
        var parts: [String] = []
        if let range = result.summary.queryDateRange {
            parts.append(String(localized: "查询范围：\(range)"))
        } else if let range = result.summary.dateRange {
            parts.append(String(localized: "记录日期：\(range)"))
        }
        if let topCategory = result.summary.topCategory, topCategory != "未分类" {
            parts.append(String(localized: "主要分类：\(topCategory)"))
        }
        return parts.joined(separator: " · ")
    }

    nonisolated private static func flexibleQuerySubject(for result: FlexibleQueryResult) -> String? {
        if let keyword = flexibleQuerySearchKeyword(for: result) {
            return keyword
        }
        if let category = result.plan.filters.categoryNames.first, !category.isEmpty {
            return category
        }
        return nil
    }

    nonisolated private static func flexibleQuerySearchKeyword(for result: FlexibleQueryResult) -> String? {
        result.plan.filters.keywords.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }
}

// MARK: - 交易卡片数据

nonisolated struct TransactionCardData: Equatable {
    let amount: String
    let note: String?
    let primaryCategory: String?
    let subCategory: String?
    let type: String        // "expense" / "income"
    let date: String?
    let confirmationStatus: String?
    let confirmationError: String?
    let installmentEnabled: Bool
    let installmentTotalAmount: String?
    let installmentPeriods: Int?
    let installmentFeePerPeriod: String?
    let installmentSummary: String?
    let installmentPeriodAmounts: [String]
    /// 退款关联候选（iOS 侧退款识别命中时携带）：确认后落成退款笔挂回原支出
    let refundCandidateTitle: String?
    let refundCandidateAmount: String?
    let refundCandidateDate: String?
    /// 将记入的账户名（用户话中点名账户且命中时，预览阶段写入；确认落账以执行时匹配为准）
    var accountName: String? = nil
    /// 关联交易实体 ID（确认后从 renderData 写入）：多卡消息里整卡点击按它定位详情，
    /// 避免消息级 linkedEntityId（只保留最后一个）导致点哪张卡都打开最后一张
    var entityID: String? = nil
    /// 所属 execution item ID：确认/取消/改分类按它定位被操作的卡片
    var itemID: String? = nil
    /// 一期 M3：关联购物小账件数与分类摘要（≥2 时在卡片底部渲染轻条，普通单笔零渲染）
    var receiptItemCount: Int = 0
    var receiptCategorySummary: String? = nil
    /// 方案 A 二阶段状态："loading" | "ready" | "none" | nil
    var receiptLineItemsStatus: String? = nil
    /// 待核对规格/信息商品件数
    var receiptNeedsReviewCount: Int = 0
    /// 异常提示（如 "partial_receipt_residual" 表示漏拍/未完整识别）
    var receiptWarningReason: String? = nil
    /// 挂靠的财务项目名称（外层轻标注与轻详情展示，2026-12-20）
    var financeProjectName: String? = nil

    /// 是否为支出
    var isExpense: Bool { type == "expense" }

    /// 是否待确认（含 confirming 中间态：路由执行中按钮须禁用）
    var requiresConfirmation: Bool { confirmationStatus == "pending" || confirmationStatus == "confirming" }

    /// 是否已取消
    var isCancelled: Bool { confirmationStatus == "cancelled" }

    /// 是否确认失败（可重试）
    var isFailed: Bool { confirmationStatus == "failed" }

    /// 确认路由执行中（App 被杀后启动对账的中间态标记）
    var isConfirming: Bool { confirmationStatus == "confirming" }

    /// 是否分期记账
    var isInstallment: Bool { installmentEnabled }

    /// 是否退款关联候选卡（确认后冲减原支出）
    var isRefundCandidate: Bool { refundCandidateTitle != nil }

    /// 分期 SF Symbol 图标
    var categoryIcon: String {
        CategorySFSymbolMapper.icon(for: primaryCategory, subCategory: subCategory)
    }

    /// 显示标题（note 存在时用 note，否则用分类名）
    var displayTitle: String {
        if let note = note, !note.isEmpty {
            return note
        }
        return subCategory ?? primaryCategory ?? String(localized: "未分类")
    }

    /// 分类路径（如 "餐饮 · 午餐"；一级与二级同名时自动去重，不出现 "其他 · 其他"）
    var categoryPath: String? {
        guard let primary = primaryCategory?.trimmingCharacters(in: .whitespacesAndNewlines), !primary.isEmpty else {
            return subCategory?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }
        if let sub = subCategory?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sub.isEmpty,
           sub != primary {
            return "\(primary) · \(sub)"
        }
        return primary
    }

    /// 票根展示用单一最精准分类名（有二级直接用二级，不再重复拼一级）
    var singleCategoryName: String? {
        if let sub = subCategory?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty {
            return sub
        }
        if let primary = primaryCategory?.trimmingCharacters(in: .whitespacesAndNewlines), !primary.isEmpty {
            return primary
        }
        return nil
    }

    /// 千分位格式化金额文本（用于实体票根精致展示，如 "3000" -> "3,000"）
    var formattedTicketAmount: String {
        let cleaned = amount.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let decimal = Decimal(string: cleaned) else { return amount }
        let hasFraction = cleaned.contains(".") && !cleaned.hasSuffix(".00") && !cleaned.hasSuffix(".0")
        let formatter = hasFraction ? Self.ticketDecimalFormatter : Self.ticketIntegerFormatter
        return formatter.string(from: NSDecimalNumber(decimal: decimal)) ?? amount
    }

    private static let ticketIntegerFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        f.minimumFractionDigits = 0
        f.groupingSeparator = ","
        return f
    }()

    private static let ticketDecimalFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 2
        f.minimumFractionDigits = 0
        f.groupingSeparator = ","
        return f
    }()
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - 预算卡片数据

nonisolated struct BudgetChatCardData: Equatable {
    let amount: String
    /// 分类预算的匹配分类（nil=总预算）
    let primaryCategory: String?
    let subCategory: String?
    /// month/year/week（缺省 month）
    let period: String?
    let confirmationStatus: String?
    let confirmationError: String?
    var itemID: String? = nil

    var requiresConfirmation: Bool { confirmationStatus == "pending" || confirmationStatus == "confirming" }
    var isCancelled: Bool { confirmationStatus == "cancelled" }
    var isFailed: Bool { confirmationStatus == "failed" }
    var isConfirming: Bool { confirmationStatus == "confirming" }

    /// 预算范围标题：分类预算显示分类名，否则「总预算」
    var scopeTitle: String {
        if let sub = subCategory, !sub.isEmpty, sub != primaryCategory {
            return "\(primaryCategory ?? "") · \(sub)"
        }
        return primaryCategory ?? String(localized: "总预算")
    }

    var isCategoryBudget: Bool { primaryCategory != nil }

    var periodLabel: String {
        switch period?.lowercased() {
        case "week", "weekly": return String(localized: "每周")
        case "year", "yearly", "annual": return String(localized: "每年")
        default: return String(localized: "每月")
        }
    }
}

// MARK: - 纪念日卡片数据

nonisolated struct AnniversaryChatCardData: Equatable {
    let title: String
    /// LLM 输出的原始日期文本（YYYY-MM-DD，卡片负责友好化展示）
    let dateText: String?
    /// birthday/anniversary/countdown/milestone（缺省 anniversary）
    let typeCandidate: String?
    let confirmationStatus: String?
    let confirmationError: String?
    /// 确认创建后回写的纪念日 ID（点击卡片跳详情）
    var anniversaryId: String? = nil
    var itemID: String? = nil
    /// 功能生效状态外层轻标注与轻详情透传字段（2026-12-20）
    var isLunar: Bool = false
    var repeatYearly: Bool? = nil
    var reminderEnabled: Bool = false
    var reminderDaysBefore: Int? = nil
    var generateTask: Bool = false

    var requiresConfirmation: Bool { confirmationStatus == "pending" || confirmationStatus == "confirming" }
    var isCancelled: Bool { confirmationStatus == "cancelled" }
    var isFailed: Bool { confirmationStatus == "failed" }
    var isConfirming: Bool { confirmationStatus == "confirming" }

    var type: AnniversaryType {
        AnniversaryType(rawValue: typeCandidate ?? "") ?? .anniversary
    }

    var typeDisplayName: String { type.displayName }

    /// 类型默认 emoji 图标
    var icon: String { type.defaultEmoji }

    /// 友好日期文本：解析成功展示「yyyy年M月d日」，解析失败原样展示。
    /// 农历日期（「农历八月初五」「农历8月5日」）统一展示成「农历八月初五」——后者若走公历解析会错成 8 月 5 日。
    /// 输出格式化器静态缓存：本属性在卡片渲染期逐次求值（正文与无障碍标签各一次），
    /// 历史上每次现建 DateFormatter 是首屏多卡时的隐性主线程开销。
    var displayDate: String? {
        guard let raw = dateText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let lunar = ChineseLunarCalendar.lunarDate(fromText: raw, reference: Date()) {
            return "农历" + ChineseLunarCalendar.lunarDateText(lunar, style: .chinese)
        }
        guard let date = NLDateParser.parse(raw) else { return raw }
        return Self.friendlyDateFormatter.string(from: date)
    }

    private static let friendlyDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()
}

// MARK: - 灵活查询卡片数据

nonisolated struct FlexibleQueryChatCardData: Equatable {
    let badgeText: String
    let title: String
    let summaryText: String
    let totalAmountText: String?
    let totalMatched: Int
    let countUnitText: String
    let averageLabelText: String
    let averageAmountText: String?
    let searchKeyword: String?
    let rows: [FlexibleQueryTransactionRow]
    let resultTransactionIDs: [UUID]
    let hasCompleteResultSnapshot: Bool

    var previewRows: [FlexibleQueryTransactionRow] {
        Array(rows.prefix(3))
    }

    var remainingRowCount: Int {
        max(totalMatched - previewRows.count, 0)
    }

    var resultCountText: String {
        "\(totalMatched) \(countUnitText)"
    }

    var viewAllText: String {
        if hasCompleteResultSnapshot {
            return String(localized: "查看全部 \(totalMatched) \(countUnitText)")
        }
        return String(localized: "查看本次保存的 \(resultTransactionIDs.count) \(countUnitText)明细")
    }
}

nonisolated struct FlexibleQueryTransactionRow: Equatable, Identifiable {
    let transactionId: UUID
    let date: String
    let amount: String
    let type: String
    let title: String
    let categoryPath: String?

    var id: UUID { transactionId }

    init?(evidence: FlexibleTransactionEvidence) {
        guard let uuid = UUID(uuidString: evidence.id) else { return nil }
        self.transactionId = uuid
        self.date = evidence.date
        self.amount = FlexibleQueryFormatting.formatAmount(evidence.amount)
        self.type = evidence.type
        self.title = Self.displayTitle(for: evidence)
        self.categoryPath = Self.categoryPath(for: evidence)
    }

    var signedAmountText: String {
        type == "income" ? "+\(amount)" : "-\(amount)"
    }

    var isExpense: Bool {
        type != "income"
    }

    private static func displayTitle(for evidence: FlexibleTransactionEvidence) -> String {
        if let note = evidence.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            return note
        }
        if let remark = evidence.remark?.trimmingCharacters(in: .whitespacesAndNewlines), !remark.isEmpty {
            return remark
        }
        return evidence.subCategory ?? evidence.primaryCategory ?? String(localized: "未分类记录")
    }

    private static func categoryPath(for evidence: FlexibleTransactionEvidence) -> String? {
        guard let primary = evidence.primaryCategory, !primary.isEmpty else {
            return evidence.subCategory
        }
        if let sub = evidence.subCategory, !sub.isEmpty, sub != primary {
            return "\(primary) · \(sub)"
        }
        return primary
    }
}

// MARK: - 任务卡片模式

/// 区分创建态与修改态：modify 用于对已有任务增删条目的确认卡片，delete 用于删除任务的确认卡片
nonisolated enum TaskCardMode: Equatable {
    case create
    case modify
    case delete
}

// MARK: - 任务卡片数据

nonisolated struct TaskCardData: Equatable {
    let title: String
    let dueDate: String?
    let priority: String?
    let description: String?
    let subtasks: [String]
    let reminderDate: String?
    /// 多个提醒时间（用户一句话里要多个提醒时，如「头天晚上+当天早上」）
    var reminderDates: [String] = []
    let requiresConfirmation: Bool
    let repeatEnabled: Bool
    let repeatType: String?
    let repeatInterval: Int?
    let repeatWeekdays: [Int]
    let repeatMonthDay: Int?
    let repeatSummary: String?
    /// 生效清单名（用户在确认卡上选的 > AI 的 listName）；nil = 收件箱/未指定
    var listName: String? = nil
    /// 清单行是否已被用户明确选择过（区分「收件箱」显示与未指定态）
    var listChosenByUser: Bool = false
    /// 用户在确认卡上编辑过的提醒（nil = 未编辑，卡片按 AI 值/默认值显示）
    var editedReminders: [TaskReminder]? = nil
    /// 截止时间是否带具体时刻（决定提醒行用相对预设还是绝对时刻）
    var hasTime: Bool = false
    /// 卡片模式（create 新建 / modify 修改已有任务条目）
    let cardMode: TaskCardMode
    /// 关联任务 ID（确认创建后写入；供「补充条目」锚定目标任务）
    let taskId: UUID?
    /// modify 模式下要新增的条目
    let addItems: [String]
    /// modify 模式下要移除的条目
    let removeItems: [String]
    /// 所属 execution item ID：确认/取消按它定位被操作的卡片（单意图旧格式为 nil）
    let itemID: String?
    /// 确认路由执行中（按钮禁用；启动对账的中间态标记）
    var isConfirming: Bool = false
    /// 确认失败（可重试）
    var isFailed: Bool = false
    /// 已取消（不执行动作）
    var isCancelled: Bool = false
    /// 失败原因文案
    var confirmationError: String? = nil
    /// 冲突提示（待确认创建卡）：生效截止时刻、模糊时段、是否已选「都保留」、待一起生效的改期说明
    var effectiveDueDate: Date? = nil
    var timeWindowRaw: Int16 = 0
    var conflictDismissed: Bool = false
    var pendingConflictMoveLabel: String? = nil
    /// 强提醒与计划时间段扩展展示（2026-12-17）
    var strongReminderEnabled: Bool = false
    var strongReminderPermissionNeeded: Bool = false
    /// 原话表达了「很重要」但未开强提醒：卡片上追问要不要开
    var strongReminderSuggested: Bool = false
    var plannedTimeRangeText: String? = nil
    var extraRemindersSummary: String? = nil

    init(
        title: String,
        dueDate: String?,
        priority: String?,
        description: String? = nil,
        subtasks: [String] = [],
        reminderDate: String? = nil,
        reminderDates: [String] = [],
        requiresConfirmation: Bool = false,
        repeatEnabled: Bool = false,
        repeatType: String? = nil,
        repeatInterval: Int? = nil,
        repeatWeekdays: [Int] = [],
        repeatMonthDay: Int? = nil,
        repeatSummary: String? = nil,
        listName: String? = nil,
        listChosenByUser: Bool = false,
        editedReminders: [TaskReminder]? = nil,
        hasTime: Bool = false,
        cardMode: TaskCardMode = .create,
        taskId: UUID? = nil,
        addItems: [String] = [],
        removeItems: [String] = [],
        itemID: String? = nil,
        isConfirming: Bool = false,
        isFailed: Bool = false,
        isCancelled: Bool = false,
        confirmationError: String? = nil
    ) {
        self.title = title
        self.dueDate = dueDate
        self.priority = priority
        self.description = description
        self.subtasks = subtasks
        self.reminderDate = reminderDate
        self.reminderDates = reminderDates.isEmpty
            ? (reminderDate.map { [$0] } ?? [])
            : reminderDates
        self.requiresConfirmation = requiresConfirmation
        self.repeatEnabled = repeatEnabled
        self.repeatType = repeatType
        self.repeatInterval = repeatInterval
        self.repeatWeekdays = repeatWeekdays
        self.repeatMonthDay = repeatMonthDay
        self.repeatSummary = repeatSummary
        self.listName = listName
        self.listChosenByUser = listChosenByUser
        self.editedReminders = editedReminders
        self.hasTime = hasTime
        self.cardMode = cardMode
        self.taskId = taskId
        self.addItems = addItems
        self.removeItems = removeItems
        self.itemID = itemID
        self.isConfirming = isConfirming
        self.isFailed = isFailed
        self.isCancelled = isCancelled
        self.confirmationError = confirmationError
    }

    var isRecurring: Bool { repeatEnabled }
}

// MARK: - 习惯打卡卡片数据

nonisolated struct HabitCheckInCardData: Equatable {
    let habitName: String
    let streak: Int?
    let completed: Bool
    let recordedValue: String?
}

// MARK: - 心情卡片数据

nonisolated struct MoodCardData: Equatable {
    let mood: String?
    let content: String
}

// MARK: - 体重卡片数据

nonisolated struct WeightCardData: Equatable {
    let weight: String
    let unit: String
}

// MARK: - 目标选择卡片数据

/// 目标歧义选择卡候选（goalId + 标题，由 Coordinator 序列化进 renderData）
nonisolated struct GoalChoiceCandidate: Equatable, Codable, Identifiable, Sendable {
    let goalId: String
    let title: String

    var id: String { goalId }
}

/// 多目标歧义 N 选 1 卡：候选行点选即确认，确认后 goalId 注入 extractedData 重放路由
nonisolated struct GoalChoiceCardData: Equatable, Sendable {
    /// 动作词（关联任务 / 关联习惯 / 修改目标）
    let actionLabel: String
    /// 被操作对象（任务/习惯名；update_goal_field 场景为 nil）
    let subjectTitle: String?
    let candidates: [GoalChoiceCandidate]
    /// 所属 execution item ID：确认/取消按它定位被操作的卡片
    let itemID: String?
    let confirmationStatus: String?
    /// 确认后选中目标的标题（confirmed 态展示）
    let selectedGoalTitle: String?
    let confirmationError: String?

    /// 待选择（含 confirming 中间态与 failed 重试）
    var requiresConfirmation: Bool {
        ["pending", "confirming", "failed"].contains(confirmationStatus ?? "")
    }

    /// 选择路由执行中（按钮禁用；启动对账的中间态标记）
    var isConfirming: Bool { confirmationStatus == "confirming" }

    /// 确认失败（可重试：候选行可再次点选）
    var isFailed: Bool { confirmationStatus == "failed" }

    /// 已取消（不执行动作）
    var isCancelled: Bool { confirmationStatus == "cancelled" }
}

// MARK: - 分类 SF Symbol 映射

/// 将分类名称映射到 SF Symbol 图标
/// 用于记账卡片的头部图标
nonisolated enum CategorySFSymbolMapper {

    /// 一级分类 → SF Symbol
    private static let primaryMapping: [String: String] = [
        "餐饮": "fork.knife",
        "交通": "car.fill",
        "购物": "bag.fill",
        "娱乐": "music.note.list",
        "居住": "house.fill",
        "医疗": "heart.text.square.fill",
        "学习": "book.closed.fill",
        "人情": "yensign.circle.fill",
        "其他": "questionmark.folder.fill",
        "投资理财": "chart.line.uptrend.xyaxis",
        "工资收入": "banknote.fill",
        "人情来往": "gift.fill",
        "其他收入": "plus.circle.fill",
        FinancePendingCategory.currentName: "questionmark.circle.fill",
    ]

    /// 二级分类 → SF Symbol（从 Category+CoreDataProperties 的层级定义中提取）
    private static let subMapping: [String: String] = [
        // 餐饮
        "早餐": "holo.category.breakfast", "午餐": "holo.category.lunch", "晚餐": "holo.category.dinner",
        "夜宵": "moonphase.waning.crescent", "零食": "popcorn.fill",
        "咖啡": "cup.and.saucer.fill", "外卖": "bag.fill", "饮品": "wineglass.fill",
        "水果": "holo.category.fruit", "酒水": "wineglass", "超市": "cart.fill",
        // 交通
        "地铁": "train.side.front.car", "打车": "car.side.fill", "公交": "bus.fill",
        "单车": "bicycle", "加油": "fuelpump.fill", "停车": "parkingsign.circle.fill",
        "充电": "bolt.car.fill", "洗车": "car.rear.waves.up.fill",
        "车辆保养": "wrench.and.screwdriver.fill", "违章罚款": "exclamationmark.triangle.fill",
        "火车": "train.side.rear.car", "机票": "airplane.departure",
        "旅行": "figure.walk", "过路费": "building.columns.fill",
        // 购物
        "服饰": "hanger", "数码": "desktopcomputer", "日用": "basket.fill",
        "美妆": "sparkles", "家具": "sofa.fill", "书籍": "book.fill",
        "运动": "sportscourt.fill", "礼物": "gift.fill",
        // 娱乐
        "电影": "film.fill", "游戏": "gamecontroller.fill", "视频": "play.tv.fill",
        "音乐": "music.note.list", "KTV": "mic.fill", "旅游": "airplane",
        "住宿": "bed.double.fill", "门票": "ticket.fill", "健身": "figure.run",
        // 居住
        "房租": "key.fill", "房贷": "banknote.fill", "水费": "drop.fill",
        "电费": "bolt.fill", "燃气": "flame.fill", "物业": "building.2.fill",
        "网费": "wifi", "家电": "tv.fill", "装修": "paintbrush.fill",
        "家政保洁": "person.2.badge.gearshape.fill", "搬家": "shippingbox.and.arrow.backward.fill",
        // 医疗
        "就医": "stethoscope", "药品": "pill.fill", "体检": "heart.text.square.fill",
        "健身房": "dumbbell.fill", "保健品": "leaf.fill", "牙齿保健": "heart.circle.fill",
        "医疗用品": "cross.case.fill",
        // 学习
        "课程": "book.closed.fill", "教材": "text.book.closed.fill",
        "考试": "checkmark.rectangle.fill", "文具": "pencil.line",
        "订阅": "arrow.trianglehead.clockwise",
        "AI工具": "sparkles", "软件服务": "laptopcomputer", "云存储": "cloud.fill",
        // 人情（支出）
        "红包礼金": "yensign.circle.fill", "请客": "wineglass.fill",
        "送礼": "gift.fill", "探望": "figure.walk.arrival",
        "育儿": "figure.and.child.holdinghands", "赡养": "person.2.fill",
        "其他": "ellipsis.circle.fill",
        // 其他支出
        "社交": "person.2.fill", "宠物": "pawprint.fill", "理发": "scissors",
        "洗衣": "washer.fill", "话费": "phone.fill", "烟酒": "smoke.fill",
        "维修": "wrench.fill", "保险": "shield.checkered",
        "手续费": "dollarsign.arrow.circlepath", "税费": "building.columns.circle.fill",
        "罚款": "exclamationmark.triangle.fill", "快递": "shippingbox.fill",
        "还款": "arrow.uturn.backward.circle.fill", "转账": "arrow.right.circle.fill",
        "捐赠": "heart.fill",
        // 系统分类
        FinancePendingCategory.currentName: "questionmark.circle.fill",
        FinancePendingCategory.legacyName: "questionmark.circle.fill",
        // 投资理财（收入）
        "利息": "percent", "股票": "chart.line.uptrend.xyaxis",
        "基金": "chart.pie.fill", "房租收入": "building.columns.fill", "其他投资": "chart.pie.fill",
        // 工资收入
        "工资": "banknote.fill", "奖金": "star.fill", "兼职": "briefcase.fill",
        "项目款": "briefcase.fill", "咨询费": "person.crop.circle.badge.checkmark",
        "报销": "arrow.uturn.backward.circle.fill", "退款": "arrow.counterclockwise.circle.fill",
        // 人情来往（收入）
        "红包": "yensign.circle.fill",
        "中奖": "trophy.fill", "转入": "arrow.left.circle.fill",
        // 其他收入
        "借入": "arrow.down.circle.fill", "还款收入": "arrow.uturn.forward.circle.fill",
        "退货": "shippingbox.fill", "公积金": "building.columns.fill",
        "出闲置": "arrow.3.trianglepath", "稿费": "doc.text.fill",
        "补贴": "giftcard.fill", "个税退税": "arrow.uturn.backward.circle.fill",
    ]

    /// 获取分类对应的 SF Symbol
    /// 优先使用二级分类图标，回退到一级分类图标
    nonisolated static func icon(for primaryCategory: String?, subCategory: String?) -> String {
        if let sub = subCategory, let icon = subMapping[sub] {
            return icon
        }
        if let primary = primaryCategory, let icon = primaryMapping[primary] {
            return icon
        }
        return "yensign.circle"
    }
}

// MARK: - 分析卡片模型

nonisolated struct AnalysisSummaryCardData: Equatable {
    let domain: AnalysisDomain
    let periodLabel: String
    let metrics: [AnalysisBreakdownRow]
}

nonisolated struct AnalysisTrendCardData: Equatable {
    let title: String
    let points: [AnalysisTrendPoint]
}

nonisolated struct AnalysisBreakdownCardData: Equatable {
    let title: String
    let rows: [AnalysisBreakdownRow]
}

nonisolated struct AnalysisComparisonCardData: Equatable {
    let title: String
    let currentValue: String
    let previousValue: String?
    let change: String?
}

nonisolated struct AnalysisHighlightsCardData: Equatable {
    let highlights: [String]
    let warnings: [String]
}

nonisolated struct AnalysisBreakdownRow: Equatable {
    let label: String
    let value: String
    let percent: Double?
}

nonisolated struct AnalysisTrendPoint: Equatable {
    let label: String
    let value: Double
    let displayValue: String
}

// MARK: - AnalysisContext → ChatCardData 映射

extension ChatCardData {

    /// 从 AnalysisContext 生成卡片列表
    nonisolated static func fromAnalysisContext(_ context: AnalysisContext) -> [ChatCardData] {
        var cards: [ChatCardData] = []

        switch context.domain {
        case .finance:
            if let f = context.finance {
                cards.append(contentsOf: financeCards(f, periodLabel: context.periodLabel))
            }
        case .habit:
            if let h = context.habit {
                cards.append(contentsOf: habitCards(h, periodLabel: context.periodLabel))
            }
        case .task:
            if let t = context.task {
                cards.append(contentsOf: taskCards(t, periodLabel: context.periodLabel))
            }
        case .thought:
            if let th = context.thought {
                cards.append(contentsOf: thoughtCards(th, periodLabel: context.periodLabel))
            }
        case .crossModule:
            if let cm = context.crossModule, !cm.isDataFree {
                cards.append(.analysisHighlights(AnalysisHighlightsCardData(
                    highlights: cm.highlights,
                    warnings: cm.warnings
                )))
            }
        case .health:
            if let ht = context.health {
                cards.append(contentsOf: healthCards(ht, periodLabel: context.periodLabel))
            }
        case .goal:
            if let g = context.goal {
                cards.append(contentsOf: goalCards(g, periodLabel: context.periodLabel))
            }
        }

        return cards
    }

    // MARK: - Finance Cards

    nonisolated private static func financeCards(_ f: FinanceAnalysisContext, periodLabel: String) -> [ChatCardData] {
        var cards: [ChatCardData] = []

        // Summary
        var metrics: [AnalysisBreakdownRow] = [
            AnalysisBreakdownRow(label: String(localized: "总支出"), value: NumberFormatter.compactCurrency(f.totalExpense), percent: nil),
            AnalysisBreakdownRow(label: String(localized: "总收入"), value: NumberFormatter.compactCurrency(f.totalIncome), percent: nil),
            AnalysisBreakdownRow(label: String(localized: "交易笔数"), value: "\(f.transactionCount)", percent: nil),
            AnalysisBreakdownRow(label: String(localized: "日均支出"), value: NumberFormatter.compactCurrency(f.averageDailyExpense), percent: nil)
        ]
        if let budget = f.budgetPerformance {
            metrics.append(AnalysisBreakdownRow(label: String(localized: "预算使用率"), value: String(format: "%.0f%%", budget.utilizationRate), percent: budget.utilizationRate / 100))
        }
        cards.append(.analysisSummary(AnalysisSummaryCardData(
            domain: .finance,
            periodLabel: periodLabel,
            metrics: metrics
        )))

        // Breakdown
        if !f.topExpenseCategories.isEmpty {
            let rows = f.topExpenseCategories.map { cat in
                AnalysisBreakdownRow(label: cat.categoryName, value: NumberFormatter.compactCurrency(cat.amount), percent: cat.percentage / 100)
            }
            cards.append(.analysisBreakdown(AnalysisBreakdownCardData(title: String(localized: "支出分类"), rows: rows)))
        }

        // Trend
        if f.monthlyBreakdown.count > 1 {
            let points = f.monthlyBreakdown.map { item in
                AnalysisTrendPoint(label: item.month, value: NSDecimalNumber(decimal: item.expense).doubleValue, displayValue: NumberFormatter.compactCurrency(item.expense))
            }
            cards.append(.analysisTrend(AnalysisTrendCardData(title: String(localized: "月度趋势"), points: points)))
        }

        // Comparison
        if let prev = f.previousPeriodExpense, prev > 0 {
            let change = f.totalExpense - prev
            let changeStr = change >= 0 ? "+\(NumberFormatter.compactCurrency(change))" : NumberFormatter.compactCurrency(change)
            cards.append(.analysisComparison(AnalysisComparisonCardData(
                title: String(localized: "环比对比"),
                currentValue: NumberFormatter.compactCurrency(f.totalExpense),
                previousValue: NumberFormatter.compactCurrency(prev),
                change: changeStr
            )))
        }

        return cards
    }

    // MARK: - Habit Cards

    nonisolated private static func habitCards(_ h: HabitAnalysisContext, periodLabel: String) -> [ChatCardData] {
        var cards: [ChatCardData] = []
        let hasNegativeHabit = h.habitPerformanceSummaries?.contains { $0.polarity == .negative } == true
            || h.topPerformingHabits.contains { $0.polarity == .negative }
            || h.strugglingHabits.contains { $0.polarity == .negative }

        var metrics: [AnalysisBreakdownRow] = [
            AnalysisBreakdownRow(label: String(localized: "活跃习惯"), value: "\(h.activeHabitCount)", percent: nil),
            AnalysisBreakdownRow(label: hasNegativeHabit ? String(localized: "控制/完成记录") : String(localized: "完成记录"), value: "\(h.completedRecordCount)", percent: nil)
        ]
        if let rate = h.averageCompletionRate {
            metrics.append(AnalysisBreakdownRow(label: hasNegativeHabit ? String(localized: "平均控制/完成率") : String(localized: "平均完成率"), value: String(format: "%.0f%%", rate * 100), percent: rate))
        }
        cards.append(.analysisSummary(AnalysisSummaryCardData(
            domain: .habit,
            periodLabel: periodLabel,
            metrics: metrics
        )))

        // Trend
        if h.dailyCompletionTrend.count > 1 {
            let points = h.dailyCompletionTrend.prefix(14).map { pt in
                AnalysisTrendPoint(label: pt.date, value: pt.rate * 100, displayValue: String(format: "%.0f%%", pt.rate * 100))
            }
            cards.append(.analysisTrend(AnalysisTrendCardData(title: hasNegativeHabit ? String(localized: "控制/完成趋势") : String(localized: "完成率趋势"), points: points)))
        }

        // Highlights
        var highlights = h.topPerformingHabits.map { habitPerformanceText($0) }
        highlights += h.strugglingHabits.map { habitPerformanceText($0) }
        if !highlights.isEmpty {
            cards.append(.analysisHighlights(AnalysisHighlightsCardData(
                highlights: highlights,
                warnings: h.strugglingHabits.map { item in
                    item.polarity == .negative ? String(localized: "\(item.habitName) 需要控制频率") : String(localized: "\(item.habitName) 需要加油")
                }
            )))
        }

        return cards
    }

    nonisolated private static func habitPerformanceText(_ item: HabitPerformanceItem) -> String {
        let rate = String(format: "%.0f%%", item.completionRate * 100)
        guard item.polarity == .negative else {
            return String(localized: "\(item.habitName)：完成率 \(rate)")
        }

        if let overLimitDays = item.overLimitDays, let controlledDays = item.controlledDays {
            return String(localized: "\(item.habitName)：控制率 \(rate)，超标 \(overLimitDays) 天，控制 \(controlledDays) 天")
        }
        return String(localized: "\(item.habitName)：控制率 \(rate)")
    }

    // MARK: - Task Cards

    nonisolated private static func taskCards(_ t: TaskAnalysisContext, periodLabel: String) -> [ChatCardData] {
        var cards: [ChatCardData] = []

        var metrics: [AnalysisBreakdownRow] = [
            AnalysisBreakdownRow(label: String(localized: "总任务"), value: "\(t.totalCount)", percent: nil),
            AnalysisBreakdownRow(label: String(localized: "已完成"), value: "\(t.completedCount)", percent: nil),
            AnalysisBreakdownRow(label: String(localized: "逾期"), value: "\(t.overdueCount)", percent: nil),
            AnalysisBreakdownRow(label: String(localized: "完成率"), value: String(format: "%.0f%%", t.completionRate * 100), percent: t.completionRate)
        ]
        if let rate = t.highPriorityCompletionRate {
            metrics.append(AnalysisBreakdownRow(label: String(localized: "高优完成率"), value: String(format: "%.0f%%", rate * 100), percent: rate))
        }
        cards.append(.analysisSummary(AnalysisSummaryCardData(
            domain: .task,
            periodLabel: periodLabel,
            metrics: metrics
        )))

        // Trend
        if t.dailyCompletionTrend.count > 1 {
            let points = t.dailyCompletionTrend.prefix(14).map { pt in
                AnalysisTrendPoint(label: pt.date, value: Double(pt.count), displayValue: "\(pt.count)")
            }
            cards.append(.analysisTrend(AnalysisTrendCardData(title: String(localized: "每日完成趋势"), points: points)))
        }

        // Comparison
        if let prev = t.previousPeriodCompletedCount, prev > 0 {
            let diff = t.completedCount - prev
            let changeStr = diff >= 0 ? "+\(diff)" : "\(diff)"
            cards.append(.analysisComparison(AnalysisComparisonCardData(
                title: String(localized: "环比对比"),
                currentValue: String(localized: "\(t.completedCount) 个"),
                previousValue: String(localized: "\(prev) 个"),
                change: changeStr
            )))
        }

        return cards
    }

    // MARK: - Thought Cards

    nonisolated private static func thoughtCards(_ th: ThoughtAnalysisContext, periodLabel: String) -> [ChatCardData] {
        var cards: [ChatCardData] = []

        let metrics: [AnalysisBreakdownRow] = [
            AnalysisBreakdownRow(label: String(localized: "想法总数"), value: "\(th.totalCount)", percent: nil),
            AnalysisBreakdownRow(label: String(localized: "标签数"), value: "\(th.topTags.count)", percent: nil)
        ]
        cards.append(.analysisSummary(AnalysisSummaryCardData(
            domain: .thought,
            periodLabel: periodLabel,
            metrics: metrics
        )))

        // Breakdown
        if !th.moodDistribution.isEmpty {
            let rows = th.moodDistribution.map { m in
                AnalysisBreakdownRow(label: m.mood, value: "\(m.count)", percent: m.percentage / 100)
            }
            cards.append(.analysisBreakdown(AnalysisBreakdownCardData(title: String(localized: "心情分布"), rows: rows)))
        }

        return cards
    }

    // MARK: - Health Cards

    nonisolated private static func healthCards(_ h: HealthAnalysisContext, periodLabel: String) -> [ChatCardData] {
        var cards: [ChatCardData] = []

        // Summary
        var metrics: [AnalysisBreakdownRow] = []
        if let steps = h.steps, !steps.isDataFree {
            metrics.append(AnalysisBreakdownRow(
                label: String(localized: "步数"),
                value: String(localized: "日均 \(Int(steps.dailyAverage).formatted()) 步 · 达标 \(steps.goalMetDays)/\(steps.totalDays) 天"),
                percent: steps.totalDays > 0 ? Double(steps.goalMetDays) / Double(steps.totalDays) : nil
            ))
        }
        if let sleep = h.sleep, !sleep.isDataFree {
            metrics.append(AnalysisBreakdownRow(
                label: String(localized: "睡眠"),
                value: String(localized: "日均 \(String(format: "%.1f", sleep.dailyAverage))h · 达标 \(sleep.goalMetDays)/\(sleep.totalDays) 天"),
                percent: sleep.totalDays > 0 ? Double(sleep.goalMetDays) / Double(sleep.totalDays) : nil
            ))
        }
        if let stand = h.stand, !stand.isDataFree {
            metrics.append(AnalysisBreakdownRow(
                label: String(localized: "站立"),
                value: String(localized: "日均 \(String(format: "%.1f", stand.dailyAverage))h · 达标 \(stand.goalMetDays)/\(stand.totalDays) 天"),
                percent: stand.totalDays > 0 ? Double(stand.goalMetDays) / Double(stand.totalDays) : nil
            ))
        }
        if let active = h.activeMinutes, !active.isDataFree {
            metrics.append(AnalysisBreakdownRow(
                label: String(localized: "活动"),
                value: String(localized: "日均 \(Int(active.dailyAverage).formatted()) 分钟 · 达标 \(active.goalMetDays)/\(active.totalDays) 天"),
                percent: active.totalDays > 0 ? Double(active.goalMetDays) / Double(active.totalDays) : nil
            ))
        }
        if let score = h.overallBodyScore {
            metrics.append(AnalysisBreakdownRow(
                label: String(localized: "体表分"),
                value: String(format: "%.0f", score),
                percent: score / 100
            ))
        }
        if !metrics.isEmpty {
            cards.append(.analysisSummary(AnalysisSummaryCardData(
                domain: .health,
                periodLabel: periodLabel,
                metrics: metrics
            )))
        }

        // Trend — 步数趋势
        if let steps = h.steps, steps.dailyTrend.count > 1 {
            let points = steps.dailyTrend.suffix(14).map { pt in
                AnalysisTrendPoint(label: pt.date, value: pt.rate, displayValue: String(localized: "\(Int(pt.rate).formatted()) 步"))
            }
            cards.append(.analysisTrend(AnalysisTrendCardData(title: String(localized: "步数趋势"), points: points)))
        }

        // Trend — 睡眠趋势
        if let sleep = h.sleep, sleep.dailyTrend.count > 1 {
            let points = sleep.dailyTrend.suffix(14).map { pt in
                AnalysisTrendPoint(label: pt.date, value: pt.rate, displayValue: String(format: "%.1fh", pt.rate))
            }
            cards.append(.analysisTrend(AnalysisTrendCardData(title: String(localized: "睡眠趋势"), points: points)))
        }

        // Comparison — 体表分环比
        if let curr = h.overallBodyScore, let prev = h.previousPeriodScore {
            let diff = curr - prev
            let changeStr = diff >= 0 ? "+\(String(format: "%.0f", diff))" : String(format: "%.0f", diff)
            cards.append(.analysisComparison(AnalysisComparisonCardData(
                title: String(localized: "体表分环比"),
                currentValue: String(format: "%.0f", curr),
                previousValue: String(format: "%.0f", prev),
                change: changeStr
            )))
        }

        // Highlights
        if !h.anomalyNotes.isEmpty {
            cards.append(.analysisHighlights(AnalysisHighlightsCardData(
                highlights: [],
                warnings: h.anomalyNotes
            )))
        }

        return cards
    }

    // MARK: - Goal Cards

    nonisolated private static func goalCards(_ g: GoalAnalysisContext, periodLabel: String) -> [ChatCardData] {
        var cards: [ChatCardData] = []

        // Summary
        var metrics: [AnalysisBreakdownRow] = [
            AnalysisBreakdownRow(label: String(localized: "活跃目标"), value: "\(g.totalActiveGoals)", percent: nil)
        ]
        if g.completedGoalsInPeriod > 0 {
            metrics.append(AnalysisBreakdownRow(label: String(localized: "本周期完成"), value: "\(g.completedGoalsInPeriod)", percent: nil))
        }
        if !g.atRiskGoals.isEmpty {
            metrics.append(AnalysisBreakdownRow(label: String(localized: "风险目标"), value: "\(g.atRiskGoals.count)", percent: nil))
        }
        cards.append(.analysisSummary(AnalysisSummaryCardData(
            domain: .goal,
            periodLabel: periodLabel,
            metrics: metrics
        )))

        // Breakdown — 各目标进度
        let progressItems = g.goals.filter { $0.overallProgress != nil || $0.linkedTaskTotal > 0 }
        if !progressItems.isEmpty {
            let rows = progressItems.map { item in
                let progressStr = item.overallProgress.map { String(format: "%.0f%%", $0 * 100) } ?? String(localized: "无数据")
                let taskInfo = String(localized: "\(item.linkedTaskCompleted)/\(item.linkedTaskTotal) 任务")
                return AnalysisBreakdownRow(
                    label: item.title,
                    value: "\(progressStr) · \(taskInfo)",
                    percent: item.overallProgress
                )
            }
            cards.append(.analysisBreakdown(AnalysisBreakdownCardData(title: String(localized: "目标进度"), rows: rows)))
        }

        // Highlights
        var highlights: [String] = []
        let warnings: [String] = g.atRiskGoals.map { String(localized: "\($0) 需要关注") }
        if let prev = g.previousPeriodCompleted, prev > 0 {
            let diff = g.completedGoalsInPeriod - prev
            if diff > 0 {
                highlights.append(String(localized: "比上期多完成 \(diff) 个目标"))
            }
        }
        if !highlights.isEmpty || !warnings.isEmpty {
            cards.append(.analysisHighlights(AnalysisHighlightsCardData(
                highlights: highlights,
                warnings: warnings
            )))
        }

        return cards
    }
}

// MARK: - Sendable

// 卡片数据是不可变值类型（全 let + 值类型成员），天然线程安全。
// 标注 Sendable 使其可作为 ChatMessageViewData 的渲染派生缓存跨线程存储，
// 把"解码 JSON / 重建卡片"的成本从滑动渲染期移到数据创建期。

extension ChatCardData: Sendable {}

extension ChatCardData {
    /// 待确认类卡片：写操作还没经用户拍板。多卡汇总话术据此区分
    /// 「已处理」与「待确认」，不再对未确认的卡片说「已为你处理」。
    /// 必须覆盖全部带确认流程的卡片（交易/任务/预算/纪念日/目标选择）：
    /// 任何一类被排除，汇总计数就会与下方卡片真实状态对不上。
    var isPendingConfirmation: Bool {
        switch self {
        case .transaction(let data):
            return ["pending", "confirming"].contains(data.confirmationStatus ?? "")
        case .task(let data):
            return data.requiresConfirmation
        case .budget(let data):
            return data.requiresConfirmation
        case .anniversary(let data):
            return data.requiresConfirmation
        case .goalChoice(let data):
            return data.requiresConfirmation
        default:
            return false
        }
    }
}
extension TransactionCardData: Sendable {}
extension FlexibleQueryChatCardData: Sendable {}
extension FlexibleQueryTransactionRow: Sendable {}
extension TaskCardData: Sendable {}
extension HabitCheckInCardData: Sendable {}
extension MoodCardData: Sendable {}
extension WeightCardData: Sendable {}
extension AnalysisSummaryCardData: Sendable {}
extension AnalysisTrendCardData: Sendable {}
extension AnalysisBreakdownCardData: Sendable {}
extension AnalysisComparisonCardData: Sendable {}
extension AnalysisHighlightsCardData: Sendable {}
extension AnalysisBreakdownRow: Sendable {}
extension AnalysisTrendPoint: Sendable {}
