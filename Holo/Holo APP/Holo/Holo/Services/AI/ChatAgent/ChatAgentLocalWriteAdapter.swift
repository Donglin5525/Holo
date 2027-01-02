//
//  ChatAgentLocalWriteAdapter.swift
//  Holo
//
//  Holo 1.2.3+ 原生 Tool Calling 写操作本地适配器（iOS + Mac 共享核心）。
//  严格执行「三档风险门控」：
//  - 绿灯（明确单条记录/修改/打卡/开关/专注控制）：直接落库并返回精准回执（支持撤销与原样展示）。
//  - 黄灯（批量修改 / 目标有歧义）：不静默盲改，返回 awaiting_user_confirmation + 候选清单。
//  - 红灯（任何删除/彻底遗忘操作）：首次调用绝对禁止静默删库，强制拦截返回 awaiting_user_confirmation（risk_tier: "red"）；
//    仅当用户明确二次确认（confirmed == true）后才执行可恢复软删/遗忘。
//
//  分域扩展：
//  - 本文件：统一路由、任务与日程（manage_tasks）、共享日期/数值/落库辅助
//  - ChatAgentLocalWriteAdapter+Finance.swift：财务全模块（manage_finance）
//  - ChatAgentLocalWriteAdapter+LifeRecords.swift：习惯/目标/想法/纪念日（manage_life_records）
//  - ChatAgentLocalWriteAdapter+FocusAndContext.swift：专注/长期记忆治理/事情（manage_focus_and_context）
//

import Foundation
import CoreData
import UserNotifications

enum ChatAgentLocalWriteAdapter {

    @Sendable
    static func handle(
        toolName: ChatAgentToolName,
        args: [String: Any],
        toolCall: ChatAgentToolCall
    ) async -> ChatAgentToolExecutionOutput {
        await handle(toolName: toolName, args: args, toolCall: toolCall, originalInput: nil)
    }

    @Sendable
    static func handle(
        toolName: ChatAgentToolName,
        args: [String: Any],
        toolCall: ChatAgentToolCall,
        originalInput: String?
    ) async -> ChatAgentToolExecutionOutput {
        let output: ChatAgentToolExecutionOutput
        switch toolName {
        case .manageTasks:
            output = await handleManageTasks(args: args, originalInput: originalInput)
        case .manageFinance:
            output = await handleManageFinance(args: args, originalInput: originalInput)
        case .manageLifeRecords:
            output = await handleManageLifeRecords(args: args, originalInput: originalInput)
        case .manageFocusAndContext:
            output = await handleManageFocusAndContext(args: args)
        case .queryLifeData, .launchDeepAnalysis:
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON(["status": "error", "message": "非写操作工具"])
            )
        }
        return await attachInferenceIfApplicable(
            toolName: toolName,
            args: args,
            originalInput: originalInput,
            output: output
        )
    }

    // MARK: - 思考胶囊隐性推断依据装配（B 方案：靛灰引文笺）

    @MainActor
    static func attachInferenceIfApplicable(
        toolName: ChatAgentToolName,
        args: [String: Any],
        originalInput: String?,
        output: ChatAgentToolExecutionOutput
    ) -> ChatAgentToolExecutionOutput {
        guard !output.isError, (output.didApplyWrite || output.writtenAction != nil) else {
            return output
        }

        let action = ((args["action"] as? String) ?? "").lowercased()
        let linkedType = output.writtenAction?.linkedEntityType
        let linkedId = output.writtenAction?.linkedEntityId

        // 1. 本地确定性依据检测（分类学习规则 / 隐性习惯打卡），100% 实据不依赖云端
        let localInference = detectLocalInference(
            toolName: toolName,
            action: action,
            args: args,
            originalInput: originalInput,
            output: output,
            linkedType: linkedType,
            linkedId: linkedId
        )

        // 2. 云端模型显性回传的推断字段（基于个人档案/长期记忆/隐性语境）
        // 若本次是本地分类学习规则覆盖了模型传入的科目，以实际生效的本地规则作为胶囊主依据，
        // 避免出现「模型原本推的是 A，胶囊右边却写归入 B」的左右互搏。
        if let localInference,
           localInference.sourceKind == .learnedCategory,
           didLocalRuleOverrideModelCategory(args: args, output: output) {
            return output.withInference(localInference)
        }

        if let modelInference = extractModelInference(
            args: args,
            action: action,
            output: output,
            localSupplement: localInference,
            linkedType: linkedType,
            linkedId: linkedId
        ) {
            return output.withInference(modelInference)
        }

        if let localInference {
            return output.withInference(localInference)
        }
        return output
    }

    /// 判断本地分类学习规则是否覆盖了模型在工具参数里给出的目标科目
    private static func didLocalRuleOverrideModelCategory(
        args: [String: Any],
        output: ChatAgentToolExecutionOutput
    ) -> Bool {
        let rawModelCat = ((args["category"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawModelCat.isEmpty else { return false }
        let actualSub = (output.writtenAction?.renderData["subCategory"]
            ?? output.writtenAction?.renderData["category"]
            ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !actualSub.isEmpty else { return false }

        let modelTarget: String
        if let (_, sub) = splitCompositeCategoryPath(rawModelCat) {
            modelTarget = sub
        } else {
            modelTarget = rawModelCat
        }
        return modelTarget.lowercased() != actualSub.lowercased()
    }

    @MainActor
    private static func extractModelInference(
        args: [String: Any],
        action: String,
        output: ChatAgentToolExecutionOutput,
        localSupplement: ChatThinkingInference?,
        linkedType: String?,
        linkedId: String?
    ) -> ChatThinkingInference? {
        let rawHeadline = ((args["inference_headline"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawReason = ((args["inference_reason"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawHeadline.isEmpty || !rawReason.isEmpty else { return nil }

        let resultBadge: String? = {
            if let sub = output.writtenAction?.renderData["subCategory"], !sub.isEmpty {
                return String(localized: "归入\(sub)")
            }
            if let cat = output.writtenAction?.renderData["category"], !cat.isEmpty {
                return String(localized: "归入\(cat)")
            }
            if action == "check_in_habit" {
                return String(localized: "已自动打卡")
            }
            return localSupplement?.resultBadge
        }()

        let effectiveHeadline: String = {
            if rawHeadline.count >= 2 {
                return String(rawHeadline.prefix(24))
            }
            return String(rawReason.prefix(16))
        }()
        let effectiveReason: String = {
            if rawReason.count >= 4 {
                return String(rawReason.prefix(90))
            }
            if let badge = resultBadge, !badge.isEmpty {
                return "\(effectiveHeadline)，因此\(badge)。"
            }
            return effectiveHeadline
        }()
        guard effectiveHeadline.count >= 2, effectiveReason.count >= 4 else { return nil }

        return ChatThinkingInference(
            headline: effectiveHeadline,
            resultBadge: resultBadge,
            reason: effectiveReason,
            sourceKind: localSupplement?.sourceKind ?? .memory,
            sourceLabel: localSupplement?.sourceLabel,
            sourceSummary: localSupplement?.sourceSummary,
            targetEntityType: linkedType,
            targetEntityId: linkedId
        )
    }

    @MainActor
    private static func detectLocalInference(
        toolName: ChatAgentToolName,
        action: String,
        args: [String: Any],
        originalInput: String?,
        output: ChatAgentToolExecutionOutput,
        linkedType: String?,
        linkedId: String?
    ) -> ChatThinkingInference? {
        // 场景 A：财务记账命中本地「分类学习」规则
        if toolName == .manageFinance,
           (action == "record_expense" || action == "record_income") {
            let txType: TransactionType = (action == "record_income") ? .income : .expense
            let note = ((args["note"] as? String) ?? output.writtenAction?.renderData["note"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let categoryArg = ((args["category"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let actualPrimary = output.writtenAction?.renderData["primaryCategory"] ?? ""
            let actualSub = output.writtenAction?.renderData["subCategory"] ?? output.writtenAction?.renderData["category"] ?? ""

            for term in [note, categoryArg] where !term.isEmpty {
                if let learned = CategoryLearnedMapping.lookupDetailed(candidate: term, type: txType),
                   !learned.sub.isEmpty,
                   (actualSub.isEmpty || learned.sub == actualSub) {
                    let targetDisplay = learned.primary.isEmpty ? learned.sub : "\(learned.primary) · \(learned.sub)"
                    let matchedPattern = String(learned.matchedPattern.prefix(12))
                    let isPatternRule = learned.strength != .exactMapping
                    let sourceSummary = isPatternRule
                        ? String(localized: "命中规则「\(matchedPattern)」→ \(targetDisplay)")
                        : "「\(matchedPattern)」→ \(targetDisplay)"
                    let reason = isPatternRule
                        ? String(localized: "命中你的分类规则「\(matchedPattern)」，已自动将本次开销归入「\(targetDisplay)」。")
                        : String(localized: "你之前将「\(matchedPattern)」归入「\(targetDisplay)」，本次已自动沿用你的偏好。")
                    return ChatThinkingInference(
                        headline: String(localized: "按你的分类习惯"),
                        resultBadge: String(localized: "归入\(learned.sub)"),
                        reason: reason,
                        sourceKind: .learnedCategory,
                        sourceLabel: String(localized: "分类学习"),
                        sourceSummary: sourceSummary,
                        targetEntityType: linkedType ?? (linkedId != nil ? "transaction" : nil),
                        targetEntityId: linkedId
                    )
                }
            }
            // 检查是否命中活跃财务项目
            if let projectName = output.writtenAction?.renderData["financeProject"],
               !projectName.isEmpty,
               let input = originalInput,
               !input.localizedCaseInsensitiveContains(projectName) {
                return ChatThinkingInference(
                    headline: String(localized: "关联进行中项目"),
                    resultBadge: projectName,
                    reason: String(localized: "结合你进行中的财务项目「\(projectName)」，已将这笔支出自动归入该项目统计。"),
                    sourceKind: .activeProject,
                    sourceLabel: String(localized: "财务项目"),
                    sourceSummary: projectName,
                    targetEntityType: linkedType ?? (linkedId != nil ? "transaction" : nil),
                    targetEntityId: linkedId
                )
            }
            // 检查是否与近 180 天同分类历史账单共享核心实词（如「大福治病」与「给大福买乳铁蛋白」共享「大福」）
            if let txIdStr = linkedId,
               let txId = UUID(uuidString: txIdStr),
               let historyMatch = findSameCategoryHistoricalAnchor(
                   currentTransactionId: txId,
                   note: note,
                   originalInput: originalInput,
                   categoryName: actualSub
               ) {
                let catName = historyMatch.categoryName
                return ChatThinkingInference(
                    headline: String(localized: "延续「\(historyMatch.sharedTerm)」的\(catName)归类"),
                    resultBadge: String(localized: "归入\(catName)"),
                    reason: String(localized: "你之前在「\(catName)」下记过「\(historyMatch.matchedNote)」，已自动将本次开销归入「\(catName)」。"),
                    sourceKind: .memory,
                    sourceLabel: String(localized: "历史账单"),
                    sourceSummary: "「\(historyMatch.matchedNote)」→ \(catName)",
                    targetEntityType: linkedType ?? "transaction",
                    targetEntityId: txIdStr
                )
            }
            return nil
        }

        // 场景 B：习惯打卡时用户没直接说出习惯原名，隐性匹配到了活跃习惯
        if toolName == .manageLifeRecords, action == "check_in_habit" {
            let habitName = ((output.writtenAction?.renderData["habitName"])
                ?? (args["title"] as? String)
                ?? (args["target_keyword"] as? String)
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !habitName.isEmpty,
               let input = originalInput?.trimmingCharacters(in: .whitespacesAndNewlines),
               !input.isEmpty,
               !input.localizedCaseInsensitiveContains(habitName) {
                return ChatThinkingInference(
                    headline: String(localized: "对应习惯「\(habitName)」"),
                    resultBadge: String(localized: "已自动打卡"),
                    reason: String(localized: "结合你正在坚持的「\(habitName)」活跃习惯，已直接完成今日打卡，未重复新建待办。"),
                    sourceKind: .activeHabit,
                    sourceLabel: String(localized: "活跃习惯"),
                    sourceSummary: habitName,
                    targetEntityType: linkedType ?? (linkedId != nil ? "habit" : nil),
                    targetEntityId: linkedId
                )
            }
        }

        return nil
    }

    private struct HistoricalAnchorMatch {
        let sharedTerm: String
        let matchedNote: String
        let categoryName: String
    }

    private static let historicalAnchorStopwords: Set<String> = [
        "午饭", "午餐", "晚饭", "晚餐", "早饭", "早餐", "夜宵", "宵夜", "吃饭", "外卖",
        "咖啡", "奶茶", "水果", "超市", "买菜", "零食", "饮料", "聚餐", "请客", "火锅",
        "打车", "地铁", "公交", "停车", "加油", "高铁", "机票", "火车", "出行", "交通",
        "购物", "日用", "超市", "快递", "充值", "话费", "水电", "房租", "物业", "医疗",
        "医院", "药店", "理发", "电影", "酒店", "旅游", "红包", "转账", "支出", "消费",
        "今天", "昨天", "前天", "刚才", "一笔", "花了", "买了", "给买", "记录", "记账"
    ]

    @MainActor
    private static func findSameCategoryHistoricalAnchor(
        currentTransactionId: UUID,
        note: String,
        originalInput: String?,
        categoryName: String
    ) -> HistoricalAnchorMatch? {
        guard let currentTx = FinanceRepository.shared.findTransaction(by: currentTransactionId),
              let category = currentTx.category else {
            return nil
        }
        let resolvedCatName = category.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let pendingName = String(localized: "待分类")
        guard !resolvedCatName.isEmpty, resolvedCatName != pendingName else { return nil }

        let sourceText = [note, originalInput ?? ""]
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateTerms = extractDistinctiveTerms(from: sourceText, excludingCategory: resolvedCatName)
        guard !candidateTerms.isEmpty else { return nil }

        let since = Calendar.current.date(byAdding: .day, value: -180, to: Date()) ?? Date()
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "category == %@", category),
            NSPredicate(format: "deletedAt == nil"),
            NSPredicate(format: "id != %@", currentTransactionId as CVarArg),
            NSPredicate(format: "date >= %@", since as NSDate),
            NSPredicate(format: "note != nil AND note != ''")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.fetchLimit = 60

        guard let history = try? CoreDataStack.shared.viewContext.fetch(request), !history.isEmpty else {
            return nil
        }

        for term in candidateTerms {
            if let hit = history.first(where: { tx in
                guard let hNote = tx.note?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !hNote.isEmpty else { return false }
                return hNote.localizedCaseInsensitiveContains(term)
            }), let hitNote = hit.note?.trimmingCharacters(in: .whitespacesAndNewlines) {
                return HistoricalAnchorMatch(
                    sharedTerm: term,
                    matchedNote: String(hitNote.prefix(16)),
                    categoryName: resolvedCatName
                )
            }
        }
        return nil
    }

    private static func extractDistinctiveTerms(from text: String, excludingCategory: String) -> [String] {
        // 抽取连续中文片段，再做 2~3 字核心词切片（优先保留 2 字人名/宠物名如「大福」）
        let cleaned = text
            .replacingOccurrences(of: "给", with: " ")
            .replacingOccurrences(of: "买", with: " ")
            .replacingOccurrences(of: "花", with: " ")
            .replacingOccurrences(of: "了", with: " ")
            .replacingOccurrences(of: "的", with: " ")
            .replacingOccurrences(of: "块", with: " ")
            .replacingOccurrences(of: "元", with: " ")
            .replacingOccurrences(of: "一笔", with: " ")

        var terms: [String] = []
        var seen: Set<String> = []
        let segments = cleaned.components(separatedBy: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines).union(.decimalDigits))
        for seg in segments {
            let trimmed = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { continue }
            let chars = Array(trimmed)
            // 先尝试完整短词（2~4字）
            if chars.count <= 4 {
                let word = trimmed
                if isValidDistinctiveTerm(word, excludingCategory: excludingCategory), seen.insert(word).inserted {
                    terms.append(word)
                }
            }
            // 再切 2 字核心词（适配「大福乳铁蛋白」→「大福」等）
            if chars.count >= 3 {
                for i in 0...(chars.count - 2) {
                    let sub = String(chars[i..<(i + 2)])
                    if isValidDistinctiveTerm(sub, excludingCategory: excludingCategory), seen.insert(sub).inserted {
                        terms.append(sub)
                    }
                }
            }
        }
        return terms
    }

    private static func isValidDistinctiveTerm(_ term: String, excludingCategory: String) -> Bool {
        guard term.count >= 2 else { return false }
        if historicalAnchorStopwords.contains(term) { return false }
        if term == excludingCategory || excludingCategory.contains(term) || term.contains(excludingCategory) {
            return false
        }
        return true
    }

    // MARK: - 任务与日程（manage_tasks）

    /// 统一入口：模型带 target_task_id 调整日历镜像事件时先在日历支持里归位（删除整条闭环、更新归一参数），
    /// 其余走通用任务链路；跑完后再补日历事实（镜像事件是否真的改了 / 命中的是不是只读的日历事件）。
    @MainActor
    private static func handleManageTasks(args: [String: Any], originalInput: String? = nil) async -> ChatAgentToolExecutionOutput {
        let action = ((args["action"] as? String) ?? "").lowercased()
        TodoRepository.shared.setup()
        let targeted = await ChatAgentCalendarWriteSupport.resolveTargetedRequest(action: action, args: args)
        let effectiveArgs: [String: Any]
        let plan: ChatAgentCalendarWriteSupport.TargetedUpdatePlan?
        switch targeted {
        case .handled(let output):
            return output
        case .continueUpdate(let normalizedArgs, let normalizedPlan):
            effectiveArgs = normalizedArgs
            plan = normalizedPlan
        case .notTargeted:
            effectiveArgs = args
            plan = nil
        }
        let output = await handleManageTasksCore(args: effectiveArgs, originalInput: originalInput)
        return await ChatAgentCalendarWriteSupport.annotated(action: action, args: effectiveArgs, plan: plan, output: output)
    }

    @MainActor
    private static func handleManageTasksCore(args: [String: Any], originalInput: String? = nil) async -> ChatAgentToolExecutionOutput {
        let action = ((args["action"] as? String) ?? "").lowercased()
        TodoRepository.shared.setup()

        // 0. 购物小账补货提醒安全闭环（先建议、明确确认、查重、防静默改期、授权/排程失败真反馈）
        let reminderKind = ((args["reminder_kind"] as? String) ?? "").lowercased()
        let rawItemName = (args["item_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if reminderKind == "replenishment" || (rawItemName?.isEmpty == false) || action == "cancel_replenishment" {
            let referenceNow = (args["_reference_now_epoch"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? Date()
            return await handleReplenishmentReminderAction(action: action, args: args, now: referenceNow)
        }

        // 1. 红灯门控（删除）与黄灯门控（批量修改）：先查本地真实命中条目，绝不对不存在的任务弹确认！
        if action == "delete" || action == "batch_delete" || action == "batch_update" {
            let isRed = (action == "delete" || action == "batch_delete")
            let keyword = ((args["target_keyword"] as? String) ?? (args["title"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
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
                        "persisted": false,
                        "matched_count": 0,
                        "target": targetDesc,
                        "message": "本地未找到匹配\(targetDesc)的未完成任务，无需删除或修改。请如实告知用户未查到相关待办，并可询问是否换个关键词或时间范围查找。",
                    ])
                )
            }

            if action == "delete", matchedItems.count == 1,
               let entityId = matchedItems[0].entityID,
               let id = UUID(uuidString: entityId),
               let task = TodoRepository.shared.findTask(by: id) {
                let confirmed = (args["confirmed"] as? Bool) ?? false
                // 镜像到日历的任务：删任务会连带移除日历事件，确认卡与回执上都要说明
                let wasMirrored = ChatAgentCalendarWriteSupport.isMirrored(task)
                if !confirmed {
                    let danger = ChatAgentDangerConfirmPayload(
                        actionKind: .deleteTask,
                        kicker: "删除确认 · 任务",
                        itemTitle: task.title,
                        consequenceNote: ChatAgentCalendarWriteSupport.deletionConsequence(mirrored: wasMirrored),
                        entityId: task.id.uuidString
                    )
                    return ChatAgentToolExecutionOutput(
                        modelResultJSON: encodeJSON([
                            "status": "awaiting_user_confirmation",
                            "risk_tier": "red",
                            "action": "delete",
                            "persisted": false,
                            "card_rendered": true,
                            "message": "已在下方展示任务删除确认卡，请简短引导用户在卡片上确认或取消，切勿声称已删除。",
                        ]),
                        dangerConfirm: danger
                    )
                }
                if keyword?.isEmpty ?? true {
                    return needsClarification(action: "delete", message: "请明确说明要删除哪一条任务，再进行确认。")
                }
                let deletedTitle = task.title
                let deletedTaskID = task.id
                do {
                    try TodoRepository.shared.deleteTask(task)
                    let calendarSuffix = wasMirrored
                        ? await ChatAgentCalendarWriteSupport.deletedEventSuffix(taskID: deletedTaskID)
                        : ""
                    return applied(
                        action: "delete",
                        summary: "已删除任务「\(deletedTitle)」（30 天内可在回收站恢复）" + calendarSuffix
                    )
                } catch {
                    return errorOutput(action: "delete", message: error.localizedDescription)
                }
            }

            let sampleTitles = matchedItems.prefix(8).map(\.title)
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": isRed ? "red" : "yellow",
                    "action": action,
                    "persisted": false,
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

        // 2. 新增扩展任务动作（延期 / 取消完成 / 归档 / 取消归档 / 子任务勾选 / 子任务等待 / 清单管理）
        switch action {
        case "uncomplete":
            return handleUncompleteTask(args: args)
        case "postpone":
            return handlePostponeTask(args: args)
        case "archive":
            return handleArchiveTask(args: args, archive: true)
        case "unarchive":
            return handleArchiveTask(args: args, archive: false)
        case "complete_item":
            return handleCompleteSubtask(args: args)
        case "wait_item":
            return handleWaitSubtask(args: args)
        case "manage_list":
            return handleManageTaskList(args: args)
        default:
            break
        }

        // 3. 绿灯核心动作：单条新建 / 更新 / 完成 / 清单增删条目 → 复用 IntentRouter + 补齐进阶属性（强提醒/多提醒/时间块/标签/移动清单）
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

        var effectiveArgs = args
        if action == "create",
           effectiveArgs["strong_reminder"] == nil,
           TaskPendingDefaults.requestsStrongReminder(in: originalInput) {
            effectiveArgs["strong_reminder"] = true
        }
        let wantsStrong = (effectiveArgs["strong_reminder"] as? Bool) == true

        var fields = buildManageTasksFields(action: action, args: effectiveArgs)
        if action == "create" {
            fields = sanitizeTaskCreateFields(
                fields,
                originalInput: originalInput,
                strongReminderRequested: wantsStrong
            )
        }

        // modify_items 需提前解析目标任务 ID（IntentRouter.handleModifyTaskItems 强依赖 taskId）
        if action == "modify_items", fields["taskId"] == nil {
            let kw = (fields["taskKeyword"] ?? fields["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !kw.isEmpty else {
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON(["status": "needs_clarification", "action": action, "message": "请告诉我要修改哪个清单或任务的条目。"])
                )
            }
            switch matchSingleTask(keyword: kw, includeCompleted: false, includeArchived: false) {
            case .notFound:
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON(["status": "not_found", "action": action, "message": "未找到匹配「\(kw)」的未完成任务或清单。"])
                )
            case .ambiguous(let titles):
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON([
                        "status": "needs_clarification",
                        "action": action,
                        "matched_titles": titles,
                        "message": "找到多个匹配的任务：\(titles.joined(separator: "、"))，请向用户确认要修改哪一个。",
                    ])
                )
            case .matched(let task):
                fields["taskId"] = task.id.uuidString
                fields["targetTaskTitle"] = task.title
            }
        }

        let baseOutput = await routeThroughIntentRouter(
            intent: intent,
            fields: fields,
            action: action,
            originalInput: originalInput
        )

        // 若新建或更新任务成功，按需应用进阶属性：计划时间段、多条/绝对提醒、移动清单、标签、强提醒（AlarmKit）
        if (action == "create" || action == "update"),
           let taskIdStr = baseOutput.writtenAction?.linkedEntityId,
           let taskId = UUID(uuidString: taskIdStr),
           let task = TodoRepository.shared.findTask(by: taskId) {
            var extras = await applyTaskAdvancedAttributes(task: task, action: action, args: effectiveArgs)
            // 原话表达了「很重要」但没点名强提醒：卡片上追问一句要不要开
            if action == "create", !wantsStrong,
               TaskPendingDefaults.suggestsStrongReminder(in: originalInput),
               StrongReminderScheduler.isPlatformSupported {
                extras.cardRenderPatch["strongReminderSuggested"] = "true"
            }
            if !extras.notes.isEmpty || !extras.cardRenderPatch.isEmpty {
                let mergedSummary = (baseOutput.writtenAction?.summaryText ?? "") + (extras.notes.isEmpty ? "" : "（" + extras.notes.joined(separator: "，") + "）")
                var resultDict: [String: Any] = [
                    "status": "applied",
                    "risk_tier": "green",
                    "action": action,
                    "persisted": true,
                    "card_rendered": baseOutput.writtenAction != nil,
                    "summary": mergedSummary,
                ]
                for (k, v) in extras.metadata { resultDict[k] = v }

                let patchedWritten: ChatAgentWrittenAction?
                if let existing = baseOutput.writtenAction {
                    var nextRender = existing.renderData
                    for (k, v) in extras.cardRenderPatch { nextRender[k] = v }
                    patchedWritten = ChatAgentWrittenAction(
                        intentRawValue: existing.intentRawValue,
                        summaryText: mergedSummary,
                        renderData: nextRender,
                        linkedEntityType: existing.linkedEntityType,
                        linkedEntityId: existing.linkedEntityId
                    )
                } else {
                    patchedWritten = nil
                }

                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON(resultDict),
                    paperCard: baseOutput.paperCard,
                    writtenAction: patchedWritten,
                    didApplyWrite: baseOutput.didApplyWrite
                )
            }
        }

        return baseOutput
    }

    /// 为已落库的任务打开强提醒并排闹钟：没设提醒时按截止时刻（无截止则一小时后）补一条默认提醒，
    /// 首次使用时顺带发起系统闹钟授权；排期成功后撤掉普通推送避免重复响。
    @MainActor
    static func enableStrongReminder(for task: TodoTask) async -> Bool {
        if task.remindersArray.isEmpty {
            let fallback: TaskReminder
            if task.dueDate != nil {
                fallback = TaskReminder(offsetMinutes: 0)
            } else {
                fallback = TaskReminder(triggerDate: Date().addingTimeInterval(3600))
            }
            try? TodoRepository.shared.updateTask(task, reminders: [fallback])
        }
        StrongReminderScheduler.shared.refreshAuthorizationStatus()
        if StrongReminderScheduler.shared.authorizationStatus == .notDetermined {
            await StrongReminderScheduler.shared.requestAuthorization()
        }
        StrongReminderStore.shared.setTaskEnabled(task.id, enabled: true)
        let scheduled = await StrongReminderScheduler.shared.scheduleTaskAlarms(
            taskID: task.id,
            title: task.title,
            dueDate: task.dueDate,
            reminders: task.remindersArray
        )
        if scheduled {
            await TodoNotificationService.shared.cancelLocalNotificationsOnly(taskIDs: [task.id])
        }
        return scheduled
    }

    /// 对新建或更新后的任务补充应用：计划时间段、多条/自定义提醒、移动清单、标签、强提醒
    @MainActor
    private static func applyTaskAdvancedAttributes(
        task: TodoTask,
        action: String,
        args: [String: Any]
    ) async -> (notes: [String], metadata: [String: Any], cardRenderPatch: [String: String]) {
        let todoRepo = TodoRepository.shared
        var notes: [String] = []
        var metadata: [String: Any] = [:]
        var cardRenderPatch: [String: String] = [:]

        // 1. 计划时间段（planned_start + planned_end）
        if let startRaw = args["planned_start"] as? String,
           let endRaw = args["planned_end"] as? String,
           let startDate = parseDateTimeString(startRaw),
           let endDate = parseDateTimeString(endRaw),
           endDate > startDate {
            do {
                try todoRepo.updateTask(task, plannedTime: .set(start: startDate, end: endDate))
                let tf = DateFormatter()
                tf.locale = Locale(identifier: "zh_CN")
                tf.dateFormat = "HH:mm"
                let rangeText = "\(tf.string(from: startDate))–\(tf.string(from: endDate))"
                notes.append("已设置计划时间段 \(rangeText)")
                metadata["planned_time_set"] = true
                cardRenderPatch["plannedTimeRangeText"] = rangeText
            } catch {
                notes.append("计划时间段设置失败：\(error.localizedDescription)")
            }
        }

        // 2. 更新时移动清单（create 已由 IntentRouter 处理 listName）
        if action == "update",
           let listName = (args["list_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !listName.isEmpty {
            if let outcome = try? todoRepo.matchOrCreateList(named: listName) {
                try? todoRepo.updateTask(task, list: .set(outcome.list))
                notes.append("已移至清单「\(outcome.list.name)」")
                metadata["list_name"] = outcome.list.name
            }
        }

        // 3. 多条相对提醒 & 自定义绝对提醒时刻
        let offsets = parseIntArray(args["reminder_offsets_minutes"])
        let absTimes = (args["reminder_times"] as? [String] ?? []).compactMap { parseDateTimeString($0) }
        if !offsets.isEmpty || !absTimes.isEmpty {
            var reminderSet = Set<TaskReminder>()
            for m in offsets where m >= 0 {
                reminderSet.insert(TaskReminder(offsetMinutes: m))
            }
            for dt in absTimes {
                reminderSet.insert(TaskReminder(triggerDate: dt))
            }
            if !reminderSet.isEmpty {
                try? todoRepo.updateTask(task, reminders: reminderSet)
                let labels = reminderSet.map(\.displayTitle).sorted()
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                let notifAuthorized: Bool = {
                    #if os(iOS)
                    return settings.authorizationStatus == .authorized
                        || settings.authorizationStatus == .provisional
                        || settings.authorizationStatus == .ephemeral
                    #else
                    return settings.authorizationStatus == .authorized
                        || settings.authorizationStatus == .provisional
                    #endif
                }()
                metadata["reminders_count"] = reminderSet.count
                metadata["notification_authorized"] = notifAuthorized
                if notifAuthorized {
                    notes.append("已设置 \(reminderSet.count) 条提醒")
                } else {
                    notes.append("已保存 \(reminderSet.count) 条提醒设置，但系统通知权限未开启，请前往系统设置开启通知后生效")
                }
                cardRenderPatch["extraRemindersSummary"] = "提醒：" + labels.prefix(2).joined(separator: "、")
            }
        }

        // 4. 任务标签
        if let rawTags = args["tags"] as? [String] {
            let cleaned = rawTags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !cleaned.isEmpty, let ctx = task.managedObjectContext {
                attachTaskTags(cleaned, to: task, in: ctx)
                notes.append("已添加标签：\(cleaned.joined(separator: "、"))")
                metadata["tags"] = cleaned
            }
        }

        // 5. 强提醒（AlarmKit，iOS 26+）
        if let strong = args["strong_reminder"] as? Bool {
            if strong {
                if !StrongReminderScheduler.isPlatformSupported {
                    notes.append("强提醒仅支持 iOS 26 及以上系统")
                    metadata["strong_reminder_supported"] = false
                } else {
                    let scheduled = await enableStrongReminder(for: task)
                    metadata["strong_reminder_enabled"] = true
                    metadata["strong_reminder_scheduled"] = scheduled
                    cardRenderPatch["strongReminderEnabled"] = "true"
                    if scheduled {
                        notes.append("已开启强提醒")
                    } else if !StrongReminderScheduler.shared.isAuthorized {
                        notes.append("已开启强提醒开关，需在系统设置中授权闹钟权限后生效")
                        cardRenderPatch["strongReminderPermissionNeeded"] = "true"
                    } else {
                        notes.append("已开启强提醒开关（请确保提醒时间在未来）")
                    }
                }
            } else {
                StrongReminderScheduler.shared.disableTaskStrongReminder(taskID: task.id)
                metadata["strong_reminder_enabled"] = false
                cardRenderPatch["strongReminderEnabled"] = "false"
                notes.append("已关闭强提醒")
            }
        }

        return (notes, metadata, cardRenderPatch)
    }

    @MainActor
    private static func attachTaskTags(_ names: [String], to task: TodoTask, in context: NSManagedObjectContext) {
        let req: NSFetchRequest<TodoTag> = NSFetchRequest(entityName: "TodoTag")
        let existing = (try? context.fetch(req)) ?? []
        var byLower: [String: TodoTag] = [:]
        for tag in existing {
            byLower[tag.name.lowercased()] = tag
        }
        for name in names {
            let key = name.lowercased()
            let tag: TodoTag
            if let found = byLower[key] {
                tag = found
            } else {
                let created = TodoTag.create(in: context, name: name, color: "#6B7280")
                byLower[key] = created
                tag = created
            }
            task.addToTags(tag)
        }
        try? context.save()
    }

    // MARK: - 任务扩展动作（撤销完成 / 延期 / 归档 / 子任务勾选与等待 / 清单管理）

    @MainActor
    private static func handleUncompleteTask(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "uncomplete", message: "请告诉我要取消完成哪个任务。")
        }
        switch matchSingleTask(keyword: kw, includeCompleted: true, includeArchived: false, completedOnly: true) {
        case .notFound:
            return notFound(action: "uncomplete", message: "未找到匹配「\(kw)」的已完成任务。")
        case .ambiguous(let titles):
            return needsClarification(action: "uncomplete", message: "找到多个已完成任务：\(titles.joined(separator: "、"))，请确认要恢复哪一个。", matchedTitles: titles)
        case .matched(let task):
            do {
                try TodoRepository.shared.uncompleteTask(task)
                return applied(action: "uncomplete", summary: "已将「\(task.title)」恢复为未完成")
            } catch {
                return errorOutput(action: "uncomplete", message: error.localizedDescription)
            }
        }
    }

    @MainActor
    private static func handlePostponeTask(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "postpone", message: "请告诉我要延期哪个任务。")
        }
        switch matchSingleTask(keyword: kw, includeCompleted: false, includeArchived: false) {
        case .notFound:
            return notFound(action: "postpone", message: "未找到匹配「\(kw)」的未完成任务。")
        case .ambiguous(let titles):
            return needsClarification(action: "postpone", message: "找到多个匹配任务：\(titles.joined(separator: "、"))，请确认要延期哪一个。", matchedTitles: titles)
        case .matched(let task):
            let calendar = Calendar.current
            let targetDate: Date
            let isAllDay: Bool
            if let dueRaw = args["due_date"] as? String,
               let parsed = parseDateTimeString(dueRaw) {
                targetDate = parsed
                isAllDay = !dueRaw.contains(":")
            } else {
                let days = parseInt(args["postpone_days"]) ?? 1
                let base = task.dueDate ?? Date()
                targetDate = calendar.date(byAdding: .day, value: max(1, days), to: base) ?? base
                isAllDay = task.dueDate == nil ? true : task.isAllDay
            }
            do {
                _ = try TodoRepository.shared.postpone(task: task, toDate: targetDate, isAllDay: isAllDay)
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.dateFormat = isAllDay ? "M月d日" : "M月d日 HH:mm"
                return applied(action: "postpone", summary: "已将「\(task.title)」延期至 \(formatter.string(from: targetDate))")
            } catch {
                return errorOutput(action: "postpone", message: error.localizedDescription)
            }
        }
    }

    @MainActor
    private static func handleArchiveTask(args: [String: Any], archive: Bool) -> ChatAgentToolExecutionOutput {
        let action = archive ? "archive" : "unarchive"
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: action, message: "请告诉我要\(archive ? "归档" : "取消归档")哪个任务。")
        }
        let match = archive
            ? matchSingleTask(keyword: kw, includeCompleted: true, includeArchived: false)
            : matchSingleTask(keyword: kw, includeCompleted: true, includeArchived: true, archivedOnly: true)
        switch match {
        case .notFound:
            return notFound(action: action, message: "未找到匹配「\(kw)」的\(archive ? "" : "已归档")任务。")
        case .ambiguous(let titles):
            return needsClarification(action: action, message: "找到多个匹配任务：\(titles.joined(separator: "、"))，请确认要操作哪一个。", matchedTitles: titles)
        case .matched(let task):
            do {
                if archive {
                    try TodoRepository.shared.archiveTask(task)
                } else {
                    try TodoRepository.shared.unarchiveTask(task)
                }
                return applied(action: action, summary: "已\(archive ? "归档" : "取消归档")任务「\(task.title)」")
            } catch {
                return errorOutput(action: action, message: error.localizedDescription)
            }
        }
    }

    @MainActor
    private static func handleCompleteSubtask(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let taskKw = ((args["target_keyword"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let itemKw = ((args["item_title"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !itemKw.isEmpty else {
            return needsClarification(action: "complete_item", message: "请告诉我要勾选哪一条子任务。")
        }
        let targetCompleted = (args["item_completed"] as? Bool) ?? true

        guard let (task, item) = locateCheckItem(taskKeyword: taskKw, itemKeyword: itemKw) else {
            return notFound(action: "complete_item", message: "未找到匹配「\(itemKw)」的子任务。")
        }
        do {
            if item.isChecked != targetCompleted {
                try TodoRepository.shared.toggleCheckItem(item)
            }
            return applied(
                action: "complete_item",
                summary: "已\(targetCompleted ? "勾选完成" : "取消完成")「\(task.title)」中的子任务「\(item.title)」"
            )
        } catch {
            return errorOutput(action: "complete_item", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleWaitSubtask(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let taskKw = ((args["target_keyword"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let itemKw = ((args["item_title"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !itemKw.isEmpty else {
            return needsClarification(action: "wait_item", message: "请告诉我要设为等待或恢复的子任务名称。")
        }
        guard let (task, item) = locateCheckItem(taskKeyword: taskKw, itemKeyword: itemKw) else {
            return notFound(action: "wait_item", message: "未找到匹配「\(itemKw)」的子任务。")
        }
        let resume = (args["wait_resume"] as? Bool) ?? false
        do {
            if resume {
                try TodoRepository.shared.resumeCheckItem(item)
                return applied(action: "wait_item", summary: "已恢复「\(task.title)」中的子任务「\(item.title)」")
            } else {
                let note = ((args["wait_note"] as? String) ?? (args["notes"] as? String) ?? "先等等")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let remindAt = (args["wait_review_date"] as? String).flatMap { parseDateTimeString($0) }
                try TodoRepository.shared.setCheckItemWaiting(item, note: note.isEmpty ? "先等等" : note, remindAt: remindAt)
                return applied(action: "wait_item", summary: "已将「\(task.title)」中的子任务「\(item.title)」标记为先等等")
            }
        } catch {
            return errorOutput(action: "wait_item", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleManageTaskList(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let sub = ((args["list_action"] as? String) ?? "create").lowercased()
        let name = ((args["list_name"] as? String) ?? (args["title"] as? String) ?? (args["target_keyword"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return needsClarification(action: "manage_list", message: "请告诉我要操作的清单名称。")
        }
        let repo = TodoRepository.shared
        do {
            switch sub {
            case "create":
                let list = try repo.createList(name: name)
                return applied(action: "manage_list", summary: "已创建清单「\(list.name)」")
            case "rename":
                let newName = ((args["new_list_name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !newName.isEmpty else {
                    return needsClarification(action: "manage_list", message: "请告诉我要把清单「\(name)」改成什么名字。")
                }
                guard let target = findTaskList(named: name) else {
                    return notFound(action: "manage_list", message: "未找到清单「\(name)」。")
                }
                try repo.updateList(target, name: newName)
                return applied(action: "manage_list", summary: "已将清单「\(name)」重命名为「\(newName)」")
            case "archive":
                guard let target = findTaskList(named: name) else {
                    return notFound(action: "manage_list", message: "未找到清单「\(name)」。")
                }
                try repo.archiveList(target)
                return applied(action: "manage_list", summary: "已归档清单「\(target.name)」")
            default:
                return errorOutput(action: "manage_list", message: "不支持的清单操作：\(sub)")
            }
        } catch {
            return errorOutput(action: "manage_list", message: error.localizedDescription)
        }
    }

    // MARK: - 任务定位辅助

    private enum TaskMatchResult {
        case matched(TodoTask)
        case ambiguous([String])
        case notFound
    }

    @MainActor
    private static func matchSingleTask(
        keyword: String,
        includeCompleted: Bool,
        includeArchived: Bool,
        completedOnly: Bool = false,
        archivedOnly: Bool = false
    ) -> TaskMatchResult {
        let repo = TodoRepository.shared
        repo.loadActiveTasks()
        var pool: [TodoTask] = archivedOnly ? repo.loadArchivedTasks() : repo.activeTasks
        if includeArchived && !archivedOnly {
            pool += repo.loadArchivedTasks()
        }
        pool = pool.filter { !$0.deletedFlag }
        if completedOnly {
            pool = pool.filter { $0.completed }
        } else if !includeCompleted {
            pool = pool.filter { !$0.completed }
        }

        let lowerKw = keyword.lowercased()
        let exact = pool.filter { $0.title.lowercased() == lowerKw }
        var matches = exact.isEmpty ? pool.filter { $0.title.lowercased().contains(lowerKw) } : exact
        if matches.isEmpty {
            for suffix in ["的清单", "的任务", "的待办", "清单", "任务", "待办"] where lowerKw.hasSuffix(suffix) {
                let core = String(lowerKw.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if core.count >= 2 {
                    matches = pool.filter { $0.title.lowercased().contains(core) }
                    if !matches.isEmpty { break }
                }
            }
        }
        if matches.isEmpty { return .notFound }
        if matches.count == 1 { return .matched(matches[0]) }
        return .ambiguous(Array(matches.prefix(5).map(\.title)))
    }

    @MainActor
    private static func locateCheckItem(taskKeyword: String, itemKeyword: String) -> (TodoTask, CheckItem)? {
        let repo = TodoRepository.shared
        repo.loadActiveTasks()
        let active = repo.activeTasks.filter { !$0.deletedFlag && !$0.completed }
        let candidateTasks: [TodoTask]
        if !taskKeyword.isEmpty {
            let lowerTask = taskKeyword.lowercased()
            let filtered = active.filter { $0.title.lowercased().contains(lowerTask) }
            candidateTasks = filtered.isEmpty ? active : filtered
        } else {
            candidateTasks = active
        }
        let lowerItem = itemKeyword.lowercased()
        for task in candidateTasks {
            let items = (task.checkItems as? Set<CheckItem>) ?? []
            if let exact = items.first(where: { $0.title.lowercased() == lowerItem }) {
                return (task, exact)
            }
        }
        for task in candidateTasks {
            let items = (task.checkItems as? Set<CheckItem>) ?? []
            if let fuzzy = items.first(where: { $0.title.lowercased().contains(lowerItem) || lowerItem.contains($0.title.lowercased()) }) {
                return (task, fuzzy)
            }
        }
        return nil
    }

    @MainActor
    private static func findTaskList(named name: String) -> TodoList? {
        let lists = TodoRepository.shared.allActiveLists()
        let lower = name.lowercased()
        return lists.first(where: { $0.name.lowercased() == lower })
            ?? lists.first(where: { $0.name.lowercased().contains(lower) })
    }

    /// 对 `manage_tasks(action: "create")` 映射后的字段执行确定性清洗：
    /// - 强提醒标记与标题指令剥离
    /// - 「凌晨/午夜/半夜 12 点」与「今天凌晨」次日顺延
    nonisolated static func sanitizeTaskCreateFields(
        _ fields: [String: String],
        originalInput: String?,
        strongReminderRequested: Bool,
        referenceDate: Date = Date()
    ) -> [String: String] {
        var out = fields
        if strongReminderRequested {
            out["strongReminderEnabled"] = "true"
            if let title = out["title"] {
                out["title"] = TaskPendingDefaults.stripStrongReminderDirective(from: title)
            }
        }
        for key in ["dueDate", "reminderDate"] {
            if let raw = out[key],
               NLDateParser.containsTimeComponent(raw),
               let parsed = NLDateParser.parse(raw, referenceDate: referenceDate) {
                let rolled = NLDateParser.adjustEarlyMorningFutureRollover(
                    date: parsed,
                    originalInput: originalInput,
                    referenceDate: referenceDate
                )
                if rolled != parsed {
                    out[key] = DateFormatter.holoUserDueDateTime.string(from: rolled)
                }
            }
        }
        return out
    }

    /// 将 `manage_tasks` 工具参数映射为 `IntentRouter` 字段。
    /// 注意：`update` 操作绝不拿 `target_keyword` 填充 `title`，否则会把已有任务原名覆盖成搜索简称。
    nonisolated static func buildManageTasksFields(action: String, args: [String: Any]) -> [String: String] {
        var fields: [String: String] = [:]
        if let title = args["title"] as? String, !title.isEmpty { fields["title"] = title }
        if let kw = args["target_keyword"] as? String, !kw.isEmpty {
            fields["taskKeyword"] = kw
            if action == "create", fields["title"] == nil { fields["title"] = kw }
        } else if (action == "complete" || action == "modify_items"), let title = fields["title"] {
            fields["taskKeyword"] = title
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
            let rawWeekdays = parseIntArray(args["repeat_weekdays"])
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
        // 按任务 ID 精确锁定（HoloAI 调整日历镜像事件用的 target_task_id）：IntentRouter.handleUpdateTask 直接按 ID 取任务
        if let taskID = (args["target_task_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !taskID.isEmpty {
            fields["taskId"] = taskID
        }
        return fields
    }

    // MARK: - 共享日期、数值、响应辅助（供分域扩展复用）

    nonisolated static func normalizeRelativeDateToken(_ raw: String, referenceDate: Date = Date()) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).map(String.init)
        let dateToken = parts[0].lowercased()
        let timeSuffix = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : nil

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        calendar.firstWeekday = 2
        let todayStart = calendar.startOfDay(for: referenceDate)

        let resolvedDay: Date?
        switch dateToken {
        case "today", "今天":
            resolvedDay = todayStart
        case "tomorrow", "明天":
            resolvedDay = calendar.date(byAdding: .day, value: 1, to: todayStart)
        case "yesterday", "昨天":
            resolvedDay = calendar.date(byAdding: .day, value: -1, to: todayStart)
        case "day_after_tomorrow", "后天":
            resolvedDay = calendar.date(byAdding: .day, value: 2, to: todayStart)
        case "大后天":
            resolvedDay = calendar.date(byAdding: .day, value: 3, to: todayStart)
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

    nonisolated static func parseDateTimeString(_ raw: String, referenceDate: Date = Date()) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("T"),
           trimmed.hasSuffix("Z")
            || trimmed.hasSuffix("z")
            || trimmed.range(of: #"[+-]\d{2}:?\d{2}$"#, options: .regularExpression) != nil {
            let isoFrac = ISO8601DateFormatter()
            isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = isoFrac.date(from: trimmed) { return d }
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            if let d = iso.date(from: trimmed) { return d }
        }
        var normalized = normalizeRelativeDateToken(trimmed, referenceDate: referenceDate)
        if let tIdx = normalized.firstIndex(of: "T"),
           normalized[..<tIdx].count == 10,
           normalized[..<tIdx].contains("-") {
            let datePart = String(normalized[..<tIdx])
            var timePart = String(normalized[normalized.index(after: tIdx)...])
            if let dotIdx = timePart.firstIndex(of: ".") {
                timePart = String(timePart[..<dotIdx])
            }
            normalized = "\(datePart) \(timePart)"
        }
        let formats = ["yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        for fmt in formats {
            formatter.dateFormat = fmt
            if let d = formatter.date(from: normalized) {
                return d
            }
        }
        return nil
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

        let currentWeekday = calendar.component(.weekday, from: todayStart)
        let currentIndex = (currentWeekday + 5) % 7
        let deltaDays = weekOffset + (targetIndex - currentIndex)
        return calendar.date(byAdding: .day, value: deltaDays, to: todayStart)
    }

    nonisolated static func formattedNumericString(_ raw: Any?) -> String? {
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

    nonisolated static func parseDouble(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    nonisolated static func parseDecimal(_ raw: Any?) -> Decimal? {
        guard let str = formattedNumericString(raw) else { return nil }
        return Decimal(string: str)
    }

    nonisolated static func parseInt(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    nonisolated static func parseIntArray(_ raw: Any?) -> [Int] {
        if let ints = raw as? [Int] { return ints }
        if let nums = raw as? [NSNumber] { return nums.map(\.intValue) }
        if let strs = raw as? [String] { return strs.compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        return []
    }

    nonisolated static func parseStringArray(_ raw: Any?) -> [String] {
        if let arr = raw as? [String] {
            return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let str = raw as? String {
            return str.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        return []
    }

    nonisolated static func applied(
        action: String,
        summary: String,
        extra: [String: Any] = [:],
        focusCard: ChatAgentFocusCardPayload? = nil,
        actionReceipt: ChatAgentActionReceiptPayload? = nil
    ) -> ChatAgentToolExecutionOutput {
        var dict: [String: Any] = [
            "status": "applied",
            "risk_tier": "green",
            "action": action,
            "persisted": true,
            "card_rendered": focusCard != nil || actionReceipt != nil,
            "summary": summary,
        ]
        for (k, v) in extra { dict[k] = v }
        return ChatAgentToolExecutionOutput(
            modelResultJSON: encodeJSON(dict),
            focusCard: focusCard,
            actionReceipt: actionReceipt,
            didApplyWrite: true
        )
    }

    nonisolated static func notFound(action: String, message: String, riskTier: String? = nil) -> ChatAgentToolExecutionOutput {
        var dict: [String: Any] = [
            "status": "not_found",
            "action": action,
            "persisted": false,
            "matched_count": 0,
            "message": message,
        ]
        if let riskTier { dict["risk_tier"] = riskTier }
        return ChatAgentToolExecutionOutput(modelResultJSON: encodeJSON(dict))
    }

    nonisolated static func needsClarification(action: String, message: String, matchedTitles: [String]? = nil) -> ChatAgentToolExecutionOutput {
        var dict: [String: Any] = [
            "status": "needs_clarification",
            "action": action,
            "persisted": false,
            "message": message,
        ]
        if let matchedTitles { dict["matched_titles"] = matchedTitles }
        return ChatAgentToolExecutionOutput(modelResultJSON: encodeJSON(dict))
    }

    nonisolated static func errorOutput(action: String, message: String) -> ChatAgentToolExecutionOutput {
        ChatAgentToolExecutionOutput(
            modelResultJSON: encodeJSON([
                "status": "error",
                "action": action,
                "persisted": false,
                "message": message,
            ])
        )
    }

    // MARK: - 红灯确认卡本地执行器（供 ChatDangerConfirmCard 调用，保持 View 层零 CoreData 依赖）

    @MainActor
    static func executeConfirmedDangerAction(
        action: ChatAgentDangerConfirmPayload.ActionKind,
        entityId: String
    ) async throws {
        switch action {
        case .deleteTransaction:
            FinanceRepository.shared.setup()
            if let uuid = UUID(uuidString: entityId),
               let tx = FinanceRepository.shared.findTransaction(by: uuid) {
                try await FinanceRepository.shared.deleteTransaction(tx)
            }
        case .deleteSpendingProject:
            if let proj = SpendingProjectRepository.shared.allProjects()
                .first(where: { $0.objectID.uriRepresentation().absoluteString == entityId }) {
                try SpendingProjectRepository.shared.deleteProject(id: proj.objectID)
            }
        case .deleteFinanceProject:
            if let uuid = UUID(uuidString: entityId),
               let proj = FinanceProjectRepository.shared.findProject(by: uuid) {
                try FinanceProjectRepository.shared.deleteProject(proj)
            }
        case .deleteTask:
            TodoRepository.shared.setup()
            if let uuid = UUID(uuidString: entityId),
               let task = TodoRepository.shared.findTask(by: uuid) {
                try TodoRepository.shared.deleteTask(task)
            }
        case .deleteHabit:
            HabitRepository.shared.setup()
            if let uuid = UUID(uuidString: entityId) {
                try HabitRepository.shared.deleteHabitById(uuid)
            }
        case .deleteGoal:
            if let uuid = UUID(uuidString: entityId),
               let goal = GoalRepository.shared.findGoal(by: uuid) {
                try GoalRepository.shared.deleteGoal(goal)
            }
        case .deleteNote:
            if let uuid = UUID(uuidString: entityId) {
                try ThoughtRepository().delete(uuid)
            }
        case .deleteAnniversary:
            AnniversaryRepository.shared.setup()
            if let uuid = UUID(uuidString: entityId),
               let item = AnniversaryRepository.shared.anniversary(by: uuid) {
                try await AnniversaryRepository.shared.softDeleteAnniversary(item)
            }
        case .deleteFocusSession:
            if let uuid = UUID(uuidString: entityId) {
                try FocusSessionRepository.shared.delete(id: uuid)
            }
        case .forgetMemory:
            let repo = try await HoloMemoryRuntime.shared.repository()
            let controller = try await HoloMemoryRuntime.shared.persistenceController()
            let service = HoloMemoryUserControlService(
                repository: repo,
                eventStore: HoloMemoryControlEventStore(controller: controller)
            )
            if let record = try await repo.fetch(id: entityId) {
                let req = HoloMemoryUserControlRequest(
                    operationID: UUID().uuidString,
                    recordID: record.id,
                    expectedContentVersion: record.recordVersion,
                    action: .forget,
                    issuedAt: Date()
                )
                _ = try await service.apply(req, projection: nil)
            }
        }
    }

    @MainActor
    static func executeDisableMemoryFromDangerCard(entityId: String) async throws {
        let repo = try await HoloMemoryRuntime.shared.repository()
        let controller = try await HoloMemoryRuntime.shared.persistenceController()
        let service = HoloMemoryUserControlService(
            repository: repo,
            eventStore: HoloMemoryControlEventStore(controller: controller)
        )
        if let record = try await repo.fetch(id: entityId) {
            let req = HoloMemoryUserControlRequest(
                operationID: UUID().uuidString,
                recordID: record.id,
                expectedContentVersion: record.recordVersion,
                action: .disable,
                issuedAt: Date()
            )
            _ = try await service.apply(req, projection: nil)
        }
    }

    // MARK: - 购物小账补货提醒（复用 TodoRepository + 真实通知授权/排程校验）

    @MainActor
    static func handleReplenishmentReminderAction(
        action: String,
        args: [String: Any],
        now: Date = Date(),
        todoRepo: TodoRepository? = nil,
        scheduler: (any ReplenishmentReminderNotificationScheduling)? = nil
    ) async -> ChatAgentToolExecutionOutput {
        let rawItem = ((args["item_name"] as? String) ?? (args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let confirmed = (args["confirmed"] as? Bool) == true
        let rescheduleConfirmed = (args["reschedule_confirmed"] as? Bool) == true

        if action == "delete" || action == "cancel_replenishment" {
            if !confirmed {
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON([
                        "status": "awaiting_user_confirmation",
                        "risk_tier": "red",
                        "action": action,
                        "persisted": false,
                        "item_name": rawItem,
                        "message": "取消「\(rawItem)」补货提醒前需要用户明确确认，暂未取消。",
                    ])
                )
            }
            let outcome = await ReceiptReplenishmentReminderService.cancelReminder(
                itemName: rawItem,
                todoRepo: todoRepo,
                scheduler: scheduler
            )
            return encodeReplenishmentOutcome(outcome, action: action)
        }

        let rawDueStr = args["due_date"] as? String
        let rawFirstReminderStr = (args["reminder_times"] as? [String])?.first
        let hasExplicitClockTime = (rawFirstReminderStr?.contains(":") == true) || (rawDueStr?.contains(":") == true)

        if action == "complete" {
            let nextDueDate = (rawFirstReminderStr ?? rawDueStr).flatMap { parseDateTimeString($0, referenceDate: now) }
            let outcome = await ReceiptReplenishmentReminderService.completeOrRolloverReminder(
                itemName: rawItem,
                nextDueDate: nextDueDate,
                hasExplicitClockTime: hasExplicitClockTime,
                confirmed: confirmed,
                now: now,
                todoRepo: todoRepo,
                scheduler: scheduler
            )
            return encodeReplenishmentOutcome(outcome, action: action)
        }

        guard action == "create" || action == "update" else {
            return errorOutput(action: action, message: "补货提醒仅支持 create / update / complete / delete / cancel_replenishment。")
        }

        let dueDate = rawDueStr.flatMap { parseDateTimeString($0, referenceDate: now) }
        let reminderDate = rawFirstReminderStr.flatMap { parseDateTimeString($0, referenceDate: now) } ?? dueDate
        let note = (args["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let outcome = await ReceiptReplenishmentReminderService.createOrCheckReminder(
            itemName: rawItem,
            dueDate: dueDate,
            reminderDate: reminderDate,
            note: note,
            confirmed: confirmed,
            rescheduleConfirmed: rescheduleConfirmed,
            hasExplicitClockTime: hasExplicitClockTime,
            now: now,
            todoRepo: todoRepo,
            scheduler: scheduler
        )
        return encodeReplenishmentOutcome(outcome, action: action)
    }

    private static func encodeReplenishmentOutcome(
        _ outcome: ReplenishmentReminderOutcome,
        action: String
    ) -> ChatAgentToolExecutionOutput {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"

        switch outcome {
        case .applied(let record, let rescheduled, let summary):
            return applied(
                action: action,
                summary: summary,
                extra: [
                    "reminder_kind": "replenishment",
                    "reminder_scheduled": true,
                    "rescheduled": rescheduled,
                    "task_id": record.taskId.uuidString,
                    "title": record.title,
                    "due_date": record.dueDate.map(fmt.string(from:)) ?? "",
                ]
            )
        case .awaitingConfirmation(let itemName, let dueDate, let message):
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "yellow",
                    "action": action,
                    "reminder_kind": "replenishment",
                    "persisted": false,
                    "reminder_scheduled": false,
                    "item_name": itemName,
                    "due_date": dueDate.map(fmt.string(from:)) ?? "",
                    "message": message,
                ])
            )
        case .needsClarification(let message):
            return needsClarification(action: action, message: message)
        case .pastDateRejected(let itemName, let requestedDate, let message):
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "past_date_rejected",
                    "action": action,
                    "reminder_kind": "replenishment",
                    "persisted": false,
                    "reminder_scheduled": false,
                    "item_name": itemName,
                    "requested_due_date": fmt.string(from: requestedDate),
                    "message": message,
                ]),
                isError: true
            )
        case .completed(let record, let nextRecord, let message):
            var extra: [String: Any] = [
                "reminder_kind": "replenishment",
                "completed_old": true,
                "task_id": record.taskId.uuidString,
            ]
            if let nextRecord {
                extra["next_task_id"] = nextRecord.taskId.uuidString
                extra["next_due_date"] = nextRecord.dueDate.map(fmt.string(from:)) ?? ""
            }
            return applied(action: action, summary: message, extra: extra)
        case .alreadyExists(let existing, let message):
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "already_exists",
                    "action": action,
                    "reminder_kind": "replenishment",
                    "persisted": false,
                    "duplicate_prevented": true,
                    "reminder_scheduled": false,
                    "existing_task_id": existing.taskId.uuidString,
                    "existing_title": existing.title,
                    "existing_due_date": existing.dueDate.map(fmt.string(from:)) ?? "",
                    "message": message,
                ])
            )
        case .conflictNeedsRescheduleConfirmation(let existing, let requestedDate, let message):
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "existing_reminder_conflict",
                    "risk_tier": "yellow",
                    "action": action,
                    "reminder_kind": "replenishment",
                    "persisted": false,
                    "reminder_scheduled": false,
                    "existing_task_id": existing.taskId.uuidString,
                    "existing_due_date": existing.dueDate.map(fmt.string(from:)) ?? "",
                    "requested_due_date": fmt.string(from: requestedDate),
                    "message": message,
                ])
            )
        case .permissionDenied(let itemName, let message):
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "permission_denied",
                    "action": action,
                    "reminder_kind": "replenishment",
                    "persisted": false,
                    "reminder_scheduled": false,
                    "item_name": itemName,
                    "message": message,
                ]),
                isError: true
            )
        case .scheduleFailed(let itemName, let message):
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "error",
                    "action": action,
                    "reminder_kind": "replenishment",
                    "persisted": false,
                    "reminder_scheduled": false,
                    "item_name": itemName,
                    "message": message,
                ]),
                isError: true
            )
        case .cancelled(let record, let message):
            return applied(
                action: action,
                summary: message,
                extra: [
                    "reminder_kind": "replenishment",
                    "cancelled": true,
                    "task_id": record.taskId.uuidString,
                ]
            )
        case .notFound(let itemName, let message):
            return notFound(action: action, message: message.isEmpty ? "未找到「\(itemName)」的补货提醒。" : message)
        }
    }

    // MARK: - 统一落库桥接

    @MainActor
    static func routeThroughIntentRouter(
        intent: AIIntent,
        fields: [String: String],
        action: String,
        originalInput: String? = nil,
        explicitNumericValue: String? = nil,
        explicitUnit: String? = nil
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
            var routeResult = try await IntentRouter.shared.route(parsed, originalInput: originalInput)
            if let pending = routeResult.pendingQuantity,
               routeResult.status == .skipped,
               routeResult.quantityIssue != .incompatibleUnit,
               AIQuantityInput.accepts(intent),
               let numStr = explicitNumericValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !numStr.isEmpty {
                let unitStr = HoloQuantityUnit.label(explicitUnit)
                let replyText = unitStr.map { "\(numStr) \($0)" } ?? numStr
                if let resumed = try IntentRouter.shared.resumeQuantity(
                    replyText,
                    intent: intent,
                    target: pending,
                    recordID: UUID(),
                    habitRepo: .shared,
                    goalRepo: .shared
                ) {
                    routeResult = resumed
                }
            }
            let expectsPersistedEntity: Bool = {
                switch intent {
                case .recordExpense, .recordIncome,
                     .createTask, .updateTask, .completeTask, .modifyTaskItems, .deleteTask,
                     .checkIn, .recordMood, .recordWeight, .createNote,
                     .createAnniversary, .updateAnniversary,
                     .updateGoalField, .linkTaskToGoal, .linkHabitToGoal, .logMetricValue, .toggleGoalVisibility:
                    return true
                default:
                    return false
                }
            }()
            if let blocked = routeResult.blockedHabitCheckIn {
                // 原句核对未通过：库内无变化。给用户的说明与给模型的指令分开，成功文案只认回执
                var payload: [String: Any] = [
                    "status": blocked.needsUserConfirmation ? "needs_clarification" : "not_written",
                    "risk_tier": "green",
                    "action": action,
                    "persisted": false,
                    "summary": routeResult.text,
                    "message": blocked.needsUserConfirmation
                        ? "未写入：无法从用户原话确认「\(blocked.habitName)」已经完成（可能是别名或指代）。请用一句话向用户确认是否要为它打卡；用户确认前严禁声称已打卡，也不要自行创建同名习惯。"
                        : "未写入：用户原话说的是没做、之后才做或要取消「\(blocked.habitName)」。严禁声称已打卡，如实说明即可。",
                    "user_message": routeResult.text,
                ]
                if blocked.needsUserConfirmation {
                    payload["pending_habit_check_in"] = ["habit_id": blocked.habitId.uuidString, "name": blocked.habitName]
                }
                return ChatAgentToolExecutionOutput(modelResultJSON: encodeJSON(payload))
            }
            let hasPersistedEntity = routeResult.linkedEntity != nil
                || routeResult.transactionId != nil
                || routeResult.taskId != nil
                || routeResult.habitId != nil
                || routeResult.thoughtId != nil
            let didPersist = routeResult.status == .success
                && routeResult.pendingQuantity == nil
                && (!expectsPersistedEntity || hasPersistedEntity)
            let status: String
            if didPersist {
                status = "applied"
            } else if routeResult.pendingQuantity != nil || routeResult.status == .skipped {
                status = "needs_clarification"
            } else if routeResult.status == .failed {
                status = "error"
            } else {
                status = "needs_clarification"
            }
            let writtenAction: ChatAgentWrittenAction?
            if didPersist,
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
            var payload: [String: Any] = [
                "status": status,
                "risk_tier": "green",
                "action": action,
                "persisted": didPersist,
                "card_rendered": writtenAction != nil,
                "summary": routeResult.text,
            ]
            if !didPersist {
                payload["message"] = routeResult.text
                // 数值型习惯追问「记多少」：下一轮用户的答复只对这个习惯有效
                if intent == .checkIn, let pendingTarget = routeResult.pendingQuantity,
                   pendingTarget.entity.type == .habit {
                    payload["pending_habit_check_in"] = [
                        "habit_id": pendingTarget.entity.id.uuidString,
                        "name": pendingTarget.title,
                    ]
                }
            }
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON(payload),
                writtenAction: writtenAction,
                didApplyWrite: didPersist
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

    nonisolated static func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"status\":\"ok\"}"
        }
        return str
    }
}
