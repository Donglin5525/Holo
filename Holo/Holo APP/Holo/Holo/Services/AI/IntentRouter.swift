//
//  IntentRouter.swift
//  Holo
//
//  意图路由器
//  将 AI 解析的意图映射到对应的 Repository 操作
//

import CoreData
import Foundation
import os.log

@MainActor
final class IntentRouter {

    static let shared = IntentRouter()

    private let logger = Logger(subsystem: "com.holo.app", category: "IntentRouter")

    private init() {}

    struct HabitCheckInReceipt {
        let name: String
        let completed: Bool
        var recordedValue: String? = nil
    }

    struct QuantityTarget {
        let entity: LinkedEntity
        let storageUnit: String?
        let defaultUnit: String?
        let title: String
        let bindingGoalID: UUID?

        var renderData: [String: String] {
            var data = [
                "pendingKind": "quantity",
                "quantityTargetType": entity.type.rawValue,
                "quantityTargetID": entity.id.uuidString,
                "quantityTargetTitle": title,
            ]
            data["quantityStorageUnit"] = storageUnit
            data["quantityDefaultUnit"] = defaultUnit
            data["quantityBindingGoalID"] = bindingGoalID?.uuidString
            return data
        }

        init(entity: LinkedEntity, storageUnit: String?, defaultUnit: String?, title: String, bindingGoalID: UUID? = nil) {
            self.entity = entity
            self.storageUnit = storageUnit
            self.defaultUnit = defaultUnit
            self.title = title
            self.bindingGoalID = bindingGoalID
        }

        init?(renderData: [String: String]?) {
            guard let data = renderData, data["pendingKind"] == "quantity",
                  let type = data["quantityTargetType"].flatMap(LinkedEntityType.init(rawValue:)),
                  type == .habit || type == .goal,
                  let id = data["quantityTargetID"].flatMap(UUID.init(uuidString:)),
                  let title = data["quantityTargetTitle"] else { return nil }
            self.init(entity: LinkedEntity(type: type, id: id), storageUnit: data["quantityStorageUnit"],
                      defaultUnit: data["quantityDefaultUnit"], title: title,
                      bindingGoalID: data["quantityBindingGoalID"].flatMap(UUID.init(uuidString:)))
        }
    }

    /// 习惯打卡被原句核对拦下：库内无变化，并说明是否需要向用户确认
    struct BlockedHabitCheckIn: Equatable, Sendable {
        let habitId: UUID
        let habitName: String
        let verdict: ChatAgentHabitWriteGuard.CheckInVerdict

        /// 只有「原话里找不到依据」和「在问要不要打卡」才需要确认；没做、之后才做如实说明即可
        var needsUserConfirmation: Bool { verdict == .unverified || verdict == .questioned }
    }

    /// 路由结果
    struct RouteResult {
        let text: String
        let transactionId: UUID?
        let taskId: UUID?
        let habitId: UUID?
        let thoughtId: UUID?
        let linkedEntity: LinkedEntity?
        /// 分类未匹配到，使用了「待分类」兜底
        let categoryUnmatched: Bool
        /// 匹配成功后的真实科目名（来自 Core Data）
        let matchedPrimaryCategory: String?
        let matchedSubCategory: String?
        let status: AIExecutionStatus
        let habitCheckIn: HabitCheckInReceipt?
        /// 习惯打卡被原句核对拦下（库内无变化）
        let blockedHabitCheckIn: BlockedHabitCheckIn?
        let savedQuantity: AIQuantityInput.SavedValue?
        let pendingQuantity: QuantityTarget?
        let quantityIssue: AIQuantityInput.Issue?
        let taskQueryPayloadJSON: String?
        let taskTitle: String?
        let taskDueDateText: String?

        init(
            text: String,
            transactionId: UUID? = nil,
            taskId: UUID? = nil,
            habitId: UUID? = nil,
            thoughtId: UUID? = nil,
            linkedEntity: LinkedEntity? = nil,
            categoryUnmatched: Bool = false,
            matchedPrimaryCategory: String? = nil,
            matchedSubCategory: String? = nil,
            status: AIExecutionStatus = .success,
            habitCheckIn: HabitCheckInReceipt? = nil,
            blockedHabitCheckIn: BlockedHabitCheckIn? = nil,
            savedQuantity: AIQuantityInput.SavedValue? = nil,
            pendingQuantity: QuantityTarget? = nil,
            taskQueryPayloadJSON: String? = nil,
            taskTitle: String? = nil,
            taskDueDateText: String? = nil,
            quantityIssue: AIQuantityInput.Issue? = nil
        ) {
            self.text = text
            self.transactionId = transactionId
            self.taskId = taskId
            self.habitId = habitId
            self.thoughtId = thoughtId
            self.linkedEntity = linkedEntity
            self.categoryUnmatched = categoryUnmatched
            self.matchedPrimaryCategory = matchedPrimaryCategory
            self.matchedSubCategory = matchedSubCategory
            self.status = status
            self.habitCheckIn = habitCheckIn
            self.blockedHabitCheckIn = blockedHabitCheckIn
            self.savedQuantity = savedQuantity
            self.pendingQuantity = pendingQuantity
            self.quantityIssue = quantityIssue
            self.taskQueryPayloadJSON = taskQueryPayloadJSON
            self.taskTitle = taskTitle
            self.taskDueDateText = taskDueDateText
        }
    }

    /// 预览分类匹配结果（不创建交易，用于待确认卡片的分类展示）
    func previewCategoryMatch(
        extractedData: [String: String]?,
        type: TransactionType
    ) async throws -> (primary: String?, sub: String?) {
        guard let data = extractedData else { return (nil, nil) }

        FinanceRepository.shared.setup()

        let category = try await matchCategory(
            primaryCategory: data["primaryCategory"],
            subCategory: data["subCategory"],
            categoryCandidate: data["categoryCandidate"],
            normalizedCategoryCandidate: data["normalizedCategoryCandidate"],
            semanticCategoryHint: data["semanticCategoryHint"],
            note: data["note"] ?? "",
            type: type
        )

        if let category {
            return try await resolvedCategoryDisplayNames(for: category, type: type)
        }
        return (FinancePendingCategory.currentName, nil)
    }

    /// 根据解析结果执行对应的本地操作
    /// - Parameters:
    ///   - result: AI 解析结果
    ///   - originalInput: 用户的原始输入文本（用于在 LLM 漏填日期/时间时，用 NLDateParser 兜底解析）
    /// - Returns: 路由结果（含文本和关联实体 ID）
    func route(_ result: ParsedResult, originalInput: String? = nil) async throws -> RouteResult {
        logger.info("路由意图：\(result.intent.rawValue)，置信度：\(result.confidence)")

        // 确保 FinanceRepository 已初始化（首次使用时 seed 默认分类/账户）
        FinanceRepository.shared.setup()

        switch result.intent {
        case .recordExpense:
            return try await handleRecordExpense(result)
        case .recordIncome:
            return try await handleRecordIncome(result)
        case .setBudget:
            return try await handleSetBudget(result)
        case .createTask:
            return try handleCreateTask(result, originalInput: originalInput)
        case .completeTask:
            return try handleCompleteTask(result)
        case .updateTask:
            return try handleUpdateTask(result, originalInput: originalInput)
        case .modifyTaskItems:
            return try handleModifyTaskItems(result)
        case .deleteTask:
            return try handleDeleteTask(result)
        case .recordMood:
            return try handleRecordMood(result)
        case .recordWeight:
            return try recordWeight(result, originalInput: originalInput, habitRepo: .shared, goalRepo: .shared)
        case .checkIn:
            return try recordHabitCheckIn(result, originalInput: originalInput, habitRepo: .shared)
        case .updateGoalField:
            return try handleUpdateGoalField(result)
        case .linkTaskToGoal:
            return try handleLinkTaskToGoal(result)
        case .linkHabitToGoal:
            return try handleLinkHabitToGoal(result)
        case .logMetricValue:
            return try recordMetricValue(result, originalInput: originalInput, habitRepo: .shared, goalRepo: .shared)
        case .toggleGoalVisibility:
            return try handleToggleGoalVisibility(result)
        case .createNote:
            return try handleCreateNote(result)
        case .createAnniversary:
            return try await handleCreateAnniversary(result, originalInput: originalInput)
        case .updateAnniversary:
            return try await handleUpdateAnniversary(result, originalInput: originalInput)
        case .queryTasks:
            return try handleQueryTasks(result, originalInput: originalInput)
        case .queryHabits:
            return try handleQueryHabits(result)
        case .contextualPlanning:
            // 只读意图：Coordinator 已在写执行前分流到规划器；这里兜底不执行任何写动作
            return RouteResult(text: result.responseText ?? "正在结合你的情况整理方案…")
        case .todayRelief:
            // 「今天减负」只读意图：Coordinator 分流到 ReliefCoordinator；兜底零业务写入（§12）
            return RouteResult(text: result.responseText ?? "正在帮你理今天的安排…")
        case .query, .queryAnalysis, .flexibleDataQuery, .unknown:
            return RouteResult(
                text: result.responseText ?? "我可以帮你记账、创建任务、记录心情等。有什么需要帮忙的吗？"
            )
        case .generateMemoryInsight:
            return await handleGenerateMemoryInsight(result)
        case .weeklyPlanning:
            // 周计划在 ConversationCoordinator 分流到 Agent + 生成服务，不落执行路由
            return RouteResult(text: result.responseText ?? "正在为你规划这一周…")
        }
    }

    // MARK: - Record Expense

    private func handleRecordExpense(_ result: ParsedResult) async throws -> RouteResult {
        guard let data = result.extractedData,
              let amountStr = data["amount"],
              let amount = Decimal(string: amountStr) else {
            return RouteResult(text: result.responseText ?? "请告诉我具体的金额")
        }

        // 分期记账路径
        if data["installmentEnabled"] == "true" {
            return try await handleInstallmentExpense(data: data, amount: amount, amountStr: amountStr)
        }

        let primaryCategory = data["primaryCategory"]
        let subCategory = data["subCategory"]
        let categoryCandidate = data["categoryCandidate"]
        let normalizedCategoryCandidate = data["normalizedCategoryCandidate"]
        let semanticCategoryHint = data["semanticCategoryHint"]
        let note = transactionNote(from: data)

        logger.info("AI 返回科目：primaryCategory=\(primaryCategory ?? "nil"), subCategory=\(subCategory ?? "nil"), categoryCandidate=\(categoryCandidate ?? "nil"), normalizedCategoryCandidate=\(normalizedCategoryCandidate ?? "nil"), semanticCategoryHint=\(semanticCategoryHint ?? "nil")")

        let categoryRepo = FinanceRepository.shared

        // 幂等重试（§24.4）：同卡重试命中既有交易直接返回，不重复入账
        if let existing = existingTransactionIfReconfirmed(from: data, repo: categoryRepo) {
            let names = try await resolvedCategoryDisplayNames(for: existing.category, type: .expense)
            return RouteResult(
                text: AIResponseTextBuilder.expenseRecorded(
                    amount: amountStr,
                    note: note,
                    accountName: existing.account?.name ?? "",
                    categoryUnmatched: false,
                    unmatchedCategory: nil
                ),
                transactionId: existing.id,
                linkedEntity: LinkedEntity(type: .transaction, id: existing.id),
                categoryUnmatched: false,
                matchedPrimaryCategory: names.primary,
                matchedSubCategory: names.sub
            )
        }

        var category = try await matchCategory(
            primaryCategory: primaryCategory,
            subCategory: subCategory,
            categoryCandidate: categoryCandidate,
            normalizedCategoryCandidate: normalizedCategoryCandidate,
            semanticCategoryHint: semanticCategoryHint,
            note: note ?? "",
            type: .expense
        )
        let account = try await resolveWriteAccount(from: data, repo: categoryRepo)

        guard let account = account else {
            return RouteResult(text: "请先设置默认账户")
        }

        var isUnmatched = false
        if category == nil {
            isUnmatched = true
            category = categoryRepo.ensurePendingCategory(type: .expense)
            logger.info("分类未匹配，使用「待分类」兜底")
        }

        guard let category else {
            return RouteResult(text: "分类信息异常，请重试")
        }

        // 项目挂靠：模型仅在用户显式提及项目名时回传 projectCandidate（上下文已附进行中清单）
        let projectCandidate = data["projectCandidate"]
        let (matchedProject, projectAmbiguous) = FinanceProjectRepository.matchProjectCandidate(
            projectCandidate,
            in: FinanceProjectRepository.shared.activeProjects()
        )
        if projectCandidate != nil {
            logger.info("项目挂靠匹配：candidate=\(projectCandidate ?? "nil"), matched=\(matchedProject?.name ?? "nil"), ambiguous=\(projectAmbiguous)")
        }

        let transaction = try await categoryRepo.addTransaction(
            amount: amount,
            type: .expense,
            category: category,
            account: account,
            date: TransactionDateResolver.resolve(from: data),
            note: note,
            financeProject: matchedProject,
            // AI 来源字段与交易同一次 save 落库（§24.4：不再两次保存）；
            // 未注入（文本聊天直记等）时保持 nil，行为不变
            aiSourceMessageId: data["aiSourceMessageId"],
            aiSourceItemId: data["aiSourceItemId"],
            aiCandidate: data["categoryCandidate"] ?? note
        )

        // 分类未匹配时暂存候选，供用户编辑时学习
        if isUnmatched, let candidate = categoryCandidate {
            CategoryLearnedMapping.recordTransactionCandidate(
                transactionId: transaction.id,
                candidate: candidate,
                type: .expense
            )
        }

        logger.info("支出已记录：¥\(amount)")

        let unmatchedText = isUnmatched
            ? AIResponseTextBuilder.unmatchedCategoryText(
                subCategory: subCategory,
                primaryCategory: primaryCategory,
                categoryCandidate: categoryCandidate
            ) : nil

        let matchedNames = try await resolvedCategoryDisplayNames(
            for: isUnmatched ? nil : transaction.category,
            type: .expense
        )

        // 用户当前对话发起的记账，真实落库后才回应；幂等命中与同步路径不发布。
        HoloMotionFeedbackCenter.shared.saved(transaction.id, domain: .finance)
        return RouteResult(
            text: AIResponseTextBuilder.expenseRecorded(
                amount: amountStr,
                note: note,
                accountName: account.name,
                categoryUnmatched: isUnmatched,
                unmatchedCategory: unmatchedText
            ) + projectFollowUpText(matched: matchedProject, ambiguous: projectAmbiguous),
            transactionId: transaction.id,
            linkedEntity: LinkedEntity(type: .transaction, id: transaction.id),
            categoryUnmatched: isUnmatched,
            matchedPrimaryCategory: matchedNames.primary,
            matchedSubCategory: matchedNames.sub
        )
    }

    /// 项目挂靠结果的补充说明（挂上/歧义未挂时才追加，未提及项目时为空串）
    private func projectFollowUpText(matched: FinanceProject?, ambiguous: Bool) -> String {
        if let project = matched {
            return "\n" + String(localized: "已计入项目「\(project.name)」")
        }
        if ambiguous {
            return "\n" + String(localized: "提到的项目名对应多个项目，这笔没有自动挂靠，可在账本里手动挂")
        }
        return ""
    }

    // MARK: - Record Income

    private func handleRecordIncome(_ result: ParsedResult) async throws -> RouteResult {
        guard let data = result.extractedData,
              let amountStr = data["amount"],
              let amount = Decimal(string: amountStr) else {
            return RouteResult(text: result.responseText ?? "请告诉我具体的金额")
        }

        let primaryCategory = data["primaryCategory"]
        let subCategory = data["subCategory"]
        let categoryCandidate = data["categoryCandidate"]
        let normalizedCategoryCandidate = data["normalizedCategoryCandidate"]
        let semanticCategoryHint = data["semanticCategoryHint"]
        let note = transactionNote(from: data)
        let categoryRepo = FinanceRepository.shared

        // 幂等重试（§24.4）：同卡重试命中既有交易直接返回，不重复入账
        if let existing = existingTransactionIfReconfirmed(from: data, repo: categoryRepo) {
            let names = try await resolvedCategoryDisplayNames(for: existing.category, type: .income)
            return RouteResult(
                text: AIResponseTextBuilder.incomeRecorded(
                    amount: amountStr,
                    note: note,
                    accountName: existing.account?.name ?? "",
                    categoryUnmatched: false,
                    unmatchedCategory: nil
                ),
                transactionId: existing.id,
                linkedEntity: LinkedEntity(type: .transaction, id: existing.id),
                categoryUnmatched: false,
                matchedPrimaryCategory: names.primary,
                matchedSubCategory: names.sub
            )
        }

        var category = try await matchCategory(
            primaryCategory: primaryCategory,
            subCategory: subCategory,
            categoryCandidate: categoryCandidate,
            normalizedCategoryCandidate: normalizedCategoryCandidate,
            semanticCategoryHint: semanticCategoryHint,
            note: note ?? "",
            type: .income
        )
        let account = try await resolveWriteAccount(from: data, repo: categoryRepo)

        guard let account = account else {
            return RouteResult(text: "请先设置默认账户")
        }

        // 退款关联（确认卡携带候选原支出）：落成退款笔挂回原交易，统计冲减原分类；
        // 原交易失效（被删/分期）或已无可退余额则降级为普通收入，文案如实说明
        var refundOverflowNote: String?
        if let refundCandidateId = data["refundCandidateTransactionId"],
           let refundUUID = UUID(uuidString: refundCandidateId),
           let original = categoryRepo.findTransaction(by: refundUUID),
           original.transactionType == .expense,
           !original.isInstallment {
            let refunded = (try? await categoryRepo.totalRefunded(for: original)) ?? 0
            if refunded + amount <= original.amountAsDecimal {
                let refund = try await categoryRepo.addRefundTransaction(
                    original: original,
                    amount: amount,
                    date: TransactionDateResolver.resolve(from: data),
                    account: account,
                    aiSourceMessageId: data["aiSourceMessageId"],
                    aiSourceItemId: data["aiSourceItemId"],
                    aiCandidate: data["categoryCandidate"] ?? note
                )
                let originalTitle = original.note?.isEmpty == false
                    ? original.note!
                    : (original.category?.name ?? "")
                logger.info("退款已记录并关联原支出：¥\(amount) → \(originalTitle, privacy: .public)")
                return RouteResult(
                    text: "退款已记录：已关联「\(originalTitle)」，自动冲减其分类支出 ¥\(amountStr)",
                    transactionId: refund.id,
                    linkedEntity: LinkedEntity(type: .transaction, id: refund.id),
                    categoryUnmatched: false
                )
            }
            refundOverflowNote = "这笔支出已无可退余额，退款已按普通收入记录"
        }

        var isUnmatched = false
        if category == nil {
            isUnmatched = true
            category = categoryRepo.ensurePendingCategory(type: .income)
            logger.info("分类未匹配，使用「待分类」兜底")
        }

        guard let category else {
            return RouteResult(text: "分类信息异常，请重试")
        }

        // 项目挂靠（收支同权）：模型仅在用户显式提及项目名时回传 projectCandidate（上下文已附进行中清单）
        let projectCandidate = data["projectCandidate"]
        let (matchedProject, projectAmbiguous) = FinanceProjectRepository.matchProjectCandidate(
            projectCandidate,
            in: FinanceProjectRepository.shared.activeProjects()
        )
        if projectCandidate != nil {
            logger.info("收入项目挂靠匹配：candidate=\(projectCandidate ?? "nil"), matched=\(matchedProject?.name ?? "nil"), ambiguous=\(projectAmbiguous)")
        }

        let transaction = try await categoryRepo.addTransaction(
            amount: amount,
            type: .income,
            category: category,
            account: account,
            date: TransactionDateResolver.resolve(from: data),
            note: note,
            financeProject: matchedProject,
            // AI 来源字段与交易同一次 save 落库（§24.4）
            aiSourceMessageId: data["aiSourceMessageId"],
            aiSourceItemId: data["aiSourceItemId"],
            aiCandidate: data["categoryCandidate"] ?? note
        )

        // 分类未匹配时暂存候选，供用户编辑时学习
        if isUnmatched, let candidate = categoryCandidate {
            CategoryLearnedMapping.recordTransactionCandidate(
                transactionId: transaction.id,
                candidate: candidate,
                type: .income
            )
        }

        logger.info("收入已记录：¥\(amount)")

        let unmatchedText = isUnmatched
            ? AIResponseTextBuilder.unmatchedCategoryText(
                subCategory: subCategory,
                primaryCategory: primaryCategory,
                categoryCandidate: categoryCandidate
            ) : nil

        let matchedNames = try await resolvedCategoryDisplayNames(
            for: isUnmatched ? nil : transaction.category,
            type: .income
        )

        // 用户当前对话发起的记账，真实落库后才回应；幂等命中与同步路径不发布。
        HoloMotionFeedbackCenter.shared.saved(transaction.id, domain: .finance)
        return RouteResult(
            text: refundOverflowNote
                ?? AIResponseTextBuilder.incomeRecorded(
                    amount: amountStr,
                    note: note,
                    accountName: account.name,
                    categoryUnmatched: isUnmatched,
                    unmatchedCategory: unmatchedText
                ) + projectFollowUpText(matched: matchedProject, ambiguous: projectAmbiguous),
            transactionId: transaction.id,
            linkedEntity: LinkedEntity(type: .transaction, id: transaction.id),
            categoryUnmatched: isUnmatched,
            matchedPrimaryCategory: matchedNames.primary,
            matchedSubCategory: matchedNames.sub
        )
    }

    // MARK: - Set Budget（预算设置/调整：总预算或分类预算，已存在则更新）

    private func handleSetBudget(_ result: ParsedResult) async throws -> RouteResult {
        guard let data = result.extractedData,
              let amountStr = data["amount"],
              let amount = Decimal(string: amountStr) else {
            return RouteResult(text: result.responseText ?? "请告诉我预算金额", status: .failed)
        }
        guard amount > 0 else {
            return RouteResult(text: "预算金额需要大于 0", status: .failed)
        }

        // 预算挂在默认账户（与预算设置页一致）
        guard let account = FinanceRepository.shared.getDefaultAccountSync() else {
            return RouteResult(text: "还没有账户，请先在账本的账户管理里创建一个", status: .failed)
        }
        let period = Self.parseBudgetPeriod(data["period"])
        let periodLabel = period.displayName

        // 分类预算：categoryCandidate 匹配支出分类后按该分类落库；未匹配不硬设（防挂错分类）
        if let candidate = data["categoryCandidate"], !candidate.isEmpty {
            let category = try await matchCategory(
                primaryCategory: data["primaryCategory"],
                subCategory: data["subCategory"],
                categoryCandidate: candidate,
                normalizedCategoryCandidate: data["normalizedCategoryCandidate"],
                semanticCategoryHint: data["semanticCategoryHint"],
                note: "",
                type: .expense
            )
            guard let category else {
                return RouteResult(
                    text: "没找到「\(candidate)」对应的支出分类，可以在账本的分类管理里确认分类名后再试",
                    categoryUnmatched: true,
                    status: .failed
                )
            }
            let repo = BudgetRepository.shared
            if let existing = repo.getCategoryBudget(forAccount: account.id, categoryId: category.id, period: period) {
                try repo.updateBudget(existing, amount: amount, startDate: nil)
                return RouteResult(text: "已把\(periodLabel)「\(category.name)」预算调整为 ¥\(amountStr)")
            }
            _ = try repo.addCategoryBudget(
                accountId: account.id,
                categoryId: category.id,
                amount: amount,
                period: period,
                startDate: Date()
            )
            return RouteResult(text: "已设置\(periodLabel)「\(category.name)」预算 ¥\(amountStr)")
        }

        // 总预算
        let repo = BudgetRepository.shared
        if let existing = repo.getTotalBudget(forAccount: account.id, period: period) {
            try repo.updateBudget(existing, amount: amount, startDate: nil)
            return RouteResult(text: "已把\(periodLabel)总预算调整为 ¥\(amountStr)")
        }
        _ = try repo.addBudget(accountId: account.id, amount: amount, period: period, startDate: Date())
        return RouteResult(text: "已设置\(periodLabel)总预算 ¥\(amountStr)")
    }

    private static func parseBudgetPeriod(_ raw: String?) -> BudgetPeriod {
        switch raw?.lowercased() {
        case "week", "weekly": return .week
        case "year", "yearly", "annual": return .year
        default: return .month
        }
    }

    // MARK: - Create Task

    private func handleCreateTask(_ result: ParsedResult, originalInput: String? = nil) throws -> RouteResult {
        guard let data = result.extractedData,
              let titleRaw = data["title"], !titleRaw.isEmpty else {
            return RouteResult(text: result.responseText ?? "请告诉我任务内容")
        }

        let wantsStrongReminder = (data["strongReminderEnabled"] == "true")
            || (data["strongReminderEnabled"] != "false" && TaskPendingDefaults.requestsStrongReminder(in: originalInput))
        let title = wantsStrongReminder
            ? TaskPendingDefaults.stripStrongReminderDirective(from: titleRaw)
            : titleRaw

        let todoRepo = TodoRepository.shared

        // 生效值 = 用户在确认卡上的覆盖 > AI 识别 > 历史默认（TaskPendingDefaults 单一真源，
        // 确认卡编辑弹层的初始值与这里的落库口径一致）
        let (dueDate, hasTime) = TaskPendingDefaults.effectiveDueDate(data: data, originalInput: originalInput)

        let priority = parsePriority(data["priority"])
        let checkItemTitles = TaskPendingDefaults.effectiveSubtasks(data: data)

        // 提醒：用户改过（含显式清空）优先；否则 AI 绝对提醒；有截止时刻默认提前 15 分钟
        let baseReminders = TaskPendingDefaults.effectiveReminders(data: data, dueDate: dueDate, hasTime: hasTime)
        let reminders: Set<TaskReminder>?
        if wantsStrongReminder, (baseReminders == nil || baseReminders?.isEmpty == true) {
            if dueDate != nil {
                reminders = [TaskReminder(offsetMinutes: 0)]
            } else {
                reminders = [TaskReminder(triggerDate: Date().addingTimeInterval(3600))]
            }
        } else {
            reminders = baseReminders
        }

        if originalInput != nil && dueDate != nil && hasTime {
            logger.info("任务时间解析（含兜底）：dueDate=\(dueDate.map { String(describing: $0) } ?? "nil") hasTime=\(hasTime)")
        }

        // 指定清单：用户在确认卡上选过（空 = 收件箱）优先；否则 AI 判断的主题归属（如「日本旅行」）。
        // 匹配已有清单优先，未命中自动创建——不让主题任务散在「全部」
        var listNote: String?
        var targetList: TodoList?
        if data[TaskPendingDefaults.userListNameKey] != nil {
            if let listName = TaskPendingDefaults.effectiveListName(data: data),
               let outcome = try todoRepo.matchOrCreateList(named: listName) {
                targetList = outcome.list
                listNote = outcome.created
                    ? "，已创建清单「\(outcome.list.name)」并放入"
                    : "，已放入清单「\(outcome.list.name)」"
            }
        } else if let listName = data["listName"]?.trimmingCharacters(in: .whitespacesAndNewlines), !listName.isEmpty {
            if let outcome = try todoRepo.matchOrCreateList(named: listName) {
                targetList = outcome.list
                listNote = outcome.created
                    ? "，已创建清单「\(outcome.list.name)」并放入"
                    : "，已放入清单「\(outcome.list.name)」"
            }
        }

        // R05（2026-10-04 体检）：AI 输出不是可信常量——重复参数先整单验证再动库。
        // 旧顺序先建任务后建规则：非法参数会留下没有重复规则的任务半成品，
        // 40000 级别的间隔在 Int16 窄化时直接终止进程。
        let repeatSetup = Self.parseRepeatSetup(from: data)
        if case .invalid(let reason) = repeatSetup {
            return RouteResult(text: "这条重复规则没法设置：\(reason)。任务没有创建，请调整后重试。")
        }

        let task = try todoRepo.createTask(
            title: title,
            // 长段陈述建任务：AI 提炼的背景细节落备注（卡片就地编辑也回写同一键，所见即所建）
            description: data["description"],
            list: targetList,
            priority: priority ?? .medium,
            dueDate: dueDate,
            isAllDay: !hasTime,
            reminders: reminders,
            checkItemTitles: checkItemTitles.isEmpty ? nil : checkItemTitles,
            timeWindow: TaskPendingDefaults.effectiveTimeWindow(data: data),
            strongReminder: wantsStrongReminder
        )
        let conflictMoveNote = applyPendingConflictMove(data: data, repository: todoRepo)

        // 重复任务：参数已通过 RepeatRuleContract 整单验证，这里只负责落库
        if case .ready(let ruleType, let interval, let weekdays, let monthDay) = repeatSetup {
            _ = try todoRepo.createRepeatRule(
                type: ruleType,
                for: task,
                weekdays: weekdays,
                interval: interval,
                monthDay: monthDay
            )
            logger.info("重复规则已创建：\(ruleType.rawValue) interval=\(interval)")
        }

        logger.info("任务已创建：\(title)")

        return RouteResult(
            text: AIResponseTextBuilder.taskCreated(title: title, dueDate: dueDate, hasTime: hasTime, subtaskCount: checkItemTitles.count) + (listNote ?? "") + (conflictMoveNote ?? ""),
            taskId: task.id,
            linkedEntity: LinkedEntity(type: .task, id: task.id)
        )
    }

    /// 确认卡上选了「挪另一个任务」：新任务落库后一起改；目标已删/已完成就跳过，不影响新建
    private func applyPendingConflictMove(data: [String: String], repository: TodoRepository) -> String? {
        guard let move = TaskPendingDefaults.pendingConflictMove(data: data),
              let other = repository.findTask(by: move.taskId), !other.completed else { return nil }
        do {
            try repository.updateTask(other, dueDate: .set(move.dueDate), isAllDay: false, timeWindow: move.window)
            return "，「\(other.title)」也已按建议改期"
        } catch {
            logger.error("冲突改期失败：\(error.localizedDescription)")
            return "，但「\(other.title)」没能改期，请到任务里手动调整"
        }
    }

    // MARK: - 重复参数解析与整单验证（R05）

    private enum RepeatSetup {
        case none
        case invalid(String)
        case ready(type: RepeatType, interval: Int, weekdays: [Weekday]?, monthDay: Int?)
    }

    /// 解析并整单验证 AI/确认卡的重复参数；非法返回 .invalid（附用户可读原因），不触发任何写入。
    /// 间隔上限 1…365 与月日 1…31 为 2026-10-04 与东林定案的产品契约。
    private static func parseRepeatSetup(from data: [String: String]) -> RepeatSetup {
        guard data["repeatEnabled"] == "true", let typeRaw = data["repeatType"] else { return .none }
        let type = RepeatType(rawValue: typeRaw) ?? .daily

        do {
            let weekdays: [Weekday]?
            let monthDay: Int?
            switch type {
            case .custom:
                let parsed = data["repeatWeekdays"]?
                    .split(separator: ",")
                    .compactMap { Weekday(rawValue: Int($0) ?? 0) } ?? []
                try RepeatRuleContract.validatedWeekdays(parsed)
                weekdays = parsed
                monthDay = nil
            case .monthly:
                weekdays = nil
                if let raw = data["repeatMonthDay"].flatMap({ Int($0) }) {
                    try RepeatRuleContract.validatedMonthDay(raw)
                    monthDay = raw
                } else {
                    monthDay = nil
                }
            case .daily, .weekly, .yearly:
                weekdays = nil
                monthDay = nil
            }
            let interval = data["repeatInterval"].flatMap { Int($0) } ?? 1
            try RepeatRuleContract.validatedInterval(interval)
            return .ready(type: type, interval: interval, weekdays: weekdays, monthDay: monthDay)
        } catch let error as TaskInputError {
            return .invalid(error.userMessage)
        } catch {
            return .invalid("重复规则参数不合法")
        }
    }

    // MARK: - Modify Task Items

    /// 对「最近对话关联的任务」增删条目（addItems 新增 / removeItems 删除）。
    /// taskId 由 ConversationCoordinator 从最近关联任务确定性补全，不走关键词搜索；
    /// removeItems 引用现有条目标题，精确匹配优先、contains 兜底，避免误删。
    private func handleModifyTaskItems(_ result: ParsedResult) throws -> RouteResult {
        guard let data = result.extractedData,
              let taskIdStr = data["taskId"],
              let taskId = UUID(uuidString: taskIdStr) else {
            return RouteResult(text: "未找到要修改的任务，请说明要改哪个任务的条目")
        }

        let todoRepo = TodoRepository.shared
        guard let task = todoRepo.findTask(by: taskId), !task.deletedFlag else {
            return RouteResult(text: "该任务已不存在，请说明要改哪个任务")
        }

        let addItems = SubtaskParser.parse(data["addItems"], allowsSingle: true)
        let removeItems = SubtaskParser.parse(data["removeItems"], allowsSingle: true)

        guard !addItems.isEmpty || !removeItems.isEmpty else {
            return RouteResult(text: "请说明要新增或删除哪些条目")
        }

        // 删除：精确名优先；模糊兜底仅当唯一命中才执行——
        // 多个命中无法确定删哪个，宁可记为未匹配（可提示用户），不冒误删风险
        var unmatchedRemoves: [String] = []
        for removeTitle in removeItems {
            let current = (task.checkItems as? Set<CheckItem>) ?? []
            if let exact = current.first(where: { $0.title == removeTitle }) {
                try todoRepo.deleteCheckItem(exact)
                continue
            }
            let fuzzyMatches = current.filter {
                $0.title.contains(removeTitle) || removeTitle.contains($0.title)
            }
            if fuzzyMatches.count == 1, let target = fuzzyMatches.first {
                try todoRepo.deleteCheckItem(target)
            } else {
                unmatchedRemoves.append(removeTitle)
            }
        }

        // 新增：order 接续当前最大值
        for title in addItems {
            let current = (task.checkItems as? Set<CheckItem>) ?? []
            let maxOrder = current.map(\.order).max() ?? Int16(-1)
            try todoRepo.addCheckItem(title: title, to: task, order: maxOrder + 1)
        }

        var parts: [String] = []
        if !addItems.isEmpty {
            parts.append("新增 \(addItems.count) 项：\(addItems.joined(separator: "、"))")
        }
        let removedNames = removeItems.filter { !unmatchedRemoves.contains($0) }
        if !removedNames.isEmpty {
            parts.append("删除 \(removedNames.count) 项：\(removedNames.joined(separator: "、"))")
        }
        var text = "已更新「\(task.title)」：" + parts.joined(separator: "，")
        if !unmatchedRemoves.isEmpty {
            text += "；未找到：\(unmatchedRemoves.joined(separator: "、"))"
        }

        logger.info("任务条目已修改：\(task.title) 新增\(addItems.count) 删除\(removedNames.count) 未匹配\(unmatchedRemoves.count)")
        return RouteResult(
            text: text,
            taskId: task.id,
            linkedEntity: LinkedEntity(type: .task, id: task.id)
        )
    }

    // MARK: - Record Mood

    private func handleRecordMood(_ result: ParsedResult) throws -> RouteResult {
        let content = result.extractedData?["content"] ?? result.responseText ?? ""
        let mood = result.extractedData?["mood"]

        guard !content.isEmpty else {
            return RouteResult(text: "请告诉我你现在的感受")
        }

        let thoughtRepo = ThoughtRepository()
        let thought = try thoughtRepo.create(content: content, mood: mood, tags: [])
        HoloProductAnalytics.shared.track(.thoughtCreated, ["source": "ai"])

        logger.info("心情已记录")
        return RouteResult(
            text: "已记录你的心情",
            thoughtId: thought.id,
            linkedEntity: LinkedEntity(type: .thought, id: thought.id)
        )
    }

    // MARK: - Record Weight

    func recordWeight(
        _ result: ParsedResult,
        originalInput: String?,
        habitRepo: HabitRepository,
        goalRepo: GoalRepository
    ) throws -> RouteResult {
        let weightGoals = goalRepo.activeGoals().compactMap { goal -> (Goal, GoalPlanResultSourceV2)? in
            guard goal.goalKindEnum == .target,
                  Self.isWeightMeasurementName(goal.title) || goal.title.contains("减重") || goal.title.contains("減重"),
                  let context = goal.managedObjectContext,
                  let source = GoalPlanResolver.resultConfiguration(goal: goal, in: context).source,
                  !source.isPending, source.aggregation != .sum else { return nil }
            return (goal, source)
        }
        let sourceHabitIDs = Set(weightGoals.compactMap { _, source in
            source.sourceType == .habit ? source.sourceID : nil
        })
        habitRepo.setup()
        let weightHabits = habitRepo.activeHabits.compactMap { habit -> (habit: Habit, unit: String)? in
            guard habit.isNumericType, !habit.isArchived,
                  sourceHabitIDs.contains(habit.id) || Self.isWeightMeasurementName(habit.name) else { return nil }
            let boundUnits = weightGoals.compactMap { _, source in
                source.sourceType == .habit && source.sourceID == habit.id ? HoloQuantityUnit.label(source.unit) : nil
            }
            let fallbackUnit = boundUnits.first.flatMap { first in
                boundUnits.allSatisfy { HoloQuantityUnit.sameStorageUnit(first, $0) } ? first : nil
            }
            guard let unit = HoloQuantityUnit.label(habit.unit) ?? fallbackUnit, HoloQuantityUnit.isMass(unit) else { return nil }
            return (habit, unit)
        }
        let sourceHabits = weightHabits.filter { sourceHabitIDs.contains($0.habit.id) }
        let candidates = sourceHabits.isEmpty ? weightHabits : sourceHabits

        if candidates.count > 1 {
            return RouteResult(text: String(localized: "未记录体重，找到了多个体重习惯，请告诉我要记到哪个。"), status: .failed)
        }
        if let candidate = candidates.first {
            let boundGoal = HoloQuantityUnit.label(candidate.habit.unit) == nil
                ? weightGoals.first(where: { $0.1.sourceType == .habit && $0.1.sourceID == candidate.habit.id })?.0
                : nil
            return try recordNumericHabit(candidate.habit, result: result, originalInput: originalInput,
                                          habitRepo: habitRepo, storageUnit: candidate.unit, bindingGoal: boundGoal)
        }

        // 旧目标只有手动来源时，仍可直接记到唯一匹配的体重目标。
        let manualGoals = weightGoals.filter { _, source in
            source.sourceType == .manual && (HoloQuantityUnit.label(source.unit) == nil || HoloQuantityUnit.isMass(source.unit))
        }
        if sourceHabitIDs.isEmpty, manualGoals.count == 1, let (goal, source) = manualGoals.first {
            return try recordManualGoalQuantity(goal, result: result, originalInput: originalInput,
                                                storageUnit: HoloQuantityUnit.label(source.unit) ?? "kg", goalRepo: goalRepo)
        }
        let message = manualGoals.count > 1 && sourceHabitIDs.isEmpty
            ? String(localized: "未记录体重，找到了多个体重目标，请告诉我要记到哪个。")
            : String(localized: "未记录体重，没有找到可用的体重习惯。")
        return RouteResult(text: message, status: .failed)
    }

    private static func isWeightMeasurementName(_ name: String) -> Bool {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "weight"
            || ["体重", "體重", "称重", "秤重", "body weight", "weigh-in"].contains { normalized.contains($0) }
    }

    // MARK: - Check In

    func recordHabitCheckIn(_ result: ParsedResult, originalInput: String?, habitRepo: HabitRepository) throws -> RouteResult {
        let habitName = result.extractedData?["habitName"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        habitRepo.setup()
        let habits = habitRepo.activeHabits.filter { !$0.isArchived }

        let matchedHabit: Habit?
        if let habitName, !habitName.isEmpty {
            let exact = habits.filter { $0.name == habitName }
            let matches = exact.isEmpty ? habits.filter { $0.name.contains(habitName) || habitName.contains($0.name) } : exact
            // 句中点名的习惯没有可核对的唯一去向，不能改记到另一个习惯。
            matchedHabit = matches.count == 1 ? matches.first : nil
        } else {
            let input = originalInput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            matchedHabit = habits.count == 1 && ChatAgentHabitWriteGuard.isBareCheckInCommand(input)
                ? habits.first : nil
        }
        if let habit = matchedHabit {
            // 写入前核对原句：找不到「完成了这个习惯」的依据就不写（否定 / 计划 / 疑问 / 对象或行为对不上）
            let confirmedHabitID = result.extractedData?["confirmedHabitId"].flatMap(UUID.init(uuidString:))
            let verdict: ChatAgentHabitWriteGuard.CheckInVerdict
            if habit.isNumericType {
                // 数值型习惯保留逐笔语义：对象由模型按语义归位，这里核对数值与否定、计划、疑问。
                // 模型没带数值时不在这里下结论，交给下面原有的「追问数值」流程（不会写入）。
                let valueText = result.extractedData?["habitValue"] ?? result.extractedData?["value"]
                let numericVerdict = ChatAgentHabitWriteGuard.numericRecordVerdict(
                    valueText: valueText,
                    userText: originalInput ?? "",
                    contextConfirmed: confirmedHabitID == habit.id
                )
                verdict = (numericVerdict == .unverified && valueText == nil) ? .confirmed : numericVerdict
            } else {
                verdict = ChatAgentHabitWriteGuard.checkInVerdict(
                    habitName: habit.name,
                    userText: originalInput ?? "",
                    contextConfirmed: confirmedHabitID == habit.id,
                    isOnlyActiveHabit: habits.count == 1
                )
            }
            guard verdict == .confirmed else {
                return RouteResult(
                    text: ChatAgentHabitWriteGuard.blockedMessage(verdict: verdict, habitName: habit.name),
                    status: verdict == .unverified || verdict == .questioned ? .skipped : .failed,
                    blockedHabitCheckIn: BlockedHabitCheckIn(habitId: habit.id, habitName: habit.name, verdict: verdict)
                )
            }
            if habit.isNumericType {
                return try recordNumericHabit(habit, result: result, originalInput: originalInput, habitRepo: habitRepo)
            }
            let note = Self.habitRecordNote(originalInput: originalInput, habitNames: [habit.name], removableTokens: [])
            let outcome = try habitRepo.setCheckInCompleted(for: habit, note: note, analyticsSource: "ai")
            switch outcome {
            case .none:
                return RouteResult(
                    text: String(localized: "「\(habit.name)」当前不能打卡（已暂停或已删除），这次没有记录。"),
                    status: .failed
                )
            case .some(false):
                // 今天已经打过卡：如实说明，不翻转、不重复写
                return RouteResult(
                    text: String(localized: "「\(habit.name)」今天已经打过卡了"),
                    habitId: habit.id,
                    linkedEntity: LinkedEntity(type: .habit, id: habit.id),
                    habitCheckIn: HabitCheckInReceipt(name: habit.name, completed: true)
                )
            case .some(true):
                return RouteResult(
                    text: "\(habit.name) 打卡成功",
                    habitId: habit.id,
                    linkedEntity: LinkedEntity(type: .habit, id: habit.id),
                    habitCheckIn: HabitCheckInReceipt(name: habit.name, completed: true)
                )
            }
        }

        if let habitName, !habitName.isEmpty {
            return RouteResult(
                text: String(localized: "未记录「\(habitName)」，没有找到唯一匹配的习惯。"),
                status: .failed
            )
        }
        // 多个习惯时列出选项
        let names = habits.map { $0.name }.joined(separator: "、")
        return RouteResult(text: "要给哪个习惯打卡？当前活跃习惯：\(names)", status: .failed)
    }

    /// 从用户原话提取记录备注：去掉习惯名、数值和纯指令词后，剩余的上下文才有记录价值
    /// （「打卡跑步」清洗后为空不存；「跑步5公里状态不错」存「5公里状态不错」）。
    /// 复合句防混入（2026-11-11 收紧，实报事故：「昨晚吃烤肉 298，停车费 20，记得提醒我……
    /// 维生素的习惯忘记今天补上」被几乎整段塞进维生素打卡备注）：
    /// 1. 剩余文字出现 ≥2 处连续阿拉伯数字段 → 视为混了记账等多意图的复合句，整体不存
    ///    （一句里多个独立数字是复合意图的强信号，备注宁可不存）；
    /// 2. 剩余文字超 30 字 → 不存（备注定位是关于该习惯行为的单句上下文，不是段落）。
    /// internal 仅为单元测试可见（IntentRouterHabitRecordNoteTests），勿在模块外调用。
    static func habitRecordNote(
        originalInput: String?,
        habitNames: [String],
        removableTokens: [String]
    ) -> String? {
        guard var text = originalInput?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        for token in (habitNames + removableTokens) where !token.isEmpty {
            text = text.replacingOccurrences(of: token, with: " ")
        }
        for filler in ["帮我记一下", "帮我记录", "帮我", "记一下", "记录一下", "打卡了", "打卡", "记录"] {
            text = text.replacingOccurrences(of: filler, with: " ")
        }
        let remaining = text
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ，。,.、！!？?"))
        guard remaining.count > 2 else { return nil }
        // ≥2 处独立数字段 = 多意图复合句（如烤肉 298 + 停车费 20 混记账），备注不存
        let digitRunCount = remaining.split(whereSeparator: { !($0.isASCII && $0.isNumber) }).count
        guard digitRunCount < 2 else { return nil }
        // 单句上下文定位：超过 30 字的剩余文本不是备注，是段落
        guard remaining.count <= 30 else { return nil }
        return String(remaining.prefix(60))
    }

    // MARK: - Goal 写操作

    /// 匹配目标：goalId 精确 > goalTitle 模糊 > 唯一活跃目标。多候选返回 nil（由上层转 pending 卡片）。
    private func matchGoal(from data: [String: String]?) -> GoalMatchResult {
        let repo = GoalRepository.shared
        let activeGoals = repo.activeGoals()

        // 1. goalId 精确
        if let idStr = data?["goalId"], let uuid = UUID(uuidString: idStr),
           let goal = repo.findGoal(by: uuid) {
            return .single(goal)
        }

        // 2. goalTitle 模糊
        if let title = data?["goalTitle"], !title.isEmpty {
            let exact = activeGoals.filter { $0.title == title }
            if exact.count == 1 { return .single(exact[0]) }
            let contains = activeGoals.filter { $0.title.contains(title) || title.contains($0.title) }
            if contains.count == 1 { return .single(contains[0]) }
            if contains.count > 1 { return .ambiguous(contains) }
        }

        // 3. 只有一个活跃目标，直接用
        if activeGoals.count == 1 { return .single(activeGoals[0]) }

        if activeGoals.isEmpty { return .none }
        return .ambiguous(activeGoals)
    }

    /// 目标歧义预判（Coordinator 生成 goalChoice 选择卡用）：
    /// 命中多个活跃目标时返回候选；单命中/无目标返回 nil，走正常路由。
    func ambiguousGoalCandidates(from data: [String: String]?) -> [Goal]? {
        guard case .ambiguous(let goals) = matchGoal(from: data) else { return nil }
        return goals
    }

    private func handleUpdateGoalField(_ result: ParsedResult) throws -> RouteResult {
        let data = result.extractedData
        switch matchGoal(from: data) {
        case .none:
            return RouteResult(text: "你还没有正在进行的活跃目标。要创建一个吗？")
        case .ambiguous(let goals):
            return goalDisambiguationResult(goals, action: "修改")
        case .single(let goal):
            // 按 field 字段决定改什么
            let field = data?["field"] ?? ""
            let value = data?["value"]

            // 状态变更（达成/暂停）：语义与文案都独立于普通字段修改
            if field.lowercased() == "status" || field == "状态" {
                guard let status = Self.parseGoalStatus(value) else {
                    return RouteResult(text: "没听懂要改成什么状态，可以说「目标达成了」或「暂停这个目标」")
                }
                try GoalRepository.shared.updateStatus(goal, status: status)
                return RouteResult(
                    text: status == .completed
                        ? "目标「\(goal.title)」达成了。"
                        : "已暂停目标「\(goal.title)」，随时可以说「继续」重新开始",
                    linkedEntity: LinkedEntity(type: .goal, id: goal.id)
                )
            }

            try applyGoalFieldUpdate(goal, field: field, value: value)
            return RouteResult(
                text: "已更新「\(goal.title)」",
                linkedEntity: LinkedEntity(type: .goal, id: goal.id)
            )
        }
    }

    /// 目标状态值解析：LLM 输出 completed/paused，同时兜底中文表达
    private static func parseGoalStatus(_ raw: String?) -> GoalStatus? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "completed", "complete", "done", "达成", "完成", "达成目标": return .completed
        case "paused", "pause", "暂停", "放弃", "搁置": return .paused
        default: return nil
        }
    }

    private func applyGoalFieldUpdate(_ goal: Goal, field: String, value: String?) throws {
        let repo = GoalRepository.shared
        let val = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field.lowercased() {
        case "title", "标题":
            try repo.updateFields(goal, title: val ?? goal.title)
        case "summary", "说明":
            try repo.updateFields(goal, summary: val)
        case "deadline", "截止日期", "截止":
            if let val, !val.isEmpty {
                let date = parseDate(from: val) ?? parseFlexibleDate(val)
                try repo.updateFields(goal, deadline: .some(date))
            } else {
                try repo.updateFields(goal, deadline: .some(nil))
            }
        case "desiredoutcome", "期望结果":
            try repo.updateFields(goal, desiredOutcome: val)
        case "motivation", "动机":
            try repo.updateFields(goal, motivation: val)
        default:
            // field 不明确时，把 value 当标题更新（兜底）
            if let val, !val.isEmpty {
                try repo.updateFields(goal, title: val)
            }
        }
    }

    private func handleLinkTaskToGoal(_ result: ParsedResult) throws -> RouteResult {
        let data = result.extractedData
        let taskRepo = TodoRepository.shared
        let activeTasks = taskRepo.activeTasks.filter { !$0.deletedFlag && !$0.archived }

        // 匹配任务
        var matchedTask: TodoTask?
        if let taskTitle = data?["taskTitle"], !taskTitle.isEmpty {
            matchedTask = activeTasks.first { $0.title == taskTitle }
                ?? activeTasks.first { $0.title.contains(taskTitle) || taskTitle.contains($0.title) }
        }
        guard let task = matchedTask else {
            return RouteResult(text: "没找到对应的任务，请告诉我具体是哪个任务。")
        }

        switch matchGoal(from: data) {
        case .none:
            return RouteResult(text: "你还没有正在进行的活跃目标。")
        case .ambiguous(let goals):
            return goalDisambiguationResult(goals, action: "关联任务")
        case .single(let goal):
            try GoalRepository.shared.linkTask(task, to: goal)
            return RouteResult(
                text: "已把「\(task.title)」关联到目标「\(goal.title)」",
                taskId: task.id,
                linkedEntity: LinkedEntity(type: .goal, id: goal.id)
            )
        }
    }

    private func handleLinkHabitToGoal(_ result: ParsedResult) throws -> RouteResult {
        let data = result.extractedData
        let habitRepo = HabitRepository.shared
        let activeHabits = habitRepo.activeHabits.filter { !$0.isArchived }

        // 匹配习惯：先精确等值，再双向包含
        var matchedHabit: Habit?
        if let habitName = data?["habitName"], !habitName.isEmpty {
            matchedHabit = activeHabits.first { $0.name == habitName }
                ?? activeHabits.first { $0.name.contains(habitName) || habitName.contains($0.name) }
        }
        guard let habit = matchedHabit else {
            return RouteResult(text: "没找到对应的习惯，请告诉我具体是哪个习惯。")
        }

        switch matchGoal(from: data) {
        case .none:
            return RouteResult(text: "你还没有正在进行的活跃目标。")
        case .ambiguous(let goals):
            return goalDisambiguationResult(goals, action: "关联习惯")
        case .single(let goal):
            try GoalRepository.shared.linkHabit(habit, to: goal)
            return RouteResult(
                text: "已把「\(habit.name)」关联到目标「\(goal.title)」",
                habitId: habit.id,
                linkedEntity: LinkedEntity(type: .goal, id: goal.id)
            )
        }
    }

    private func handleToggleGoalVisibility(_ result: ParsedResult) throws -> RouteResult {
        let data = result.extractedData
        switch matchGoal(from: data) {
        case .none:
            return RouteResult(text: "你还没有正在进行的活跃目标。")
        case .ambiguous(let goals):
            return goalDisambiguationResult(goals, action: "调整可见性")
        case .single(let goal):
            let enable = data?["enable"]?.lowercased() == "true"
            try GoalRepository.shared.updateAIContext(goal, allow: enable)
            return RouteResult(
                text: enable ? "已允许 HoloAI 参考「\(goal.title)」" : "已关闭 HoloAI 对「\(goal.title)」的参考",
                linkedEntity: LinkedEntity(type: .goal, id: goal.id)
            )
        }
    }

    // MARK: - Log Metric Value

    func recordMetricValue(
        _ result: ParsedResult, originalInput: String?, habitRepo: HabitRepository, goalRepo: GoalRepository,
        recordID: UUID? = nil
    ) throws -> RouteResult {
        let targetHint = result.extractedData?["targetHint"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // 1. 指名了量化目标：goalId 精确（goalChoice 重放注入）→ targetHint 模糊
        switch matchGoalStrict(from: result.extractedData, repo: goalRepo) {
        case .single(let goal) where goal.isQuantitative:
            return try recordMetricToGoal(goal, result: result, originalInput: originalInput,
                                          habitRepo: habitRepo, goalRepo: goalRepo, recordID: recordID)
        case .ambiguous(let goals):
            let notice = goalDisambiguationResult(goals, action: "记录数值到")
            return RouteResult(text: notice.text, status: .failed)
        case .single(let goal):
            // 命中过程型目标：数值对它无意义，转而按习惯名匹配（目标与习惯同名的场景兜底）
            if let habit = matchNumericHabit(named: targetHint, in: habitRepo) {
                return try recordNumericHabit(habit, result: result, originalInput: originalInput,
                                              habitRepo: habitRepo, recordID: recordID)
            }
            return RouteResult(
                text: "「\(goal.title)」是过程型目标，不记录数值。要记到某个数值习惯的话，告诉我习惯名。",
                status: .failed
            )
        case .none:
            // 2. 没指名目标（或没匹配上）：targetHint 像习惯名 → 匹配数值习惯
            if let habit = matchNumericHabit(named: targetHint, in: habitRepo) {
                return try recordNumericHabit(habit, result: result, originalInput: originalInput,
                                              habitRepo: habitRepo, recordID: recordID)
            }
            return RouteResult(text: "请告诉我要记到哪个量化目标或数值习惯。", status: .failed)
        }
    }

    private func recordMetricToGoal(
        _ goal: Goal, result: ParsedResult, originalInput: String?,
        habitRepo: HabitRepository, goalRepo: GoalRepository, recordID: UUID?
    ) throws -> RouteResult {
        guard goal.status == GoalStatus.active.rawValue, let context = goal.managedObjectContext,
              let source = GoalPlanResolver.resultConfiguration(goal: goal, in: context).source,
              !source.isPending else {
            return RouteResult(text: String(localized: "「\(goal.title)」还没有可用的进度来源。"), status: .failed)
        }
        switch source.sourceType {
        case .habit:
            guard let id = source.sourceID, let habit = habitRepo.findHabit(by: id),
                  habit.isNumericType, !habit.isArchived else {
                return RouteResult(
                    text: "「\(goal.title)」的数据源习惯已删除或归档，请到目标详情页重新选择数据源。",
                    status: .failed
                )
            }
            let goalUnit = HoloQuantityUnit.label(source.unit)
            let habitUnit = HoloQuantityUnit.label(habit.unit) ?? goalUnit ?? HoloQuantityUnit.label(habit.unitText)
            guard goalUnit == nil || HoloQuantityUnit.storedFactor(from: habitUnit, to: goalUnit) != nil else {
                return RouteResult(text: String(localized: "「\(goal.title)」与来源习惯的单位不一致，请先核对资料。"), status: .failed)
            }
            return try recordNumericHabit(habit, result: result, originalInput: originalInput,
                                          habitRepo: habitRepo, storageUnit: habitUnit, defaultUnit: goalUnit,
                                          bindingGoal: goal, recordID: recordID)
        case .manual:
            return try recordManualGoalQuantity(goal, result: result, originalInput: originalInput,
                                                storageUnit: source.unit, goalRepo: goalRepo, recordID: recordID)
        case .ledger:
            return RouteResult(
                text: "「\(goal.title)」是存钱目标，进度按账本自动计算。记账请直接记一笔账，比如「发工资了 8000」。",
                status: .failed
            )
        case .healthKit:
            return RouteResult(
                text: "「\(goal.title)」会自动从苹果健康同步，无需手动录入。",
                status: .failed
            )
        }
    }

    /// 按名称匹配活跃数值习惯（先精确等值再双向包含；打卡型习惯不参与）
    private func matchNumericHabit(named name: String?, in repository: HabitRepository) -> Habit? {
        guard let name, !name.isEmpty else { return nil }
        repository.setup()
        let numericHabits = repository.activeHabits.filter { !$0.isArchived && $0.isNumericType }
        let exact = numericHabits.filter { $0.name == name }
        let matches = exact.isEmpty ? numericHabits.filter { $0.name.contains(name) || name.contains($0.name) } : exact
        return matches.count == 1 ? matches.first : nil
    }

    /// 严格目标匹配（log_metric_value 专用）：goalId 精确 / targetHint 模糊，
    /// 不做「唯一活跃目标」兜底——用户没指名目标时优先按习惯名匹配
    private func matchGoalStrict(from data: [String: String]?, repo: GoalRepository? = nil) -> GoalMatchResult {
        let repo = repo ?? .shared
        let activeGoals = repo.activeGoals()

        if let idStr = data?["goalId"], let uuid = UUID(uuidString: idStr),
           let goal = repo.findGoal(by: uuid) {
            return .single(goal)
        }
        guard let title = data?["targetHint"], !title.isEmpty else { return .none }
        let exact = activeGoals.filter { $0.title == title }
        if exact.count == 1 { return .single(exact[0]) }
        let contains = activeGoals.filter { $0.title.contains(title) || title.contains($0.title) }
        if contains.count == 1 { return .single(contains[0]) }
        if contains.count > 1 { return .ambiguous(contains) }
        return .none
    }

    /// log_metric_value 的目标歧义预判（Coordinator 发 goalChoice 卡用）：
    /// 用户指名了目标（goalId/targetHint）且命中多个才弹选择卡，否则走习惯名匹配
    func ambiguousGoalCandidatesForMetricLog(from data: [String: String]?) -> [Goal]? {
        guard case .ambiguous(let goals) = matchGoalStrict(from: data) else { return nil }
        return goals
    }

    /// 多目标歧义：返回候选列表（纯文本反问兜底；完整 pending 卡片由 ConversationCoordinator 处理）
    private func goalDisambiguationResult(_ goals: [Goal], action: String) -> RouteResult {
        let list = goals.prefix(5).enumerated().map { (i, g) in
            "\(i + 1)）\(g.title)"
        }.joined(separator: "\n")
        return RouteResult(text: "要\(action)哪个目标？\n\(list)\n请告诉我具体的目标名称。")
    }

    /// 灵活日期解析（"年底"、"下个月"、"12月31日" 等），返回 nil 表示无法解析
    private func parseFlexibleDate(_ text: String) -> Date? {
        let calendar = Calendar.current
        let now = Date()
        let lower = text.lowercased()
        switch lower {
        case "年底":
            return calendar.date(from: DateComponents(year: calendar.component(.year, from: now), month: 12, day: 31))
        case "年底前":
            return calendar.date(from: DateComponents(year: calendar.component(.year, from: now), month: 12, day: 31))
        case "下个月底":
            let nextMonth = calendar.date(byAdding: .month, value: 1, to: now)!
            let range = calendar.range(of: .day, in: .month, for: nextMonth)!
            let comps = calendar.dateComponents([.year, .month], from: nextMonth)
            return calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: range.count))
        case "下个月", "下月底":
            return calendar.date(byAdding: .month, value: 1, to: now)
        default:
            return parseDate(from: text)
        }
    }

    private func recordNumericHabit(
        _ habit: Habit, result: ParsedResult, originalInput: String?, habitRepo: HabitRepository,
        storageUnit: String? = nil, defaultUnit: String? = nil, bindingGoal: Goal? = nil, recordID: UUID? = nil
    ) throws -> RouteResult {
        let unit = storageUnit ?? HoloQuantityUnit.label(habit.unitText)
        let target = QuantityTarget(entity: LinkedEntity(type: .habit, id: habit.id), storageUnit: unit,
                                    defaultUnit: defaultUnit ?? unit, title: habit.name, bindingGoalID: bindingGoal?.id)
        return try withQuantity(result, originalInput: originalInput, target: target) { quantity in
            try saveHabitQuantity(quantity, habit: habit, intent: result.intent, originalInput: originalInput,
                                  goalTitle: bindingGoal?.title, habitRepo: habitRepo, recordID: recordID)
        }
    }

    private func recordManualGoalQuantity(
        _ goal: Goal, result: ParsedResult, originalInput: String?, storageUnit: String?,
        goalRepo: GoalRepository, recordID: UUID? = nil
    ) throws -> RouteResult {
        let target = QuantityTarget(entity: LinkedEntity(type: .goal, id: goal.id), storageUnit: storageUnit,
                                    defaultUnit: storageUnit, title: goal.title)
        return try withQuantity(result, originalInput: originalInput, target: target) { quantity in
            try saveGoalQuantity(quantity, goal: goal, originalInput: originalInput, goalRepo: goalRepo, recordID: recordID)
        }
    }

    private func withQuantity(
        _ result: ParsedResult, originalInput: String?, target: QuantityTarget,
        save: (AIQuantityInput.SavedValue) throws -> RouteResult
    ) throws -> RouteResult {
        let weight = result.intent == .recordWeight
        let relatedNames = [result.extractedData?["habitName"], result.extractedData?["targetHint"], target.title]
            .compactMap(HoloQuantityUnit.label)
        let names = weight ? relatedNames + ["体重", "體重", "称重", "秤重", "刚称", "剛稱"] : relatedNames
        let quantity = AIQuantityInput.resolve(
            data: result.extractedData, valueKeys: weight ? ["weight"] : ["habitValue", "value", "amount"],
            originalInput: originalInput, storageUnit: target.storageUnit, defaultUnit: target.defaultUnit, names: names
        )
        return try completeQuantity(quantity, intent: result.intent, target: target, save: save)
    }

    private func completeQuantity(
        _ result: Result<AIQuantityInput.SavedValue, AIQuantityInput.Issue>, intent: AIIntent,
        target: QuantityTarget, save: (AIQuantityInput.SavedValue) throws -> RouteResult
    ) throws -> RouteResult {
        if case .success(let quantity) = result, intent != .recordWeight || quantity.value > 0 {
            return try save(quantity)
        }
        let issue: AIQuantityInput.Issue?
        if case .failure(let err) = result {
            issue = err
        } else {
            issue = .unverified
        }
        let text: String
        if let unit = target.storageUnit, case .failure(.incompatibleUnit) = result {
            text = String(localized: "「\(target.title)」按\(unit)记录。请补充这一项的数值和单位。")
        } else {
            text = String(localized: "请补充「\(target.title)」这一项的数值和单位。")
        }
        return RouteResult(text: text, status: .skipped, pendingQuantity: target, quantityIssue: issue)
    }

    /// 补充输入直接交给上次已经确定的来源，沿用该动作身份。
    func resumeQuantity(
        _ text: String, intent: AIIntent, target: QuantityTarget, recordID: UUID,
        habitRepo: HabitRepository, goalRepo: GoalRepository
    ) throws -> RouteResult? {
        guard let quantity = AIQuantityInput.resolveReply(text, storageUnit: target.storageUnit, defaultUnit: target.defaultUnit) else {
            return nil
        }
        let changed = RouteResult(
            text: String(localized: "「\(target.title)」的来源或单位已变更，请重新说这一项的名称、数值和单位。"),
            status: .failed
        )
        switch target.entity.type {
        case .habit:
            guard let habit = habitRepo.findHabit(by: target.entity.id),
                  habit.isNumericType, !habit.isArchived, !habit.isPaused else { return changed }
            var bindingUnit: String?
            var goalTitle: String?
            if let id = target.bindingGoalID {
                guard let goal = goalRepo.findGoal(by: id), goal.status == GoalStatus.active.rawValue,
                      let context = goal.managedObjectContext,
                      let source = GoalPlanResolver.resultConfiguration(goal: goal, in: context).source,
                      source.sourceType == .habit, source.sourceID == habit.id, !source.isPending else { return changed }
                bindingUnit = HoloQuantityUnit.label(source.unit)
                goalTitle = goal.title
            }
            let currentUnit = HoloQuantityUnit.label(habit.unit) ?? bindingUnit ?? HoloQuantityUnit.label(habit.unitText)
            guard HoloQuantityUnit.sameStorageUnit(currentUnit, target.storageUnit),
                  HoloQuantityUnit.sameStorageUnit(bindingUnit ?? currentUnit, target.defaultUnit) else { return changed }
            return try completeQuantity(quantity, intent: intent, target: target) { value in
                try saveHabitQuantity(value, habit: habit, intent: intent, originalInput: nil,
                                      goalTitle: goalTitle, habitRepo: habitRepo, recordID: recordID)
            }
        case .goal:
            guard let goal = goalRepo.findGoal(by: target.entity.id),
                  goal.status == GoalStatus.active.rawValue, let context = goal.managedObjectContext,
                  let source = GoalPlanResolver.resultConfiguration(goal: goal, in: context).source,
                  source.sourceType == .manual, !source.isPending,
                  HoloQuantityUnit.sameStorageUnit(source.unit ?? (intent == .recordWeight ? "kg" : nil), target.storageUnit)
            else { return changed }
            return try completeQuantity(quantity, intent: intent, target: target) { value in
                try saveGoalQuantity(value, goal: goal, originalInput: nil, goalRepo: goalRepo, recordID: recordID)
            }
        default:
            return changed
        }
    }

    private func saveHabitQuantity(
        _ quantity: AIQuantityInput.SavedValue, habit: Habit, intent: AIIntent, originalInput: String?,
        goalTitle: String?, habitRepo: HabitRepository, recordID: UUID?
    ) throws -> RouteResult {
        let note = Self.habitRecordNote(originalInput: originalInput, habitNames: [habit.name],
                                        removableTokens: [quantity.observedText].compactMap { $0 })
        let record = try habitRepo.addNumericRecord(for: habit, value: quantity.value, note: note,
                                                   analyticsSource: "ai", recordID: recordID)
        guard let persisted = record.valueDouble, persisted.isFinite else { throw HabitError.invalidData }
        let saved = AIQuantityInput.SavedValue(value: persisted, unit: quantity.unit)
        let text: String
        if intent == .recordWeight {
            text = String(localized: "已记录体重 \(saved.displayText)")
        } else if let goalTitle {
            text = String(localized: "已记录「\(habit.name)」\(saved.displayText)，计入目标「\(goalTitle)」")
        } else {
            let verb = habit.isBadHabit || intent == .logMetricValue ? "已记录" : "已更新"
            text = "\(verb)「\(habit.name)」\(saved.displayText)"
        }
        return RouteResult(
            text: text, habitId: habit.id, linkedEntity: LinkedEntity(type: .habit, id: habit.id),
            habitCheckIn: HabitCheckInReceipt(name: habit.name, completed: true, recordedValue: saved.displayText),
            savedQuantity: saved
        )
    }

    private func saveGoalQuantity(
        _ quantity: AIQuantityInput.SavedValue, goal: Goal, originalInput: String?,
        goalRepo: GoalRepository, recordID: UUID?
    ) throws -> RouteResult {
        let note = Self.habitRecordNote(originalInput: originalInput, habitNames: [goal.title],
                                        removableTokens: [quantity.observedText].compactMap { $0 })
        let record = try goalRepo.addMetricLog(for: goal, value: quantity.value, note: note, recordID: recordID)
        let saved = AIQuantityInput.SavedValue(value: record.value, unit: quantity.unit)
        GoalNotificationService.broadcastGoalDataChange()
        return RouteResult(
            text: String(localized: "已记录「\(goal.title)」\(saved.displayText)"),
            linkedEntity: LinkedEntity(type: .goal, id: goal.id), savedQuantity: saved
        )
    }

    // MARK: - Complete Task

    private func handleCompleteTask(_ result: ParsedResult) throws -> RouteResult {
        guard let keyword = result.extractedData?["taskKeyword"], !keyword.isEmpty else {
            return RouteResult(text: "请告诉我要完成哪个任务，比如「完成买牛奶」")
        }

        let todoRepo = TodoRepository.shared
        let matches = searchTasks(keyword: keyword)

        if matches.isEmpty {
            return RouteResult(text: "未找到匹配「\(keyword)」的任务，请说得更具体一些")
        }
        if matches.count > 1 {
            let list = matches.prefix(5).enumerated().map { (i, task) in
                "\(i + 1)）\(task.title)"
            }.joined(separator: "\n")
            return RouteResult(text: "找到多个匹配的任务：\n\(list)\n请确认是哪个")
        }

        let task = matches[0]
        try todoRepo.completeTask(task)
        logger.info("任务已完成：\(task.title)")
        let dueText: String? = task.dueDate.map {
            TaskPendingDefaults.formatUserDueDate($0, hasTime: !task.isAllDay)
        }
        return RouteResult(
            text: "已完成任务：\(task.title)",
            taskId: task.id,
            linkedEntity: LinkedEntity(type: .task, id: task.id),
            taskTitle: task.title,
            taskDueDateText: dueText
        )
    }

    // MARK: - Update Task

    private func handleUpdateTask(_ result: ParsedResult, originalInput: String? = nil) throws -> RouteResult {
        guard let data = result.extractedData else {
            return RouteResult(text: "请告诉我要修改哪个任务")
        }

        // 按任务 ID 精确锁定（HoloAI 调整日历镜像事件时由 target_task_id 传入）：不经过关键词匹配，同名任务不会歧义
        let lookupDescription = data["taskKeyword"] ?? data["taskId"] ?? ""
        let matches: [TodoTask]
        if let taskID = data["taskId"].flatMap(UUID.init(uuidString:)),
           let lockedTask = TodoRepository.shared.findTask(by: taskID) {
            matches = [lockedTask]
        } else {
            guard let keyword = data["taskKeyword"], !keyword.isEmpty else {
                return RouteResult(text: "请告诉我要修改哪个任务")
            }
            matches = searchTasks(keyword: keyword)
        }

        if matches.isEmpty {
            return RouteResult(text: "未找到匹配「\(lookupDescription)」的任务，请说得更具体一些")
        }
        if matches.count > 1 {
            let list = matches.prefix(5).enumerated().map { (i, task) in
                "\(i + 1)）\(task.title)"
            }.joined(separator: "\n")
            return RouteResult(text: "找到多个匹配的任务：\n\(list)\n请确认是哪个")
        }

        let task = matches[0]
        let todoRepo = TodoRepository.shared
        let newTitle = data["title"]
        let newDesc = data["description"]
        let priority = parsePriority(data["priority"])

        // 时间解析复用 create_task 同款解析（含原文兜底），
        // 解决「明晚」「今晚10点」等相对时间 LLM 漏填时间时的解析问题。
        // 用户没提到时间时 dueDateText 为 nil，返回 (nil, false)，不会误改原时间。
        let (dueDate, hasTime) = TaskPendingDefaults.resolveUpdateDueDate(
            data: data,
            originalInput: originalInput
        )

        // 只在用户确实要改时间（dueDate 非空）时同步 isAllDay，避免误标原无截止时间任务。
        let isAllDay: Bool? = dueDate != nil ? !hasTime : nil

        // 四象限两轴与提醒开关（与原地语音共用同一套原子语义）
        var importanceUpdate: TaskImportance? = nil
        var urgencyUpdate: TaskUrgencyMode? = nil
        if let q = data["quadrant"] {
            switch q {
            case "doFirst": importanceUpdate = .p1; urgencyUpdate = .p1
            case "scheduleTime": importanceUpdate = .p1; urgencyUpdate = .p3
            case "batchHandle": importanceUpdate = .p3; urgencyUpdate = .p1
            case "reviewLater": importanceUpdate = .p3; urgencyUpdate = .p3
            case "unclassified": importanceUpdate = .unknown; urgencyUpdate = .unknown
            default: break
            }
        }
        var remindersUpdate: Set<TaskReminder>? = nil
        if let remStr = data["enableReminder"]?.lowercased() {
            var tempMutation = TaskVoiceMutation()
            if remStr == "true" {
                tempMutation.enableReminder = true
                tempMutation.reminderOffsetMinutes = data["reminderOffsetMinutes"].flatMap(Int.init)
            } else if remStr == "false" {
                tempMutation.disableReminder = true
            }
            let calc = TaskVoiceActionEngine.computeReminderUpdate(
                mutation: tempMutation,
                effectiveDueDate: dueDate ?? task.dueDate,
                effectiveIsAllDay: isAllDay ?? task.isAllDay,
                existingReminders: Set(task.remindersArray)
            )
            remindersUpdate = calc.reminders
        }

        try todoRepo.updateTask(
            task,
            title: newTitle,
            description: newDesc,
            priority: priority,
            importance: importanceUpdate,
            urgencyMode: urgencyUpdate,
            // 用户没提到时间时 map 产 nil = 不修改原截止时间
            dueDate: dueDate.map { TodoRepository.TaskDueDateUpdate.set($0) },
            isAllDay: isAllDay,
            reminders: remindersUpdate
        )

        logger.info("任务已更新：\(task.title)")
        let effectiveDueDateText: String? = (dueDate ?? task.dueDate).map {
            TaskPendingDefaults.formatUserDueDate($0, hasTime: hasTime || !task.isAllDay)
        }
        return RouteResult(
            text: AIResponseTextBuilder.taskUpdated(
                title: newTitle ?? task.title,
                dueDate: dueDate,
                hasTime: hasTime
            ),
            taskId: task.id,
            linkedEntity: LinkedEntity(type: .task, id: task.id),
            taskTitle: newTitle ?? task.title,
            taskDueDateText: effectiveDueDateText
        )
    }

    // MARK: - Delete Task

    private func handleDeleteTask(_ result: ParsedResult) throws -> RouteResult {
        guard let keyword = result.extractedData?["taskKeyword"], !keyword.isEmpty else {
            return RouteResult(text: "请告诉我要删除哪个任务")
        }

        // 唯一匹配已被 Coordinator 拦截成「删除确认卡」；走到这里的只剩无匹配/多匹配场景
        let matches = searchTasks(keyword: keyword)

        if matches.isEmpty {
            return RouteResult(text: "未找到匹配「\(keyword)」的任务，请说得更具体一些")
        }
        let list = matches.prefix(5).enumerated().map { (i, task) in
            "\(i + 1)）\(task.title)"
        }.joined(separator: "\n")
        return RouteResult(text: "找到多个匹配的任务：\n\(list)\n请说得更具体一些")
    }

    /// 删除预检：关键词唯一命中未完成任务时返回它（Coordinator 据此生成删除确认卡）
    func matchUniqueTaskForDeletion(keyword: String) -> TodoTask? {
        let matches = searchTasks(keyword: keyword)
        guard matches.count == 1 else { return nil }
        return matches.first
    }

    // MARK: - Create Note

    private func handleCreateNote(_ result: ParsedResult) throws -> RouteResult {
        guard let data = result.extractedData,
              let content = data["noteContent"], !content.isEmpty else {
            return RouteResult(text: result.responseText ?? "请告诉我要记录的内容")
        }

        let tagStr = data["tags"]
        let tags = parseCSVTags(tagStr)

        let thoughtRepo = ThoughtRepository()
        let thought = try thoughtRepo.create(content: content, mood: nil, tags: tags)
        HoloProductAnalytics.shared.track(.thoughtCreated, ["source": "ai"])

        logger.info("笔记已创建")
        return RouteResult(
            text: "已记录笔记",
            thoughtId: thought.id,
            linkedEntity: LinkedEntity(type: .thought, id: thought.id)
        )
    }

    // MARK: - Anniversary 写操作（对话创建/修改纪念日）

    private func handleCreateAnniversary(_ result: ParsedResult, originalInput: String? = nil) async throws -> RouteResult {
        guard let data = result.extractedData,
              let title = data["anniversaryTitle"], !title.isEmpty else {
            return RouteResult(text: result.responseText ?? "请告诉我纪念日名称")
        }

        let dateText = data["anniversaryDate"]
        guard let resolution = resolveAnniversaryDate(dateText: dateText, originalInput: originalInput) else {
            return RouteResult(text: "请告诉我具体日期，比如「10月3号是爸妈结婚纪念日」或「农历八月初五」")
        }

        let type = AnniversaryType(rawValue: data["typeCandidate"] ?? "") ?? .anniversary
        let repeatYearly: Bool
        if let repeatStr = data["repeatYearly"], !repeatStr.isEmpty {
            repeatYearly = repeatStr.lowercased() == "true"
        } else {
            repeatYearly = type.defaultRepeatYearly
        }

        let item = try await AnniversaryRepository.shared.addAnniversary(
            title: title,
            date: resolution.date,
            type: type,
            repeatYearly: repeatYearly,
            isLunar: resolution.isLunar
        )

        return RouteResult(
            text: "已创建\(type.displayName)「\(title)」（\(Self.anniversaryDisplayDate(resolution))）",
            linkedEntity: LinkedEntity(type: .anniversary, id: item.id)
        )
    }

    private func handleUpdateAnniversary(_ result: ParsedResult, originalInput: String? = nil) async throws -> RouteResult {
        guard let data = result.extractedData,
              let keyword = data["anniversaryKeyword"], !keyword.isEmpty else {
            return RouteResult(text: result.responseText ?? "请告诉我要修改哪个纪念日")
        }

        // 唯一匹配才执行（同 update_task 模式）：精确 > 包含；无命中/多命中走文本追问
        let repo = AnniversaryRepository.shared
        repo.setup()
        let candidates = repo.activeAnniversaries
        let matched: Anniversary?
        if let exact = candidates.first(where: { $0.title == keyword }) {
            matched = exact
        } else {
            let fuzzy = candidates.filter { $0.title.contains(keyword) || keyword.contains($0.title) }
            matched = fuzzy.count == 1 ? fuzzy[0] : nil
        }
        guard let item = matched else {
            if candidates.isEmpty {
                return RouteResult(text: "你还没有纪念日记录")
            }
            return RouteResult(text: "没找到唯一对应的纪念日，请说得更具体一些（比如用完整名称）")
        }

        let newTitle = data["anniversaryTitle"]
        let resolution = resolveAnniversaryDate(dateText: data["anniversaryDate"], originalInput: nil)
        guard newTitle != nil || resolution != nil else {
            return RouteResult(text: "请说明要改成什么（新日期或新名称）")
        }

        try await repo.updateAnniversary(item, title: newTitle, date: resolution?.date, isLunar: resolution?.isLunar)

        var text = "已更新\(item.anniversaryType.displayName)「\(newTitle ?? item.title)」"
        if let resolution {
            text += "，日期改为 \(Self.anniversaryDisplayDate(resolution))"
        }
        return RouteResult(text: text, linkedEntity: LinkedEntity(type: .anniversary, id: item.id))
    }

    /// 纪念日日期的解析结果：`lunarDate` 非空表示对话里说的是农历。
    /// 农历只是日期的表达方式，是否年年重复由 repeatYearly 决定，两者相互独立。
    private struct AnniversaryDateResolution {
        let date: Date
        let lunarDate: LunarDate?

        var isLunar: Bool { lunarDate != nil }
    }

    /// 对话里的纪念日日期：先认农历写法（「农历八月初五」「闰四月初一」），认不出再按公历解析。
    /// 带农历字样却认不出细节的文本不回落公历——「农历8月5日」否则会被 NLDateParser 当成公历 8 月 5 日。
    private func resolveAnniversaryDate(dateText: String?, originalInput: String?) -> AnniversaryDateResolution? {
        let now = Date()
        for text in [dateText, originalInput].compactMap({ $0 }) {
            if let lunar = ChineseLunarCalendar.lunarDate(fromText: text, reference: now),
               let date = ChineseLunarCalendar.date(
                    lunarYear: lunar.year, month: lunar.month, day: lunar.day, isLeapMonth: lunar.isLeapMonth) {
                return AnniversaryDateResolution(date: date, lunarDate: lunar)
            }
            if ChineseLunarCalendar.isLunarNotation(text) { return nil }
            if let date = parseDate(from: text) ?? parseFlexibleDate(text) {
                return AnniversaryDateResolution(date: date, lunarDate: nil)
            }
        }
        return nil
    }

    /// 纪念日日期展示：农历显示农历月日；公历同年省年份
    private static func anniversaryDisplayDate(_ resolution: AnniversaryDateResolution) -> String {
        if let lunar = resolution.lunarDate {
            return "农历" + ChineseLunarCalendar.lunarDateText(lunar, style: .chinese)
        }
        return anniversaryDisplayDate(resolution.date)
    }

    /// 纪念日日期展示（同年省年份）
    private static func anniversaryDisplayDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        let calendar = Calendar.current
        formatter.dateFormat = calendar.isDate(date, equalTo: Date(), toGranularity: .year) ? "M月d日" : "yyyy年M月d日"
        return formatter.string(from: date)
    }

    // MARK: - Query Tasks

    private func handleQueryTasks(_ result: ParsedResult, originalInput: String? = nil) throws -> RouteResult {
        let todoRepo = TodoRepository.shared
        let now = Date()
        let calendar = Calendar.current

        let filter = TaskQueryEngine.parseFilter(
            extractedData: result.extractedData,
            originalInput: originalInput
        )

        let sourceTasks: [TaskQuerySourceTask] = todoRepo.activeTasks
            .filter { !$0.deletedFlag }
            .map { task in
                let reminderSummary = task.remindersArray.first?.displayTitle
                return TaskQuerySourceTask(
                    id: task.id,
                    title: task.title,
                    desc: task.desc,
                    dueDate: task.dueDate,
                    isAllDay: task.isAllDay,
                    completed: task.completed,
                    completedAt: task.completedAt,
                    isHighPriority: task.taskPriority == .high || task.importance == .p1,
                    reminderSummary: reminderSummary,
                    listName: task.list?.name
                )
            }

        var sourceHabits: [TaskQuerySourceHabit] = []
        if filter.includeHabits {
            let todayStart = calendar.startOfDay(for: now)
            sourceHabits = HabitRepository.shared.activeHabits
                .filter { !$0.isArchived }
                .map { habit in
                    let doneToday = habit.recordsArray.contains { record in
                        calendar.isDate(record.date, inSameDayAs: todayStart) && record.isCompleted
                    }
                    let streak = HabitRepository.shared.calculateStreakInfo(for: habit).value
                    return TaskQuerySourceHabit(
                        id: habit.id,
                        name: habit.name,
                        isCompletedToday: doneToday,
                        streakDays: streak
                    )
                }
        }

        var sourceAnniversaries: [TaskQuerySourceAnniversary] = []
        if filter.includeAnniversaries {
            let todayStart = calendar.startOfDay(for: now)
            sourceAnniversaries = AnniversaryRepository.shared.activeAnniversaries
                .filter { !$0.isArchived && !$0.isSoftDeleted }
                .compactMap { ann -> TaskQuerySourceAnniversary? in
                    let occ: Date
                    if ann.repeatYearly {
                        var comps = calendar.dateComponents([.month, .day], from: ann.date)
                        comps.year = calendar.component(.year, from: todayStart)
                        if let thisYear = calendar.date(from: comps) {
                            occ = thisYear < todayStart
                                ? (calendar.date(byAdding: .year, value: 1, to: thisYear) ?? thisYear)
                                : thisYear
                        } else {
                            occ = ann.date
                        }
                    } else {
                        occ = ann.date
                    }
                    let reminder = ann.reminderEnabled ? String(localized: "已设提醒") : nil
                    return TaskQuerySourceAnniversary(
                        id: ann.id,
                        title: ann.title,
                        occurrenceDate: occ,
                        reminderText: reminder
                    )
                }
        }

        let payload = TaskQueryEngine.buildPayload(
            filter: filter,
            tasks: sourceTasks,
            habits: sourceHabits,
            anniversaries: sourceAnniversaries,
            now: now,
            calendar: calendar
        )

        let fallbackText = payload.leadCaption.isEmpty
            ? (payload.emptyTitle ?? String(localized: "目前没有符合条件的待办任务"))
            : payload.leadCaption

        return RouteResult(
            text: fallbackText,
            taskQueryPayloadJSON: payload.toJSONString()
        )
    }

    // MARK: - Query Habits

    private func handleQueryHabits(_ result: ParsedResult) throws -> RouteResult {
        let habitRepo = HabitRepository.shared
        let habits = habitRepo.activeHabits.filter { !$0.isArchived }

        if habits.isEmpty {
            return RouteResult(text: "目前没有活跃的习惯")
        }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())

        let lines = habits.map { habit in
            let hasRecordToday = habit.recordsArray.contains { record in
                calendar.isDate(record.date, inSameDayAs: today) && record.isCompleted
            }
            let status = hasRecordToday ? "✅ 已打卡" : "○ 未打卡"
            return "- \(habit.name)：\(status)"
        }

        return RouteResult(text: "今日习惯状态：\n" + lines.joined(separator: "\n"))
    }

    // MARK: - Task Matching

    /// 任务搜索：精确匹配 > 标题包含 > 备注包含，按匹配优先级排序；
    /// 若原词未命中，剥离口语尾部泛词（「的任务/任务/待办」）后再兜底匹配一次。
    private func searchTasks(keyword: String) -> [TodoTask] {
        let todoRepo = TodoRepository.shared
        let active = todoRepo.activeTasks.filter { !$0.completed && !$0.deletedFlag }

        let direct = matchTasks(active: active, keyword: keyword)
        if !direct.isEmpty { return direct }

        let stripped = Self.stripTaskReferenceSuffix(from: keyword)
        if stripped != keyword, stripped.count >= 2 {
            return matchTasks(active: active, keyword: stripped)
        }
        return []
    }

    private func matchTasks(active: [TodoTask], keyword: String) -> [TodoTask] {
        let lowerKeyword = keyword.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lowerKeyword.isEmpty else { return [] }

        // 三级匹配
        var exactMatches: [TodoTask] = []
        var titleContains: [TodoTask] = []
        var descContains: [TodoTask] = []

        for task in active {
            if task.title.lowercased() == lowerKeyword {
                exactMatches.append(task)
            } else if task.title.lowercased().contains(lowerKeyword) {
                titleContains.append(task)
            } else if let desc = task.desc, desc.lowercased().contains(lowerKeyword) {
                descContains.append(task)
            }
        }

        // 同优先级内按创建时间倒序
        let sortByDate: (TodoTask, TodoTask) -> Bool = { $0.createdAt > $1.createdAt }
        return exactMatches.sorted(by: sortByDate)
            + titleContains.sorted(by: sortByDate)
            + descContains.sorted(by: sortByDate)
    }

    private static func stripTaskReferenceSuffix(from keyword: String) -> String {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["的任务", "的待办", "的清单", "任务", "待办", "清单"] {
            if trimmed.hasSuffix(suffix) {
                let core = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if core.count >= 2 { return core }
            }
        }
        return trimmed
    }

    // MARK: - Date & Tag Utilities

    /// 解析日期字符串，支持标准格式和中文自然语言
    private func parseDate(from string: String?) -> Date? {
        guard let string = string else { return nil }
        return NLDateParser.parse(string)
    }

    /// 格式化日期为 M月d日
    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }

    /// 解析优先级字符串为 TaskPriority
    private func parsePriority(_ string: String?) -> TaskPriority? {
        guard let string = string else { return nil }
        switch string {
        case "3", "urgent": return .urgent
        case "2", "high": return .high
        case "1", "medium": return .medium
        case "0", "low": return .low
        default: return nil
        }
    }

    /// 解析逗号分隔的标签字符串为 [String]
    private func parseCSVTags(_ string: String?) -> [String] {
        guard let string = string, !string.isEmpty else { return [] }
        return string.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - Category Matching

    private func resolvedCategoryDisplayNames(
        for category: Category?,
        type: TransactionType
    ) async throws -> (primary: String?, sub: String?) {
        guard let category else { return (nil, nil) }

        if let parentID = category.parentId {
            let allCategories = try await FinanceRepository.shared.getCategories(by: type)
            if let parent = allCategories.first(where: { $0.id == parentID }) {
                return (parent.name, category.name)
            }
        }

        return (category.name, nil)
    }

    /// 分类解析整体搬迁至 FinanceTransactionDraftResolver（2026-09-14 完整方案 §27.2：
    /// 抽出而非复制，文本聊天与图片识别共用同一条分类链）。这里保持委托，调用点不变。
    private func matchCategory(
        primaryCategory: String?,
        subCategory: String?,
        categoryCandidate: String?,
        normalizedCategoryCandidate: String?,
        semanticCategoryHint: String?,
        note: String,
        type: TransactionType
    ) async throws -> Category? {
        try await FinanceTransactionDraftResolver.shared.matchCategory(
            primaryCategory: primaryCategory,
            subCategory: subCategory,
            categoryCandidate: categoryCandidate,
            normalizedCategoryCandidate: normalizedCategoryCandidate,
            semanticCategoryHint: semanticCategoryHint,
            note: note,
            type: type
        )
    }

    private func transactionNote(from data: [String: String]) -> String? {
        for key in ["note", "categoryCandidate"] {
            if let value = data[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    // MARK: - AI 落账写入辅助（2026-09-14 完整方案 §24.4/§27.2）

    /// 账户解析：截图识别确认流注入 visionAccountId（识别出的支付通道匹配账户）时
    /// 一次 save 直接落到目标账户，不再「先落默认、确认后再搬运」；
    /// 聊天通道的 accountCandidate（用户话中点名的账户，2026-11-01 起 AI 回传）次优先；
    /// 均未命中时走默认账户（既有口径）。
    private func resolveWriteAccount(from data: [String: String], repo: FinanceRepository) async throws -> Account? {
        if let idString = data["visionAccountId"],
           let id = UUID(uuidString: idString),
           let account = repo.findAccount(by: id),
           !account.isArchived, account.deletedAt == nil {
            return account
        }
        if let named = FinanceTransactionDraftResolver.matchAccount(candidate: data["accountCandidate"]) {
            return named
        }
        return try await repo.getDefaultAccount()
    }

    /// 幂等重试：失败卡重试/对账回 pending 后再确认时，按来源键返回既有交易，不重复入账（§24.4）
    private func existingTransactionIfReconfirmed(from data: [String: String], repo: FinanceRepository) -> Transaction? {
        guard let srcMsg = data["aiSourceMessageId"], let srcItem = data["aiSourceItemId"] else { return nil }
        return repo.findTransactionByAISource(messageId: srcMsg, itemId: srcItem)
    }

    // MARK: - Memory Insight Generation

    private func handleGenerateMemoryInsight(_ result: ParsedResult) async -> RouteResult {
        let data = result.extractedData
        let periodStr = data?["periodType"] ?? "weekly"
        let periodType: MemoryInsightPeriodType = periodStr == "monthly" ? .monthly : .weekly

        let (start, end): (Date, Date)
        if periodType == .weekly {
            let period = WeeklyObservationPeriod.previousCompletedWeek(containing: Date())
            (start, end) = (period.start, period.end)
        } else {
            (start, end) = MemoryInsightContextBuilder.periodRange(
                periodType: periodType,
                referenceDate: Date()
            )
        }

        let service = MemoryInsightService.shared

        guard service.isAIConfigured else {
            return RouteResult(
                text: "AI 服务暂时不可用，请稍后重试。"
            )
        }

        do {
            let insight = try await service.generateInsight(
                periodType: periodType,
                start: start,
                end: end,
                forceRefresh: false
            )
            let periodLabel = periodType == .weekly ? "上周" : "本月"
            return RouteResult(
                text: "已生成\(periodLabel)回放「\(insight.title)」，你可以在记忆长廊中查看完整内容。",
                linkedEntity: LinkedEntity(
                    type: .memoryInsight,
                    id: insight.id
                )
            )
        } catch let error as MemoryInsightError {
            logger.error("Chat 触发洞察生成失败：\(error.localizedDescription)")
            // 未授权时给出专属引导文案，其余错误沿用通用重试文案（方案 §4.1.3）
            let text: String
            switch error {
            case .aiDataProcessingConsentRequired:
                text = "开启 AI 数据处理授权后可生成本周观察。"
            default:
                text = "生成回放失败：\(error.localizedDescription)。请稍后重试。"
            }
            return RouteResult(text: text)
        } catch let error as HoloQuotaError {
            // 额度耗尽：文案已含周期与升级指引，不接「请稍后重试」——
            // 重置前重试必失败，误导用户反复尝试。
            logger.info("Chat 触发洞察生成因额度终止：\(error.diagnosticDescription)")
            return RouteResult(text: error.userMessage)
        } catch {
            logger.error("Chat 触发洞察生成失败：\(error.localizedDescription)")
            return RouteResult(
                text: "生成回放失败：\(error.localizedDescription)。请稍后重试。"
            )
        }
    }

    // MARK: - Installment Expense

    private func handleInstallmentExpense(data: [String: String], amount: Decimal, amountStr: String) async throws -> RouteResult {
        guard let periodsStr = data["installmentPeriods"],
              let periods = Int(periodsStr),
              (2...36).contains(periods) else {
            return RouteResult(text: "分期期数无效，请使用 2-36 期")
        }

        let feePerPeriod = Decimal(string: data["installmentFeePerPeriod"] ?? "0") ?? 0
        let note = data["note"]
        let categoryCandidate = data["categoryCandidate"]

        let categoryRepo = FinanceRepository.shared
        var category = try await matchCategory(
            primaryCategory: data["primaryCategory"],
            subCategory: data["subCategory"],
            categoryCandidate: categoryCandidate,
            normalizedCategoryCandidate: data["normalizedCategoryCandidate"],
            semanticCategoryHint: data["semanticCategoryHint"],
            note: note ?? "",
            type: .expense
        )
        let account = try await resolveWriteAccount(from: data, repo: categoryRepo)

        guard let account = account else {
            return RouteResult(text: "请先设置默认账户")
        }

        var isUnmatched = false
        if category == nil {
            isUnmatched = true
            category = categoryRepo.ensurePendingCategory(type: .expense)
        }

        guard let category else {
            return RouteResult(text: "分类信息异常，请重试")
        }

        let startDateStr = data["installmentFirstDueDate"] ?? data["transactionDate"] ?? ""
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let startDate = dateFormatter.date(from: startDateStr) ?? Date()

        let transactions = try await categoryRepo.addInstallmentTransactions(
            totalAmount: amount,
            feePerPeriod: feePerPeriod,
            periods: periods,
            type: .expense,
            category: category,
            account: account,
            startDate: startDate,
            note: note
        )

        if isUnmatched, let candidate = categoryCandidate {
            if let firstTx = transactions.first {
                CategoryLearnedMapping.recordTransactionCandidate(
                    transactionId: firstTx.id,
                    candidate: candidate,
                    type: .expense
                )
            }
        }

        let groupId = transactions.first?.installmentGroupId
        if let first = transactions.first {
            HoloMotionFeedbackCenter.shared.saved(first.id, domain: .finance)
        }

        logger.info("分期支出已记录：¥\(amount) × \(periods) 期，groupId=\(groupId?.uuidString ?? "nil")")

        let matchedNames = try await resolvedCategoryDisplayNames(
            for: isUnmatched ? nil : transactions.first?.category,
            type: .expense
        )

        return RouteResult(
            text: "已记录分期支出：\(note ?? "分期购物")，总额 ¥\(amountStr)，分 \(periods) 期",
            transactionId: transactions.first?.id,
            linkedEntity: transactions.first.map { LinkedEntity(type: .transaction, id: $0.id) },
            categoryUnmatched: isUnmatched,
            matchedPrimaryCategory: matchedNames.primary,
            matchedSubCategory: matchedNames.sub
        )
    }
}

// MARK: - Goal 匹配结果

enum GoalMatchResult {
    case single(Goal)
    case ambiguous([Goal])
    case none
}

// MARK: - 待确认任务生效值（确认卡编辑与执行路由的单一真源）

/// 确认卡（TaskChatCard）编辑弹层的初始值、卡片行的当前显示、执行路由（handleCreateTask）
/// 的最终落库三处共用同一套「生效值」计算，保证口径一致。
/// 用户在确认卡上的编辑通过 renderData 的 userX 专用键传递，优先级高于 AI 识别值。
nonisolated enum TaskPendingDefaults {

    // MARK: renderData 用户覆盖键

    /// 用户改过截止时间："yyyy-MM-dd HH:mm"（带时刻）或 "yyyy-MM-dd"（全天）
    static let userDueDateKey = "userDueDate"
    /// 用户改过提醒：[TaskReminder] JSON 编码；空数组 = 显式清空（不再回落默认 15 分钟）
    static let userRemindersKey = "userReminders"
    /// 用户选过清单：清单名；空串 = 收件箱（显式不归清单，AI 的 listName 同时失效）
    static let userListNameKey = "userListName"
    /// 用户改过子条目：换行分隔（单项合法；AI 通道 subtasks 沿用「≥2 项才算清单」约定）
    static let userSubtasksKey = "userSubtasks"

    // MARK: - 强提醒指令识别与标题清洗

    /// 判断原话是否明确请求开启强提醒（排除否定表达）。
    static func requestsStrongReminder(in text: String?) -> Bool {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let negations = [
            "不要强提醒", "不用强提醒", "别强提醒", "关闭强提醒", "关掉强提醒",
            "取消强提醒", "不需要强提醒", "别用强提醒", "不用闹钟", "不要闹钟"
        ]
        if negations.contains(where: { raw.contains($0) }) {
            return false
        }
        // 「抢提醒」= 输入法把 qiang 选成「抢」的同音误写，与「强提醒」同义（2026-12-22）
        let positives = ["强提醒", "抢提醒", "闹钟提醒", "响铃提醒", "全屏提醒", "设个闹钟", "定个闹钟"]
        return positives.contains(where: { raw.contains($0) })
    }

    /// 判断原话是否表达了「这件事很重要」——没点名强提醒，但值得在卡片上追问一句要不要开
    /// （2026-12-22 东林口径：识别到重要信号应主动咨询，而不是只能手动开）。
    /// 只认明确的词；「别忘了 / 记得」太日常，不触发。
    static func suggestsStrongReminder(in text: String?) -> Bool {
        guard var raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        for negated in ["不重要", "不是很重要", "不算重要", "没那么重要", "不怎么重要"] {
            raw = raw.replacingOccurrences(of: negated, with: "")
        }
        if requestsStrongReminder(in: raw) { return false }
        let markers = ["重要", "关键", "千万别忘", "一定别忘", "千万记得", "务必", "必须", "千万", "不能忘", "一定要"]
        return markers.contains(where: { raw.contains($0) })
    }

    /// 剥离标题首尾残留的「强提醒 / 闹钟提醒 / 响铃提醒 / 全屏提醒」修饰短语；
    /// 若剥离后为空串则回退保留原标题（去首尾空白）。
    static func stripStrongReminderDirective(from title: String) -> String {
        let original = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return original }
        var cleaned = original
        let wrapSeparators = #"[\s,，:：、\-—–（）()\[\]【】]*"#
        let directiveGroup = #"(?:强提醒|抢提醒|闹钟提醒|响铃提醒|全屏提醒)"#
        let leadingPattern = #"^\#(wrapSeparators)\#(directiveGroup)\#(wrapSeparators)"#
        let trailingPattern = #"\#(wrapSeparators)\#(directiveGroup)\#(wrapSeparators)$"#
        if let regex = try? NSRegularExpression(pattern: leadingPattern) {
            cleaned = regex.stringByReplacingMatches(
                in: cleaned,
                range: NSRange(cleaned.startIndex..., in: cleaned),
                withTemplate: ""
            )
        }
        if let regex = try? NSRegularExpression(pattern: trailingPattern) {
            cleaned = regex.stringByReplacingMatches(
                in: cleaned,
                range: NSRange(cleaned.startIndex..., in: cleaned),
                withTemplate: ""
            )
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " ,，:：、-—–"))
        return cleaned.isEmpty ? original : cleaned
    }

    // MARK: - 时段词未来下限

    /// 时段词未来下限（2026-10-19）：用户没报具体钟点、只说「今晚/晚上」这类时段词时，
    /// AI 按固定映射（晚上=20:00）给出的时刻可能已过去或近在眼前，提醒失效。
    /// 在解析结果进入系统的这一刻把顺延值（至少 now+1h）冻结进 extractedData：
    /// 确认卡、编辑弹层、落库读到同一个字符串，回看历史卡片也不会漂移。
    /// 豁免：用户原话报了钟点（含已过去）尊重原值，确认卡上可改；
    /// 记账类的过去日期合法，只处理任务类意图。
    static func applyingFutureFloor(
        to batch: AIParseBatch,
        originalInput: String,
        now: Date = Date()
    ) -> AIParseBatch {
        let hasExplicitClock = NLDateParser.hasExplicitClock(originalInput)
        let floor = now.addingTimeInterval(3600)
        let wantsStrongInInput = requestsStrongReminder(in: originalInput)
        let items = batch.items.map { item -> AIParseItem in
            guard item.intent == .createTask || item.intent == .updateTask,
                  var data = item.extractedData else { return item }

            // 先对「凌晨/午夜/半夜 12 点」与「今天凌晨」做确定性规范化（无论是否有显式钟点都执行）
            for key in ["dueDate", "reminderDate"] {
                if let rolled = rolloverEarlyMorningString(data[key], originalInput: originalInput, now: now) {
                    data[key] = rolled
                }
            }
            if let multi = data["reminderDates"] {
                data["reminderDates"] = multi.components(separatedBy: ",")
                    .map {
                        rolloverEarlyMorningString($0, originalInput: originalInput, now: now)
                            ?? $0.trimmingCharacters(in: .whitespaces)
                    }
                    .joined(separator: ",")
            }

            if item.intent == .createTask,
               data["strongReminderEnabled"] == nil,
               wantsStrongInInput {
                data["strongReminderEnabled"] = "true"
                if let currentTitle = data["title"] {
                    data["title"] = stripStrongReminderDirective(from: currentTitle)
                }
            }

            if !hasExplicitClock {
                for key in ["dueDate", "reminderDate"] {
                    if let floored = futureFlooredString(data[key], floor: floor) {
                        data[key] = floored
                    }
                }
                if let multi = data["reminderDates"] {
                    data["reminderDates"] = multi.components(separatedBy: ",")
                        .map { futureFlooredString($0, floor: floor) ?? $0.trimmingCharacters(in: .whitespaces) }
                        .joined(separator: ",")
                }
                // 模型漏填时间、但原话带时段词（「提醒我今晚买猫砂」只回了标题）：
                // 在这里解析并冻结顺延值——否则路由/卡片各自从原话兜底解析出过期时刻且冻结不住
                if data["dueDate"] == nil && data["reminderDate"] == nil && data["reminderDates"] == nil,
                   NLDateParser.containsTimeComponent(originalInput),
                   let parsed = NLDateParser.parse(originalInput, referenceDate: now) {
                    let rolled = NLDateParser.adjustEarlyMorningFutureRollover(
                        date: parsed,
                        originalInput: originalInput,
                        referenceDate: now
                    )
                    data["dueDate"] = DateFormatter.holoUserDueDateTime.string(from: max(rolled, floor))
                }
            }
            return AIParseItem(
                id: item.id,
                intent: item.intent,
                confidence: item.confidence,
                extractedData: data,
                responseText: item.responseText,
                routeSource: item.routeSource,
                routeReasonCode: item.routeReasonCode
            )
        }
        return AIParseBatch(
            mode: batch.mode,
            items: items,
            needsClarification: batch.needsClarification,
            clarificationQuestion: batch.clarificationQuestion,
            fallbackResponseText: batch.fallbackResponseText
        )
    }

    private static func rolloverEarlyMorningString(_ raw: String?, originalInput: String, now: Date) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              NLDateParser.containsTimeComponent(trimmed),
              let date = NLDateParser.parse(trimmed, referenceDate: now) else { return nil }
        let rolled = NLDateParser.adjustEarlyMorningFutureRollover(
            date: date,
            originalInput: originalInput,
            referenceDate: now
        )
        guard rolled != date else { return nil }
        return DateFormatter.holoUserDueDateTime.string(from: rolled)
    }

    /// 单个时间字符串的未来下限：带时刻且早于 floor 时改写为 floor（yyyy-MM-dd HH:mm）；
    /// 其余（无时刻/在未来/解析失败）返回 nil 不动
    private static func futureFlooredString(_ raw: String?, floor: Date) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              NLDateParser.containsTimeComponent(trimmed),
              let date = NLDateParser.parse(trimmed),
              date < floor else { return nil }
        return DateFormatter.holoUserDueDateTime.string(from: floor)
    }

    // MARK: 编解码

    static func encodeReminders(_ reminders: [TaskReminder]) -> String? {
        guard let data = try? JSONEncoder().encode(reminders) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeReminders(_ raw: String?) -> [TaskReminder]? {
        guard let raw, let data = raw.data(using: .utf8),
              let reminders = try? JSONDecoder().decode([TaskReminder].self, from: data) else {
            return nil
        }
        return reminders
    }

    static func parseUserDueDate(_ raw: String?) -> (date: Date, hasTime: Bool)? {
        guard let raw, !raw.isEmpty else { return nil }
        if let date = DateFormatter.holoUserDueDateTime.date(from: raw) { return (date, true) }
        if let date = DateFormatter.holoUserDueDateDay.date(from: raw) { return (date, false) }
        return nil
    }

    static func formatUserDueDate(_ date: Date, hasTime: Bool) -> String {
        (hasTime ? DateFormatter.holoUserDueDateTime : DateFormatter.holoUserDueDateDay).string(from: date)
    }

    // MARK: 生效值计算

    /// 截止时间生效值：用户覆盖 > AI 值（含原话兜底合并，历史行为不变）
    static func effectiveDueDate(data: [String: String], originalInput: String?) -> (dueDate: Date?, hasTime: Bool) {
        if let user = parseUserDueDate(data[userDueDateKey]) {
            return (user.date, user.hasTime)
        }
        return resolveDueDate(dueDateText: data["dueDate"] ?? data["reminderDate"], originalInput: originalInput)
    }

    /// 更新任务的截止时间解析：只有上游明确传了 `dueDate` 时才修改截止时间。
    /// 仅改提醒/优先级/象限/标题时，`originalInput` 中的日期多为定位目标任务的定语（如「明天的周会提醒提前半小时」），
    /// 绝不从原话兜底覆盖原任务的截止日与具体时刻。
    static func resolveUpdateDueDate(data: [String: String], originalInput: String?) -> (dueDate: Date?, hasTime: Bool) {
        let explicitDue = data["dueDate"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let explicitDue, !explicitDue.isEmpty else {
            return (nil, false)
        }
        return resolveDueDate(dueDateText: explicitDue, originalInput: originalInput)
    }

    /// AI 通道的截止时间解析：LLM 值直接采用；缺时间时用原话兜底合并
    static func resolveDueDate(dueDateText: String?, originalInput: String?) -> (dueDate: Date?, hasTime: Bool) {
        let llmDate = dueDateText.flatMap { NLDateParser.parse($0) }
        let llmHasTime = dueDateText.map { NLDateParser.containsTimeComponent($0) } ?? false

        if let date = llmDate, llmHasTime {
            return (date, true)
        }

        guard let original = originalInput?.trimmingCharacters(in: .whitespacesAndNewlines),
              !original.isEmpty,
              let originalDate = NLDateParser.parse(original) else {
            return (llmDate, llmHasTime)
        }

        let originalHasTime = NLDateParser.containsTimeComponent(original)
        if llmDate != nil && !llmHasTime {
            if originalHasTime {
                return (mergeDate(llmDate!, withTimeFrom: originalDate), true)
            }
            return (llmDate, false)
        }
        return (originalDate, originalHasTime)
    }

    /// 将 date 的时间部分替换为 source 的时分
    static func mergeDate(_ date: Date, withTimeFrom source: Date) -> Date {
        let calendar = Calendar.current
        var merged = calendar.dateComponents([.year, .month, .day], from: date)
        let timeComps = calendar.dateComponents([.hour, .minute], from: source)
        merged.hour = timeComps.hour
        merged.minute = timeComps.minute
        return calendar.date(from: merged) ?? date
    }

    /// 提醒生效值：用户改过（空 = 显式清空）> AI 绝对提醒 > 有截止时刻默认提前 15 分钟 > 无
    static func effectiveReminders(data: [String: String], dueDate: Date?, hasTime: Bool) -> Set<TaskReminder>? {
        if data[userRemindersKey] != nil {
            let edited = decodeReminders(data[userRemindersKey]) ?? []
            return edited.isEmpty ? nil : Set(edited)
        }
        let aiReminders = ReminderSlotParser.parse(from: data)
            .compactMap { NLDateParser.parse($0) }
            .map { TaskReminder(triggerDate: $0) }
        if !aiReminders.isEmpty {
            return Set(aiReminders)
        }
        return (hasTime && dueDate != nil) ? [TaskReminder(offsetMinutes: 15)] : nil
    }

    /// 子条目生效值：用户编辑保留单项；AI 通道沿用「≥2 项才算清单」
    static func effectiveSubtasks(data: [String: String]) -> [String] {
        if let raw = data[userSubtasksKey] {
            return raw.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        return SubtaskParser.parse(data["subtasks"])
    }

    /// 清单名生效值：用户选择（空串哨兵归一为 nil = 收件箱）> AI listName；nil = 未指定归默认
    static func effectiveListName(data: [String: String]) -> String? {
        if let user = data[userListNameKey] {
            let trimmed = user.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let ai = data["listName"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ai.isEmpty ? nil : ai
    }

    /// 卡片显示用：截止时间中文摘要（NLDateParser 与用户覆盖的 ISO 格式都认；解析不了的原文透传）
    static func displayDueDate(_ raw: String?, originalInput: String? = nil) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if let date = NLDateParser.parse(raw) ?? parseUserDueDate(raw)?.date {
            let hasTime = NLDateParser.containsTimeComponent(raw) || parseUserDueDate(raw)?.hasTime == true
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.setLocalizedDateFormatFromTemplate(hasTime ? "MMMdHHmm" : "MMMd")
            return formatter.string(from: date)
        }
        return raw
    }

    /// 绝对提醒（全天/无截止时刻场景）的默认触发时刻：
    /// 锚定任务日 09:00——「明天的任务」配「现在+1h」的提醒会响在任务日之前，属无效提醒；
    /// 当日 9 点已过给最近整点；任务无日期才退回 now+1h。
    /// 纯函数注入 now，单测锁定，杜绝别处再写「取现在」。
    static func defaultAbsoluteTrigger(
        anchorDate: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        guard let anchorDate else { return now.addingTimeInterval(3600) }
        let day = calendar.dateComponents([.year, .month, .day], from: anchorDate)
        if let nine = calendar.date(from: DateComponents(
            year: day.year, month: day.month, day: day.day, hour: 9
        )), nine > now {
            return nine
        }
        let nextHour = calendar.date(byAdding: .hour, value: 1, to: now) ?? now.addingTimeInterval(3600)
        return calendar.date(from: calendar.dateComponents([.year, .month, .day, .hour], from: nextHour)) ?? nextHour
    }

    /// 锚定预设档的真实时刻：任务日 ±dayOffset 天的 hour:minute。
    /// 确认卡/详情页提醒弹层的「当天 09:00 / 当天 18:00 / 前一天 20:00」chips 共用。
    static func anchoredPresetDate(
        anchorDate: Date,
        dayOffset: Int,
        hour: Int,
        minute: Int = 0,
        calendar: Calendar = .current
    ) -> Date? {
        let day = calendar.date(byAdding: .day, value: dayOffset, to: calendar.startOfDay(for: anchorDate))
        return day.flatMap { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: $0) }
    }
}

nonisolated extension DateFormatter {
    /// 用户覆盖截止时间的固定格式（en_US_POSIX 保证不随设备区域变）
    static var holoUserDueDateTime: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }

    static var holoUserDueDateDay: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }
}
