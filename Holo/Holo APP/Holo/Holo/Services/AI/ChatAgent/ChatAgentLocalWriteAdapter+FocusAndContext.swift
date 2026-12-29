//
//  ChatAgentLocalWriteAdapter+FocusAndContext.swift
//  Holo
//
//  manage_focus_and_context 执行器：
//  - 专注番茄钟：开始（支持时长/休息/主题/绑定任务或习惯）、暂停、继续、放弃、进入休息、结束、删除历史专注记录
//  - 长期记忆治理：确认、纠偏改写、标为过时、标为不准确、停用、彻底遗忘（二次确认）、恢复
//  - 事情（Matter）：新建、完成、归档、重开、把待解事项（Open Loop）一键转成任务
//

import Foundation

extension ChatAgentLocalWriteAdapter {

    @MainActor
    static func handleManageFocusAndContext(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let action = ((args["action"] as? String) ?? "").lowercased()

        switch action {
        // --- 专注番茄钟 ---
        case "start_focus":
            return handleStartFocus(args: args)
        case "pause_focus":
            guard FocusEngine.shared.isActive else {
                return notFound(action: action, message: "当前没有进行中的专注计时。")
            }
            FocusEngine.shared.pause()
            return applied(action: action, summary: "已暂停当前专注计时")
        case "resume_focus":
            guard FocusEngine.shared.isActive else {
                return notFound(action: action, message: "当前没有可继续的专注计时。")
            }
            FocusEngine.shared.resume()
            return applied(action: action, summary: "已继续当前专注计时")
        case "give_up_focus":
            guard FocusEngine.shared.isActive else {
                return notFound(action: action, message: "当前没有进行中的专注计时。")
            }
            FocusEngine.shared.giveUp()
            return applied(action: action, summary: "已结束本次专注计时")
        case "begin_rest":
            guard case .focusFinished = FocusEngine.shared.stage else {
                return notFound(action: action, message: "当前没有刚结束可进入休息的专注计时。")
            }
            FocusEngine.shared.beginRest()
            return applied(action: action, summary: "已进入休息倒计时")
        case "finish_focus":
            if case .idle = FocusEngine.shared.stage {
                return notFound(action: action, message: "当前没有进行中或待结算的专注计时。")
            }
            FocusEngine.shared.finishAll()
            return applied(action: action, summary: "已结束本轮专注与休息")
        case "delete_focus_session":
            return handleDeleteFocusSession(args: args)

        // --- 长期记忆治理 ---
        case "confirm_memory", "correct_memory", "mark_memory_outdated",
             "mark_memory_inaccurate", "disable_memory", "forget_memory", "restore_memory":
            return await handleMemoryGovernance(action: action, args: args)

        // --- 事情（Matter） ---
        case "create_matter":
            return await handleCreateMatter(args: args)
        case "complete_matter":
            return await handleUpdateMatterLifecycle(action: action, args: args, mode: .complete)
        case "archive_matter":
            return await handleUpdateMatterLifecycle(action: action, args: args, mode: .archive)
        case "reopen_matter":
            return await handleUpdateMatterLifecycle(action: action, args: args, mode: .reopen)
        case "convert_open_loop_to_task":
            return await handleConvertOpenLoopToTask(args: args)

        default:
            return errorOutput(action: action, message: "不支持的专注或上下文操作：\(action)")
        }
    }

    // MARK: - 专注番茄钟

    @MainActor
    private static func handleStartFocus(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let engine = FocusEngine.shared

        // 冲突保护：若已有进行中的专注计时，绝不静默覆盖，直接返回当前控制卡供用户暂停或结束
        if case .running(let existing) = engine.stage {
            let livePayload = ChatAgentFocusCardPayload(
                sessionToken: existing.sessionID.uuidString,
                bindingKind: existing.binding.kind.rawValue.isEmpty ? "none" : existing.binding.kind.rawValue,
                bindingId: existing.binding.id?.uuidString,
                bindingTitle: existing.binding.title,
                plannedMinutes: max(1, existing.plannedSeconds / 60),
                restMinutes: max(0, existing.restSeconds / 60),
                themeRaw: existing.theme.rawValue,
                startedAt: existing.sessionStartedAt
            )
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "already_running",
                    "action": "start_focus",
                    "card_rendered": true,
                    "message": "当前已有一轮进行中的专注（\(livePayload.displayBindingTitle)），未覆盖现有计时，已在下方展示当前专注控制卡。",
                ]),
                focusCard: livePayload
            )
        }

        if let mins = parseInt(args["duration_minutes"]), (1...180).contains(mins) {
            engine.plannedMinutes = mins
        }
        if let rest = parseInt(args["rest_minutes"]), (1...60).contains(rest) {
            engine.restMinutes = rest
        }
        if let themeRaw = (args["focus_theme"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !themeRaw.isEmpty {
            engine.theme = mapFocusTheme(themeRaw)
        }

        let bindingType = ((args["binding_type"] as? String) ?? "none").lowercased()
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var binding: FocusBinding = .none
        var bindingLabel = "自由专注"

        if bindingType == "task" || (bindingType == "none" && !kw.isEmpty) {
            TodoRepository.shared.loadActiveTasks()
            let lower = kw.lowercased()
            if !lower.isEmpty,
               let task = TodoRepository.shared.activeTasks.first(where: { !$0.completed && !$0.deletedFlag && $0.title.lowercased().contains(lower) }) {
                binding = .task(id: task.id, title: task.title)
                bindingLabel = "任务「\(task.title)」"
            } else if bindingType == "task" {
                return notFound(action: "start_focus", message: "未找到匹配「\(kw)」的未完成任务。")
            }
        }
        if binding.kind == .none, bindingType == "habit" || (!kw.isEmpty && bindingType == "none") {
            let repo = HabitRepository.shared
            repo.setup()
            let lower = kw.lowercased()
            if !lower.isEmpty,
               let habit = repo.activeHabits.first(where: { $0.name.lowercased().contains(lower) }) {
                binding = .habit(id: habit.id, title: habit.name)
                bindingLabel = "习惯「\(habit.name)」"
            } else if bindingType == "habit" {
                return notFound(action: "start_focus", message: "未找到匹配「\(kw)」的习惯。")
            }
        }

        engine.start(binding: binding)
        let sessionToken = engine.timerState?.sessionID.uuidString ?? UUID().uuidString
        let focusPayload = ChatAgentFocusCardPayload(
            sessionToken: sessionToken,
            bindingKind: binding.kind.rawValue.isEmpty ? "none" : binding.kind.rawValue,
            bindingId: binding.id?.uuidString,
            bindingTitle: binding.title,
            plannedMinutes: engine.plannedMinutes,
            restMinutes: engine.restMinutes,
            themeRaw: engine.theme.rawValue,
            startedAt: Date()
        )
        return applied(
            action: "start_focus",
            summary: "已开启 \(engine.plannedMinutes) 分钟专注（\(bindingLabel)）",
            extra: ["duration_minutes": engine.plannedMinutes],
            focusCard: focusPayload
        )
    }

    @MainActor
    private static func handleDeleteFocusSession(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let repo = FocusSessionRepository.shared
        let all = (try? repo.allSnapshots()) ?? []
        guard !all.isEmpty else {
            return notFound(action: "delete_focus_session", message: "暂无可删除的专注记录。", riskTier: "red")
        }
        let kw = ((args["target_keyword"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matched = kw.isEmpty
            ? [all[0]]
            : all.filter { ($0.binding.title ?? "").lowercased().contains(kw) }
        guard let target = matched.first else {
            return notFound(action: "delete_focus_session", message: "未找到匹配「\(kw)」的专注记录。", riskTier: "red")
        }
        let confirmed = (args["confirmed"] as? Bool) ?? false
        if !confirmed {
            let label = target.binding.title ?? "自由专注"
            let mins = max(1, target.spentSeconds / 60)
            let danger = ChatAgentDangerConfirmPayload(
                actionKind: .deleteFocusSession,
                kicker: "删除确认 · 专注记录",
                itemTitle: label,
                itemValue: "\(mins) 分钟",
                consequenceNote: "删除后将从今日专注统计中移除。",
                entityId: target.id.uuidString
            )
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "red",
                    "action": "delete_focus_session",
                    "card_rendered": true,
                    "message": "已在下方展示删除确认卡，请引导用户直接点击卡片上的按钮确认。",
                ]),
                dangerConfirm: danger
            )
        }
        do {
            try repo.delete(id: target.id)
            return applied(action: "delete_focus_session", summary: "已删除该条专注记录")
        } catch {
            return errorOutput(action: "delete_focus_session", message: error.localizedDescription)
        }
    }

    nonisolated private static func mapFocusTheme(_ raw: String) -> FocusTheme {
        switch raw.lowercased() {
        case "incense", "线香": return .incense
        case "moon", "moonphase", "月相": return .moon
        case "ink", "inkwash", "墨晕": return .ink
        case "tide", "潮汐": return .tide
        case "ring", "growthring", "年轮": return .ring
        default: return FocusTheme.resolve(raw)
        }
    }

    // MARK: - 长期记忆治理（MemoryCenter）

    @MainActor
    private static func handleMemoryGovernance(action: String, args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: action, message: "请告诉我要处理哪一条长期记忆的关键词。")
        }

        do {
            let repo = try await HoloMemoryRuntime.shared.repository()
            let controller = try await HoloMemoryRuntime.shared.persistenceController()
            let eventStore = HoloMemoryControlEventStore(controller: controller)
            let service = HoloMemoryUserControlService(repository: repo, eventStore: eventStore)

            let queryType: HoloMemoryRepositoryQuery = (action == "restore_memory") ? .all : .active
            let records = try await repo.query(queryType)
            let lowerKw = kw.lowercased()
            let matches = records.filter { rec in
                rec.displaySummary.lowercased().contains(lowerKw)
                    || rec.aiUseSummary.lowercased().contains(lowerKw)
                    || rec.subjectKey.lowercased().contains(lowerKw)
            }
            guard !matches.isEmpty else {
                return notFound(action: action, message: "未在记忆中心找到与「\(kw)」相关的记忆。")
            }
            if matches.count > 1 {
                let snippets = matches.prefix(5).map { String($0.displaySummary.prefix(32)) }
                return needsClarification(
                    action: action,
                    message: "找到多条相关记忆：\(snippets.joined(separator: "、"))，请确认要处理哪一条。",
                    matchedTitles: snippets
                )
            }

            let target = matches[0]
            let controlAction: HoloMemoryUserControlAction
            let doneLabel: String

            switch action {
            case "confirm_memory":
                controlAction = .confirm
                doneLabel = "已确认记忆"
            case "correct_memory":
                let newStatement = ((args["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !newStatement.isEmpty else {
                    return needsClarification(action: action, message: "请告诉我这条记忆应该更正成什么内容。")
                }
                controlAction = .correct(statement: newStatement)
                doneLabel = "已将记忆更正为「\(newStatement)」"
            case "mark_memory_outdated":
                controlAction = .markOutdated
                doneLabel = "已将这条记忆标为过时"
            case "mark_memory_inaccurate":
                let reason = (args["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                controlAction = .markInaccurate(reason: reason?.isEmpty == false ? reason : nil)
                doneLabel = "已将这条记忆标为不准确"
            case "disable_memory":
                controlAction = .disable
                doneLabel = "已停用这条记忆，后续回答不再参考"
            case "forget_memory":
                let confirmed = (args["confirmed"] as? Bool) ?? false
                if !confirmed {
                    let danger = ChatAgentDangerConfirmPayload(
                        actionKind: .forgetMemory,
                        kicker: "彻底遗忘确认 · 不可撤销",
                        itemTitle: String(target.displaySummary.prefix(60)),
                        consequenceNote: "如只是暂时不想被参考，可改为「停用」以便日后恢复。",
                        entityId: target.id,
                        allowDisableInstead: true
                    )
                    return ChatAgentToolExecutionOutput(
                        modelResultJSON: encodeJSON([
                            "status": "awaiting_user_confirmation",
                            "risk_tier": "red",
                            "action": "forget_memory",
                            "card_rendered": true,
                            "message": "已在下方展示彻底遗忘确认卡，请简短提示用户直接在卡片上确认或改为停用。",
                        ]),
                        dangerConfirm: danger
                    )
                }
                controlAction = .forget
                doneLabel = "已彻底遗忘这条记忆"
            case "restore_memory":
                controlAction = .restore
                doneLabel = "已恢复这条记忆"
            default:
                return errorOutput(action: action, message: "不支持的记忆操作：\(action)")
            }

            let request = HoloMemoryUserControlRequest(
                operationID: UUID().uuidString,
                recordID: target.id,
                expectedContentVersion: target.recordVersion,
                action: controlAction,
                issuedAt: Date()
            )
            _ = try await service.apply(request, projection: nil)
            // 同步联动清理 PortraitStore 与今日简报缓存，根治「记忆中心删了但画像还在」的跨存储残留
            if ["forget_memory", "disable_memory", "mark_memory_inaccurate", "mark_memory_outdated", "correct_memory"].contains(action) {
                HoloAILifecycleInvalidator.onMemoryUserControlled(
                    summary: target.displaySummary,
                    subjectKey: target.subjectKey,
                    reason: doneLabel
                )
            }
            let receiptTitle = (action == "correct_memory")
                ? (((args["content"] as? String) ?? target.displaySummary).trimmingCharacters(in: .whitespacesAndNewlines))
                : target.displaySummary
            let receipt = ChatAgentActionReceiptPayload(
                kicker: "记忆治理 · 长期记忆中心",
                title: String(receiptTitle.prefix(40)),
                valueText: doneLabel.replacingOccurrences(of: "这条记忆", with: ""),
                valueStyle: .muted,
                targetDomain: .memory,
                entityId: target.id
            )
            return applied(
                action: action,
                summary: "\(doneLabel)（原记录：\(String(target.displaySummary.prefix(36)))）",
                actionReceipt: receipt
            )
        } catch {
            return errorOutput(action: action, message: error.localizedDescription)
        }
    }

    // MARK: - 事情（Matter）管理

    @MainActor
    private static func handleCreateMatter(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let title = ((args["title"] as? String) ?? (args["target_keyword"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            return needsClarification(action: "create_matter", message: "请告诉我要新建的「事情」标题。")
        }
        let targetDate = (args["content"] as? String).flatMap { parseDateTimeString($0) }
        do {
            let matter = try await HoloMatterRepository.shared.createManualMatter(title: title, targetDate: targetDate)
            let receipt = ChatAgentActionReceiptPayload(
                kicker: "新建长期事情",
                title: matter.title,
                valueText: "进行中",
                valueStyle: .muted,
                targetDomain: .matter,
                entityId: matter.id.uuidString
            )
            return applied(action: "create_matter", summary: "已创建长期事情「\(matter.title)」", actionReceipt: receipt)
        } catch {
            return errorOutput(action: "create_matter", message: error.localizedDescription)
        }
    }

    private enum MatterLifecycleMode { case complete, archive, reopen }

    @MainActor
    private static func handleUpdateMatterLifecycle(
        action: String,
        args: [String: Any],
        mode: MatterLifecycleMode
    ) async -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: action, message: "请告诉我要操作哪一件长期事情。")
        }
        let repo = HoloMatterRepository.shared
        let lifecycles: [HoloMatterLifecycleStatus] = (mode == .reopen) ? [.completed, .archived] : [.active]
        let pool = repo.matters(lifecycles: lifecycles)
        let lower = kw.lowercased()
        guard let target = pool.first(where: { $0.title.lowercased() == lower })
                ?? pool.first(where: { $0.title.lowercased().contains(lower) }) else {
            return notFound(action: action, message: "未找到匹配「\(kw)」的事情。")
        }
        do {
            switch mode {
            case .complete:
                try await repo.completeMatter(id: target.id)
                return applied(action: action, summary: "已将事情「\(target.title)」标记为完成")
            case .archive:
                try await repo.archiveMatter(id: target.id)
                return applied(action: action, summary: "已归档事情「\(target.title)」")
            case .reopen:
                try await repo.reopenMatter(id: target.id)
                return applied(action: action, summary: "已重新打开事情「\(target.title)」")
            }
        } catch {
            return errorOutput(action: action, message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleConvertOpenLoopToTask(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let matterKw = ((args["target_keyword"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let loopKw = ((args["title"] as? String) ?? (args["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let repo = HoloMatterRepository.shared
        let activeMatters = repo.matters(lifecycles: [.active])

        let candidateMatters = matterKw.isEmpty
            ? activeMatters
            : activeMatters.filter { $0.title.lowercased().contains(matterKw) }

        for matter in candidateMatters {
            let loops = repo.openLoops(matterID: matter.id, activeOnly: true)
            let matchedLoop: HoloMatterOpenLoop?
            if loopKw.isEmpty {
                matchedLoop = loops.first
            } else {
                matchedLoop = loops.first(where: { $0.title.lowercased().contains(loopKw) })
            }
            if let loop = matchedLoop {
                do {
                    let task = try await HoloMatterLinkingCoordinator.createTaskFromOpenLoop(
                        matterID: matter.id,
                        openLoopID: loop.id,
                        repository: repo
                    )
                    let receipt = ChatAgentActionReceiptPayload(
                        kicker: "事情转任务 · \(matter.title)",
                        title: task.title,
                        valueText: "待办",
                        valueStyle: .muted,
                        targetDomain: .task,
                        entityId: task.id.uuidString
                    )
                    return applied(
                        action: "convert_open_loop_to_task",
                        summary: "已将「\(matter.title)」中的待解事项「\(loop.title)」转为任务「\(task.title)」",
                        actionReceipt: receipt
                    )
                } catch {
                    return errorOutput(action: "convert_open_loop_to_task", message: error.localizedDescription)
                }
            }
        }
        return notFound(action: "convert_open_loop_to_task", message: "未找到对应的进行中事情或待解事项。")
    }
}
