//
//  ChatAgentLocalWriteAdapter+LifeRecords.swift
//  Holo
//
//  manage_life_records 全模块写操作执行器：
//  - 习惯：打卡、补卡、取消打卡、新建/编辑（含强提醒与独立提醒时间）、暂停/恢复、归档/删除
//  - 目标：新建、修改（含重新激活 active 与主动推进提醒 proactiveNudge）、删除、关联与解绑任务/习惯、量化进度
//  - 想法与情绪：新建（支持想法+心情+标签合一）、修改（黄灯：用户确认后才改写，修改前原文进回收站）、
//    归档、删除、从想法提取任务（四个动作共用三态定位：命中唯一才执行，命中多条先让用户指明）
//  - 纪念日：新建/修改（含提醒提前天数、自动生成准备任务、置顶、里程碑、备注）、删除、写年轮记录
//

import Foundation

extension ChatAgentLocalWriteAdapter {

    @MainActor
    static func handleManageLifeRecords(args: [String: Any], originalInput: String? = nil) async -> ChatAgentToolExecutionOutput {
        let action = ((args["action"] as? String) ?? "").lowercased()

        // 1. 新增与增强动作直接落地 Repository
        switch action {
        // --- 习惯 ---
        case "create_habit":
            return handleCreateHabit(args: args)
        case "update_habit":
            return handleUpdateHabit(args: args)
        case "pause_habit":
            return handlePauseHabit(args: args)
        case "resume_habit":
            return handleResumeHabit(args: args)
        case "archive_habit":
            return handleArchiveHabit(args: args)
        case "delete_habit":
            return handleDeleteHabit(args: args)
        case "retroactive_check_in":
            return handleRetroactiveCheckIn(args: args, originalInput: originalInput)
        case "cancel_check_in":
            return handleCancelCheckIn(args: args, originalInput: originalInput)

        // --- 目标 ---
        case "create_goal":
            return handleCreateGoal(args: args)
        case "delete_goal":
            return handleDeleteGoal(args: args)
        case "unlink_from_goal":
            return handleUnlinkFromGoal(args: args)
        case "update_goal":
            // 优先处理新增字段 proactiveNudge 与 status=active，其余复用 IntentRouter
            if let direct = handleExtendedGoalUpdateIfNeeded(args: args) {
                return direct
            }

        // --- 想法与心情 ---
        case "create_note":
            // 若同时带 mood，直接走 ThoughtRepository 一次性落库（不割裂）
            if let mood = args["mood"] as? String, !mood.isEmpty {
                return handleCreateThoughtWithMood(args: args)
            }
        case "record_mood":
            // 若同时带 tags，直接走 ThoughtRepository 一次性落库
            if !parseStringArray(args["tags"]).isEmpty {
                return handleCreateThoughtWithMood(args: args)
            }
        case "update_note", "archive_note", "delete_note", "extract_tasks_from_note":
            return handleThoughtWrite(action: action, args: args, repository: ThoughtRepository())

        // --- 纪念日 ---
        case "delete_anniversary":
            return await handleDeleteAnniversary(args: args)
        case "add_anniversary_ring":
            return handleAddAnniversaryRing(args: args)

        default:
            break
        }

        // 2. 既有绿灯动作继续复用 IntentRouter + 补齐纪念日进阶属性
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
            return errorOutput(action: action, message: "不支持的生活记录操作：\(action)")
        }

        let fields = buildManageLifeRecordsFields(action: action, args: args)
        let baseOutput = await routeThroughIntentRouter(
            intent: intent,
            fields: fields,
            action: action,
            originalInput: originalInput,
            explicitNumericValue: formattedNumericString(args["value"]),
            explicitUnit: fields["unit"]
        )

        // 对新建/更新后的纪念日补充应用进阶属性：提醒天数、自动生成准备任务、置顶、备注、里程碑类型
        if (action == "create_anniversary" || action == "update_anniversary"),
           let idStr = baseOutput.writtenAction?.linkedEntityId,
           let id = UUID(uuidString: idStr),
           let item = AnniversaryRepository.shared.anniversary(by: id) {
            let extras = await applyAnniversaryAdvancedAttributes(item: item, args: args)
            if !extras.isEmpty {
                let merged = (baseOutput.writtenAction?.summaryText ?? "") + "（" + extras.joined(separator: "，") + "）"
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: encodeJSON([
                        "status": "applied",
                        "risk_tier": "green",
                        "action": action,
                        "persisted": true,
                        "card_rendered": baseOutput.writtenAction != nil,
                        "summary": merged,
                    ]),
                    paperCard: baseOutput.paperCard,
                    writtenAction: baseOutput.writtenAction,
                    didApplyWrite: baseOutput.didApplyWrite
                )
            }
        }

        return baseOutput
    }

    // MARK: - 习惯全生命周期与强提醒

    @MainActor
    private static func handleCreateHabit(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let name = ((args["title"] as? String) ?? (args["target_title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return needsClarification(action: "create_habit", message: "请告诉我要新建的习惯名称。")
        }

        let unit = (args["unit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetValue = parseDouble(args["target_value"])
        let isNumeric = (unit?.isEmpty == false) || (targetValue != nil)
        let type: HabitType = isNumeric ? .numeric : .checkIn
        let freq: HabitFrequency = {
            switch ((args["frequency"] as? String) ?? "daily").lowercased() {
            case "weekly": return .weekly
            case "monthly": return .monthly
            default: return .daily
            }
        }()
        let targetCount = parseInt(args["target_count"])
        let isBad = (args["is_bad_habit"] as? Bool) ?? false
        let desc = (args["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedTime = parseHourMinute(args["reminder_time"] as? String)
        let strong = (args["strong_reminder"] as? Bool) ?? false

        let reminderMode: HabitReminderMode
        let reminderTime: (hour: Int, minute: Int)
        if let hm = parsedTime {
            reminderMode = .solo
            reminderTime = hm
        } else if strong {
            // 习惯强提醒仅在 solo 独立提醒模式下生效
            reminderMode = .solo
            reminderTime = (hour: 9, minute: 0)
        } else if let rawRem = (args["reminder_time"] as? String)?.lowercased(),
                  rawRem == "off" || rawRem == "none" {
            reminderMode = .none
            reminderTime = (hour: 9, minute: 0)
        } else {
            reminderMode = .follow
            reminderTime = (hour: 9, minute: 0)
        }

        do {
            let repo = HabitRepository.shared
            repo.setup()
            let habit = try repo.createHabit(
                name: name,
                icon: isBad ? "hand.raised" : "checkmark.circle",
                color: "#3B82F6",
                type: type,
                frequency: freq,
                targetCount: targetCount,
                targetValue: targetValue,
                unit: unit,
                habitDescription: desc,
                aggregationType: .sum,
                isBadHabit: isBad,
                reminderMode: reminderMode,
                reminderTime: reminderTime
            )
            var notes: [String] = []
            if strong {
                if StrongReminderScheduler.isPlatformSupported {
                    StrongReminderStore.shared.setHabitEnabled(habit.id, enabled: true)
                    HabitReminderScheduler.shared.refresh()
                    if StrongReminderScheduler.shared.isAuthorized {
                        notes.append("已开启强提醒")
                    } else {
                        notes.append("已开启强提醒开关，需在系统设置中授权闹钟权限后生效")
                    }
                } else {
                    notes.append("强提醒仅支持 iOS 26 及以上系统")
                }
            }
            let extra = notes.isEmpty ? "" : "（\(notes.joined(separator: "，"))）"
            let receiptValue: String
            let receiptStyle: ChatAgentActionReceiptPayload.ValueStyle
            if strong && StrongReminderScheduler.isPlatformSupported {
                receiptValue = String(format: "强提醒 %02d:%02d", reminderTime.hour, reminderTime.minute)
                receiptStyle = .accent
            } else if let tv = targetValue, let u = unit, !u.isEmpty {
                receiptValue = "\(Int(tv)) \(u)"
                receiptStyle = .normal
            } else {
                receiptValue = "已创建"
                receiptStyle = .muted
            }
            let receipt = ChatAgentActionReceiptPayload(
                kicker: isBad ? "新建戒除习惯" : "新建习惯",
                title: habit.name,
                valueText: receiptValue,
                valueStyle: receiptStyle,
                targetDomain: .habit,
                entityId: habit.id.uuidString
            )
            return applied(
                action: "create_habit",
                summary: "已创建\(isBad ? "戒除" : "")习惯「\(habit.name)」\(extra)",
                actionReceipt: receipt
            )
        } catch {
            return errorOutput(action: "create_habit", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleUpdateHabit(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? (args["target_title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "update_habit", message: "请告诉我要修改哪个习惯。")
        }
        guard let habit = matchHabit(keyword: kw) else {
            return notFound(action: "update_habit", message: "未找到习惯「\(kw)」。")
        }

        var updates = HabitUpdates()
        var changes: [String] = []

        if let newTitle = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !newTitle.isEmpty, newTitle != kw {
            updates.name = newTitle
            changes.append("名称改为「\(newTitle)」")
        }
        if let freqRaw = (args["frequency"] as? String)?.lowercased() {
            switch freqRaw {
            case "daily": updates.frequency = .daily; changes.append("改为每日")
            case "weekly": updates.frequency = .weekly; changes.append("改为每周")
            case "monthly": updates.frequency = .monthly; changes.append("改为每月")
            default: break
            }
        }
        if let tc = parseInt(args["target_count"]) {
            updates.targetCount = tc
            changes.append("目标次数改为 \(tc)")
        }
        if let tv = parseDouble(args["target_value"]) {
            updates.targetValue = tv
            changes.append("目标值改为 \(tv)")
        }
        if let rawRem = (args["reminder_time"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if rawRem.isEmpty || rawRem.lowercased() == "off" || rawRem.lowercased() == "none" {
                updates.reminderMode = .none
                StrongReminderScheduler.shared.disableHabitStrongReminder(habitID: habit.id)
                changes.append("已关闭提醒")
            } else if let hm = parseHourMinute(rawRem) {
                updates.reminderMode = .solo
                updates.reminderTime = hm
                changes.append(String(format: "提醒时间改为 %02d:%02d", hm.hour, hm.minute))
            }
        }

        if let strong = args["strong_reminder"] as? Bool {
            if strong {
                if StrongReminderScheduler.isPlatformSupported {
                    if updates.reminderMode == nil && habit.habitReminderMode != .solo {
                        updates.reminderMode = .solo
                    }
                    StrongReminderStore.shared.setHabitEnabled(habit.id, enabled: true)
                    if StrongReminderScheduler.shared.isAuthorized {
                        changes.append("已开启强提醒")
                    } else {
                        changes.append("已开启强提醒开关，需在系统设置中授权闹钟权限后生效")
                    }
                } else {
                    changes.append("强提醒仅支持 iOS 26 及以上系统")
                }
            } else {
                StrongReminderScheduler.shared.disableHabitStrongReminder(habitID: habit.id)
                changes.append("已关闭强提醒")
            }
        }

        do {
            try HabitRepository.shared.updateHabit(habit, updates: updates)
            HabitReminderScheduler.shared.refresh()
            let detail = changes.isEmpty ? "已更新" : changes.joined(separator: "，")
            return applied(action: "update_habit", summary: "已更新习惯「\(habit.name)」：\(detail)")
        } catch {
            return errorOutput(action: "update_habit", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handlePauseHabit(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "pause_habit", message: "请告诉我要暂停哪个习惯。")
        }
        guard let habit = matchHabit(keyword: kw) else {
            return notFound(action: "pause_habit", message: "未找到习惯「\(kw)」。")
        }
        let until = (args["pause_until"] as? String).flatMap { parseDateTimeString($0) }
        do {
            try HabitRepository.shared.pauseHabit(habit, until: until)
            let untilText: String
            if let until {
                let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日"
                untilText = "至 \(f.string(from: until)) 自动恢复"
            } else {
                untilText = "（连击已冻结保护）"
            }
            let receipt = ChatAgentActionReceiptPayload(
                kicker: "习惯暂停 · 连击已保护",
                title: habit.name,
                valueText: until != nil ? untilText.replacingOccurrences(of: " 自动恢复", with: "") : "已暂停",
                valueStyle: .muted,
                targetDomain: .habit,
                entityId: habit.id.uuidString
            )
            return applied(action: "pause_habit", summary: "已暂停习惯「\(habit.name)」\(untilText)", actionReceipt: receipt)
        } catch {
            return errorOutput(action: "pause_habit", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleResumeHabit(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "resume_habit", message: "请告诉我要恢复哪个习惯。")
        }
        guard let habit = matchHabit(keyword: kw, includePaused: true) else {
            return notFound(action: "resume_habit", message: "未找到习惯「\(kw)」。")
        }
        do {
            try HabitRepository.shared.resumeHabit(habit)
            return applied(action: "resume_habit", summary: "已恢复习惯「\(habit.name)」")
        } catch {
            return errorOutput(action: "resume_habit", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleArchiveHabit(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "archive_habit", message: "请告诉我要归档哪个习惯。")
        }
        guard let habit = matchHabit(keyword: kw, includePaused: true) else {
            return notFound(action: "archive_habit", message: "未找到习惯「\(kw)」。")
        }
        do {
            try HabitRepository.shared.archiveHabit(habit)
            return applied(action: "archive_habit", summary: "已归档习惯「\(habit.name)」")
        } catch {
            return errorOutput(action: "archive_habit", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleDeleteHabit(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "delete_habit", message: "请告诉我要删除哪个习惯。")
        }
        guard let habit = matchHabit(keyword: kw, includePaused: true, includeArchived: true) else {
            return notFound(action: "delete_habit", message: "未找到习惯「\(kw)」。", riskTier: "red")
        }
        let confirmed = (args["confirmed"] as? Bool) ?? false
        if !confirmed {
            let danger = ChatAgentDangerConfirmPayload(
                actionKind: .deleteHabit,
                kicker: "删除确认 · 习惯",
                itemTitle: habit.name,
                consequenceNote: "删除习惯会移除其打卡追踪视图，可在 30 天内回收站恢复。",
                entityId: habit.id.uuidString
            )
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "red",
                    "action": "delete_habit",
                    "card_rendered": true,
                    "message": "已在下方展示删除确认卡，请简短引导用户在卡片上确认或取消。",
                ]),
                dangerConfirm: danger
            )
        }
        let name = habit.name
        do {
            try HabitRepository.shared.deleteHabit(habit)
            return applied(action: "delete_habit", summary: "已删除习惯「\(name)」")
        } catch {
            return errorOutput(action: "delete_habit", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleRetroactiveCheckIn(args: [String: Any], originalInput: String? = nil) -> ChatAgentToolExecutionOutput {
        let kw = ((args["title"] as? String) ?? (args["target_keyword"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "retroactive_check_in", message: "请告诉我要补卡哪个习惯。")
        }
        // 补卡是独立动作：模型会把「今天没吃维生素」当成补卡，用户原话里明确说补卡才执行
        guard ChatAgentHabitWriteGuard.userRequestedRetroactiveCheckIn(originalInput ?? "") else {
            let message = String(localized: "你刚才没有说要补卡，所以没有改动。")
            return ChatAgentToolExecutionOutput(modelResultJSON: encodeJSON([
                "status": "not_written",
                "risk_tier": "green",
                "action": "retroactive_check_in",
                "persisted": false,
                "summary": message,
                "message": "未执行补卡：用户原话里没有要补卡的意思（「没吃」是不打卡，不是补卡）。严禁声称已补卡，如实说明即可。",
                "user_message": message,
            ]))
        }
        guard let habit = matchHabit(keyword: kw) else {
            return notFound(action: "retroactive_check_in", message: "未找到习惯「\(kw)」。")
        }
        let dateRaw = (args["date"] as? String) ?? "yesterday"
        guard let day = parseDateTimeString(dateRaw) else {
            return needsClarification(action: "retroactive_check_in", message: "请告诉我具体要补哪一天的卡。")
        }
        let rawValue = parseDouble(args["value"])
        if habit.isNumericType && rawValue == nil {
            return needsClarification(
                action: "retroactive_check_in",
                message: "「\(habit.name)」是数值型习惯，请告诉我要补记的具体数值。"
            )
        }
        // 补卡单位换算：例如习惯单位是 ml，用户说「补卡 1 升」自动换算为 1000 ml
        let value: Double?
        if let rawValue, habit.isNumericType {
            let inputUnit = (args["unit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let storageUnit = habit.unit?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let inputUnit, !inputUnit.isEmpty, let storageUnit, !storageUnit.isEmpty,
               let converted = Self.convertHabitUnit(rawValue, from: inputUnit, to: storageUnit) {
                value = converted
            } else {
                value = rawValue
            }
        } else {
            value = rawValue
        }
        let note = (args["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let res = try HabitRepository.shared.retroactiveCheckIn(for: habit, on: day, value: value, note: note)
            switch res {
            case .success(_, let streakAfter):
                let receipt = ChatAgentActionReceiptPayload(
                    kicker: "历史补卡",
                    title: habit.name,
                    valueText: "连续 \(streakAfter) 天",
                    valueStyle: .success,
                    targetDomain: .habit,
                    entityId: habit.id.uuidString
                )
                return applied(action: "retroactive_check_in", summary: "已为「\(habit.name)」完成补卡，当前连续 \(streakAfter) 天", actionReceipt: receipt)
            case .alreadyCompleted:
                return applied(action: "retroactive_check_in", summary: "「\(habit.name)」那天已经打过卡了")
            case .invalidDate:
                return errorOutput(action: "retroactive_check_in", message: "补卡失败（仅支持为非戒除类习惯补记创建之后的过去日期，且需在补卡窗口内）。")
            case .requiresPlus:
                return errorOutput(action: "retroactive_check_in", message: "本月免费补卡次数已用完或日期超出范围，升级 Holo Plus 后支持全历史补卡。")
            }
        } catch {
            return errorOutput(action: "retroactive_check_in", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleCancelCheckIn(args: [String: Any], originalInput: String? = nil) -> ChatAgentToolExecutionOutput {
        let kw = ((args["title"] as? String) ?? (args["target_keyword"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "cancel_check_in", message: "请告诉我要取消哪个习惯的今日打卡。")
        }
        // 取消是独立动作：用户原话里明确要取消/撤回才执行，模型不能把「重复说一遍打卡」当成取消
        guard ChatAgentHabitWriteGuard.userRequestedCancel(originalInput ?? "") else {
            let message = String(localized: "你刚才没有说要取消打卡，所以没有改动。")
            return ChatAgentToolExecutionOutput(modelResultJSON: encodeJSON([
                "status": "not_written",
                "risk_tier": "green",
                "action": "cancel_check_in",
                "persisted": false,
                "summary": message,
                "message": "未执行取消：用户原话里没有要取消打卡的意思。请如实回复，严禁声称已取消。",
                "user_message": message,
            ]))
        }
        guard let habit = matchHabit(keyword: kw) else {
            return notFound(action: "cancel_check_in", message: "未找到习惯「\(kw)」。")
        }
        // 支持按 args["date"] 取消指定日期（如昨天）的打卡或补卡，不再忽略日期误删今天记录
        let targetDay: Date? = (args["date"] as? String)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : parseDateTimeString($0) }
        let calendar = Calendar.current
        do {
            if let targetDay, !calendar.isDateInToday(targetDay) {
                let dayRecords = HabitRepository.shared.records(for: habit, on: targetDay)
                    .sorted { $0.createdAt > $1.createdAt }
                guard let latestOnDay = dayRecords.first else {
                    return notFound(action: "cancel_check_in", message: "「\(habit.name)」在那天没有可撤回的打卡记录。")
                }
                try HabitRepository.shared.deleteRecord(latestOnDay)
                return applied(action: "cancel_check_in", summary: "已撤回「\(habit.name)」在指定日期的一条打卡记录")
            }
            if habit.isNumericType {
                let removed = try HabitRepository.shared.removeLatestTodayRecord(for: habit)
                return removed
                    ? applied(action: "cancel_check_in", summary: "已撤回「\(habit.name)」今天最近一条记录")
                    : notFound(action: "cancel_check_in", message: "「\(habit.name)」今天还没有可撤回的记录。")
            } else {
                let nowCompleted = try HabitRepository.shared.toggleCheckIn(for: habit, analyticsSource: "ai")
                if !nowCompleted {
                    return applied(action: "cancel_check_in", summary: "已取消「\(habit.name)」今日打卡")
                } else {
                    // 原来未打卡，刚切成了已打卡，再切回去保持未打卡
                    _ = try HabitRepository.shared.toggleCheckIn(for: habit, analyticsSource: "ai")
                    return notFound(action: "cancel_check_in", message: "「\(habit.name)」今天本来就没有打卡。")
                }
            }
        } catch {
            return errorOutput(action: "cancel_check_in", message: error.localizedDescription)
        }
    }

    // MARK: - 目标新建 / 删除 / 解绑 / 扩展更新

    @MainActor
    private static func handleCreateGoal(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let title = ((args["title"] as? String) ?? (args["goal_title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            return needsClarification(action: "create_goal", message: "请告诉我要新建的目标名称。")
        }
        let domain: GoalDomain = {
            switch ((args["goal_domain"] as? String) ?? "other").lowercased() {
            case "study", "learning": return .learning
            case "health": return .health
            case "career": return .career
            case "finance": return .finance
            case "life": return .life
            case "project": return .project
            default: return .other
            }
        }()
        let kind: GoalKind = {
            switch ((args["goal_kind"] as? String) ?? "process").lowercased() {
            case "cumulative": return .cumulative
            case "target": return .target
            case "maintain": return .maintain
            default: return .process
            }
        }()
        let deadlineRaw = (args["deadline"] as? String).map { normalizeRelativeDateToken($0) }
        var draft = GoalDraft(
            id: UUID().uuidString,
            title: title,
            summary: (args["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            domain: domain,
            iconEmoji: nil,
            desiredOutcome: nil,
            motivation: nil,
            deadlineText: deadlineRaw,
            tasks: [],
            habits: [],
            missingInfoWarnings: []
        )
        draft.goalKind = kind
        if let targetVal = parseDouble(args["target_value"]) {
            draft.metricTargetValue = targetVal
            if kind == .process { draft.goalKind = .target }
        }
        if let unit = (args["unit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !unit.isEmpty {
            draft.metricUnit = unit
        }

        do {
            let goal = try GoalRepository.shared.createGoal(from: draft, allowAIContext: true, source: "holoAI")
            let receipt = ChatAgentActionReceiptPayload(
                kicker: deadlineRaw.map { "新建目标 · 截止 \($0)" } ?? "新建目标",
                title: goal.title,
                valueText: "进行中",
                valueStyle: .muted,
                targetDomain: .goal,
                entityId: goal.id.uuidString
            )
            return applied(action: "create_goal", summary: "已创建目标「\(goal.title)」", actionReceipt: receipt)
        } catch {
            return errorOutput(action: "create_goal", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleDeleteGoal(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let kw = ((args["goal_title"] as? String) ?? (args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "delete_goal", message: "请告诉我要删除哪个目标。")
        }
        guard let goal = matchGoal(keyword: kw) else {
            return notFound(action: "delete_goal", message: "未找到目标「\(kw)」。", riskTier: "red")
        }
        let confirmed = (args["confirmed"] as? Bool) ?? false
        if !confirmed {
            let danger = ChatAgentDangerConfirmPayload(
                actionKind: .deleteGoal,
                kicker: "删除确认 · 目标",
                itemTitle: goal.title,
                consequenceNote: "删除目标不会自动删除已关联的任务与习惯，30 天内可在「设置 → 最近删除」恢复。",
                entityId: goal.id.uuidString
            )
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "red",
                    "action": "delete_goal",
                    "card_rendered": true,
                    "message": "已在下方展示删除确认卡，请简短引导用户在卡片上确认或取消。",
                ]),
                dangerConfirm: danger
            )
        }
        let title = goal.title
        do {
            try GoalRepository.shared.deleteGoal(goal)
            return applied(action: "delete_goal", summary: "已删除目标「\(title)」")
        } catch {
            return errorOutput(action: "delete_goal", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleUnlinkFromGoal(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let goalKw = ((args["goal_title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetKw = ((args["target_title"] as? String) ?? (args["target_keyword"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goalKw.isEmpty, !targetKw.isEmpty else {
            return needsClarification(action: "unlink_from_goal", message: "请说明要从哪个目标解除哪个任务或习惯的关联。")
        }
        guard let goal = matchGoal(keyword: goalKw) else {
            return notFound(action: "unlink_from_goal", message: "未找到目标「\(goalKw)」。")
        }

        TodoRepository.shared.loadActiveTasks()
        let lower = targetKw.lowercased()
        if let task = TodoRepository.shared.activeTasks.first(where: { $0.title.lowercased().contains(lower) }) {
            do {
                try GoalRepository.shared.unlinkTask(task, from: goal)
                return applied(action: "unlink_from_goal", summary: "已将任务「\(task.title)」从目标「\(goal.title)」解除关联")
            } catch {
                return errorOutput(action: "unlink_from_goal", message: error.localizedDescription)
            }
        }
        if let habit = matchHabit(keyword: targetKw) {
            do {
                try GoalRepository.shared.unlinkHabit(habit, from: goal)
                return applied(action: "unlink_from_goal", summary: "已将习惯「\(habit.name)」从目标「\(goal.title)」解除关联")
            } catch {
                return errorOutput(action: "unlink_from_goal", message: error.localizedDescription)
            }
        }
        return notFound(action: "unlink_from_goal", message: "未找到匹配「\(targetKw)」的任务或习惯。")
    }

    @MainActor
    private static func handleExtendedGoalUpdateIfNeeded(args: [String: Any]) -> ChatAgentToolExecutionOutput? {
        let field = ((args["goal_field"] as? String) ?? "").lowercased()
        let rawVal: String = (args["goal_value"] as? String)
            ?? (args["goal_value"] as? Bool).map { $0 ? "true" : "false" }
            ?? ""
        let val = rawVal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isProactive = (field == "proactivenudge")
        let isReactivate = (field == "status" && (val == "active" || val == "进行中" || val == "恢复"))
        guard isProactive || isReactivate else { return nil }

        let goalKw = ((args["goal_title"] as? String) ?? (args["target_keyword"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goalKw.isEmpty else {
            return needsClarification(action: "update_goal", message: "请告诉我要修改哪个目标。")
        }
        guard let goal = matchGoal(keyword: goalKw) else {
            return notFound(action: "update_goal", message: "未找到目标「\(goalKw)」。")
        }
        do {
            if isProactive {
                let enabled = (val == "true" || val == "on" || val == "开启" || (args["enable"] as? Bool == true))
                try GoalRepository.shared.updateProactiveNudge(goal, enabled: enabled)
                return applied(action: "update_goal", summary: "已\(enabled ? "开启" : "关闭")目标「\(goal.title)」的主动推进提醒")
            } else {
                try GoalRepository.shared.updateStatus(goal, status: .active)
                return applied(action: "update_goal", summary: "已将目标「\(goal.title)」重新恢复为进行中")
            }
        } catch {
            return errorOutput(action: "update_goal", message: error.localizedDescription)
        }
    }

    // MARK: - 想法与情绪（合一新建 / 修改 / 归档 / 删除 / 提取任务）

    @MainActor
    private static func handleCreateThoughtWithMood(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let content = ((args["content"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let mood = (args["mood"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = parseStringArray(args["tags"])
        let finalContent = content.isEmpty ? localizedMoodFallback(mood ?? "okay") : content
        do {
            let repo = ThoughtRepository()
            let thought = try repo.create(content: finalContent, mood: mood, tags: tags)
            return applied(
                action: (args["action"] as? String) ?? "create_note",
                summary: "已记录想法与心情",
                extra: ["thought_id": thought.id.uuidString]
            )
        } catch {
            return errorOutput(action: "create_note", message: error.localizedDescription)
        }
    }

    /// 想法域写操作入口（修改 / 归档 / 删除 / 提取任务）。生产走主上下文仓库；
    /// 单测注入内存仓库，验证「不确认不落库、修改前原文进回收站」而不碰真实数据。
    @MainActor
    static func handleThoughtWrite(
        action: String,
        args: [String: Any],
        repository: ThoughtRepository
    ) -> ChatAgentToolExecutionOutput {
        switch action {
        case "update_note":
            return handleUpdateNote(args: args, repo: repository)
        case "archive_note":
            return handleArchiveNote(args: args, repo: repository)
        case "delete_note":
            return handleDeleteNote(args: args, repo: repository)
        case "extract_tasks_from_note":
            return handleExtractTasksFromNote(args: args, repo: repository)
        default:
            return errorOutput(action: action, message: "不支持的想法操作：\(action)")
        }
    }

    /// 改写想法（黄灯）：会覆盖用户亲手写下的内容，首次调用一律拦下、不落库，
    /// 由模型把「改哪一条、改成什么」原样转述给用户；用户确认后带 confirmed: true 再来才执行。
    /// 执行时修改前的原文进回收站（见 ThoughtRepository.updateKeepingPreviousVersionInRecycleBin）。
    @MainActor
    private static func handleUpdateNote(args: [String: Any], repo: ThoughtRepository) -> ChatAgentToolExecutionOutput {
        let kw = noteTargetKeyword(args)
        guard !kw.isEmpty else {
            return needsClarification(action: "update_note", message: "请告诉我要修改哪一条想法。")
        }
        // 传了空串视同不改（与改写前的口径一致）
        let newContent = (args["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newMood = (args["mood"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTags = parseStringArray(args["tags"])

        let thought: Thought
        switch matchSingleThought(keyword: kw, includeArchived: false, repo: repo) {
        case .notFound:
            return notFound(action: "update_note", message: "未找到包含「\(kw)」的想法。")
        case .ambiguous(let candidates):
            return noteTargetAmbiguous(action: "update_note", keyword: kw, candidates: candidates)
        case .matched(let matched):
            thought = matched
        }

        var changes: [String] = []
        if let newContent, !newContent.isEmpty {
            changes.append("正文改为「\(thoughtSnippet(newContent))」")
        }
        if let newMood, !newMood.isEmpty {
            changes.append("心情改为\(localizedMoodFallback(newMood))")
        }
        if !newTags.isEmpty {
            changes.append("标签改为 \(newTags.joined(separator: "、"))")
        }
        let title = thoughtSnippet(thought)
        guard !changes.isEmpty else {
            return needsClarification(action: "update_note", message: "请告诉我要把想法「\(title)」的哪些内容改成什么。")
        }

        let confirmed = (args["confirmed"] as? Bool) ?? false
        if !confirmed {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "yellow",
                    "action": "update_note",
                    "persisted": false,
                    "card_rendered": false,
                    "entity_id": thought.id.uuidString,
                    "target_title": title,
                    "changes": changes,
                    "message": "改写想法会覆盖原文，已拦下、尚未修改。请向用户确认：要把想法「\(title)」\(changes.joined(separator: "，"))吗？本轮只用文字确认，不要再次调用本操作；用户明确同意后，再携带 confirmed: true 重新调用，切勿声称已修改。",
                ])
            )
        }

        do {
            let (updated, _) = try repo.updateKeepingPreviousVersionInRecycleBin(
                thought.id,
                content: (newContent?.isEmpty == false) ? newContent : nil,
                mood: (newMood?.isEmpty == false) ? newMood : nil,
                tags: newTags.isEmpty ? nil : newTags
            )
            let receipt = ChatAgentActionReceiptPayload(
                kicker: "修改想法 · 原文在回收站",
                title: thoughtSnippet(updated),
                valueText: "已修改",
                valueStyle: .accent,
                targetDomain: .thought,
                entityId: updated.id.uuidString
            )
            return applied(
                action: "update_note",
                summary: "已修改想法「\(thoughtSnippet(updated))」：\(changes.joined(separator: "，"))（修改前的原文可在「设置 → 回收站」找回）",
                actionReceipt: receipt
            )
        } catch {
            return errorOutput(action: "update_note", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleArchiveNote(args: [String: Any], repo: ThoughtRepository) -> ChatAgentToolExecutionOutput {
        let kw = noteTargetKeyword(args)
        guard !kw.isEmpty else {
            return needsClarification(action: "archive_note", message: "请告诉我要归档哪一条想法。")
        }
        let thought: Thought
        switch matchSingleThought(keyword: kw, includeArchived: false, repo: repo) {
        case .notFound:
            return notFound(action: "archive_note", message: "未找到包含「\(kw)」的想法。")
        case .ambiguous(let candidates):
            return noteTargetAmbiguous(action: "archive_note", keyword: kw, candidates: candidates)
        case .matched(let matched):
            thought = matched
        }
        do {
            try repo.archive(thought.id)
            return applied(action: "archive_note", summary: "已归档这条想法")
        } catch {
            return errorOutput(action: "archive_note", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleDeleteNote(args: [String: Any], repo: ThoughtRepository) -> ChatAgentToolExecutionOutput {
        let kw = noteTargetKeyword(args)
        guard !kw.isEmpty else {
            return needsClarification(action: "delete_note", message: "请告诉我要删除哪一条想法。")
        }
        let thought: Thought
        switch matchSingleThought(keyword: kw, includeArchived: true, repo: repo) {
        case .notFound:
            return notFound(action: "delete_note", message: "未找到包含「\(kw)」的想法。", riskTier: "red")
        case .ambiguous(let candidates):
            return noteTargetAmbiguous(action: "delete_note", keyword: kw, candidates: candidates)
        case .matched(let matched):
            thought = matched
        }
        let confirmed = (args["confirmed"] as? Bool) ?? false
        if !confirmed {
            let danger = ChatAgentDangerConfirmPayload(
                actionKind: .deleteNote,
                kicker: "删除确认 · 想法",
                itemTitle: thoughtSnippet(thought),
                consequenceNote: "删除后 30 天内可在「设置 → 回收站」恢复。",
                entityId: thought.id.uuidString
            )
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "red",
                    "action": "delete_note",
                    "card_rendered": true,
                    "message": "已在下方展示删除确认卡，请简短引导用户在卡片上确认或取消。",
                ]),
                dangerConfirm: danger
            )
        }
        do {
            try repo.delete(thought.id)
            return applied(action: "delete_note", summary: "已删除这条想法（可在回收站恢复）")
        } catch {
            return errorOutput(action: "delete_note", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleExtractTasksFromNote(args: [String: Any], repo: ThoughtRepository) -> ChatAgentToolExecutionOutput {
        let kw = noteTargetKeyword(args)
        guard !kw.isEmpty else {
            return needsClarification(action: "extract_tasks_from_note", message: "请告诉我要从哪一条想法里提取任务。")
        }
        let thought: Thought
        switch matchSingleThought(keyword: kw, includeArchived: false, repo: repo) {
        case .notFound:
            return notFound(action: "extract_tasks_from_note", message: "未找到包含「\(kw)」的想法。")
        case .ambiguous(let candidates):
            return noteTargetAmbiguous(action: "extract_tasks_from_note", keyword: kw, candidates: candidates)
        case .matched(let matched):
            thought = matched
        }
        let taskTitle = ((args["target_title"] as? String) ?? (args["content"] as? String) ?? String(thought.content.prefix(40)))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let task = try TodoRepository.shared.createTask(
                title: taskTitle,
                sourceThought: thought,
                sourceTextSnippet: String(thought.content.prefix(100))
            )
            return applied(action: "extract_tasks_from_note", summary: "已从这条想法提取并创建任务「\(task.title)」")
        } catch {
            return errorOutput(action: "extract_tasks_from_note", message: error.localizedDescription)
        }
    }

    // MARK: - 纪念日进阶属性 / 删除 / 年轮

    @MainActor
    private static func applyAnniversaryAdvancedAttributes(item: Anniversary, args: [String: Any]) async -> [String] {
        var notes: [String] = []
        let reminderDays = parseInt(args["reminder_days_before"])
        let enableRem = (args["enable"] as? Bool) ?? (reminderDays != nil ? true : nil)
        let generateTask = args["generate_task"] as? Bool
        let isPinned = args["is_pinned"] as? Bool
        let noteText = (args["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawType = (args["anniversary_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let milestoneType: AnniversaryType? = (rawType == "里程碑" || rawType?.lowercased() == "milestone") ? .milestone : nil

        guard reminderDays != nil || enableRem != nil || generateTask != nil || isPinned != nil || (noteText?.isEmpty == false) || milestoneType != nil else {
            return []
        }
        do {
            try await AnniversaryRepository.shared.updateAnniversary(
                item,
                type: milestoneType,
                note: (noteText?.isEmpty == false) ? noteText : nil,
                isPinned: isPinned,
                reminderEnabled: enableRem,
                reminderDaysBefore: reminderDays.map { Int16(max(0, $0)) },
                generateTask: generateTask
            )
            if let enableRem { notes.append(enableRem ? "已开启提醒" : "已关闭提醒") }
            if let reminderDays { notes.append(reminderDays == 0 ? "当天提醒" : "提前 \(reminderDays) 天提醒") }
            if generateTask == true { notes.append("自动生成准备任务") }
            if let isPinned { notes.append(isPinned ? "已置顶" : "已取消置顶") }
        } catch {}
        return notes
    }

    @MainActor
    private static func handleDeleteAnniversary(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "delete_anniversary", message: "请告诉我要删除哪个纪念日。")
        }
        let repo = AnniversaryRepository.shared
        repo.setup()
        let all = repo.allAnniversaries()
        let lower = kw.lowercased()
        guard let target = all.first(where: { $0.title.lowercased() == lower })
                ?? all.first(where: { $0.title.lowercased().contains(lower) }) else {
            return notFound(action: "delete_anniversary", message: "未找到纪念日「\(kw)」。", riskTier: "red")
        }
        let confirmed = (args["confirmed"] as? Bool) ?? false
        if !confirmed {
            let danger = ChatAgentDangerConfirmPayload(
                actionKind: .deleteAnniversary,
                kicker: "删除确认 · 纪念日",
                itemTitle: target.title,
                consequenceNote: "删除后 30 天内可在「设置 → 回收站」恢复。",
                entityId: target.id.uuidString
            )
            return ChatAgentToolExecutionOutput(
                modelResultJSON: encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "red",
                    "action": "delete_anniversary",
                    "card_rendered": true,
                    "message": "已在下方展示删除确认卡，请简短引导用户在卡片上确认或取消。",
                ]),
                dangerConfirm: danger
            )
        }
        let title = target.title
        do {
            try await repo.softDeleteAnniversary(target)
            return applied(action: "delete_anniversary", summary: "已删除纪念日「\(title)」")
        } catch {
            return errorOutput(action: "delete_anniversary", message: error.localizedDescription)
        }
    }

    @MainActor
    private static func handleAddAnniversaryRing(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let kw = ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let text = ((args["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else {
            return needsClarification(action: "add_anniversary_ring", message: "请告诉我要给哪个纪念日写年轮记录。")
        }
        guard !text.isEmpty else {
            return needsClarification(action: "add_anniversary_ring", message: "请告诉我今年想留下的年轮文字内容。")
        }
        AnniversaryRepository.shared.setup()
        let all = AnniversaryRepository.shared.allAnniversaries()
        let lower = kw.lowercased()
        guard let target = all.first(where: { $0.title.lowercased() == lower })
                ?? all.first(where: { $0.title.lowercased().contains(lower) }) else {
            return notFound(action: "add_anniversary_ring", message: "未找到纪念日「\(kw)」。")
        }
        do {
            let cycle = Int16(max(1, target.currentCycleIndex() ?? 1))
            _ = try AnniversaryRingStore.shared.upsertRing(
                anniversaryId: target.id,
                cycleIndex: cycle,
                text: text,
                photoData: nil
            )
            return applied(action: "add_anniversary_ring", summary: "已为「\(target.title)」写下今年年轮留念")
        } catch {
            return errorOutput(action: "add_anniversary_ring", message: error.localizedDescription)
        }
    }

    // MARK: - 查找与字段映射辅助

    @MainActor
    private static func matchHabit(keyword: String, includePaused: Bool = false, includeArchived: Bool = false) -> Habit? {
        let repo = HabitRepository.shared
        repo.setup()
        let lower = keyword.lowercased()
        var pool = repo.activeHabits
        if includePaused { pool += repo.pausedHabits }
        if includeArchived { pool += repo.fetchArchivedHabits() }
        return pool.first(where: { $0.name.lowercased() == lower })
            ?? pool.first(where: { $0.name.lowercased().contains(lower) || lower.contains($0.name.lowercased()) })
    }

    @MainActor
    private static func matchGoal(keyword: String) -> Goal? {
        let goals = GoalRepository.shared.activeGoals()
        let lower = keyword.lowercased()
        return goals.first(where: { $0.title.lowercased() == lower })
            ?? goals.first(where: { $0.title.lowercased().contains(lower) || lower.contains($0.title.lowercased()) })
    }

    // MARK: - 想法定位（修改 / 归档 / 删除 / 提取任务共用）

    private enum ThoughtMatchResult {
        case matched(Thought)
        case ambiguous([Thought])
        case notFound
    }

    /// 想法域关键词定位，与任务域 matchSingleTask 同一套三态：任一层命中唯一才算定位，命中多条即歧义。
    /// 分层逐级收窄——首行等于关键词 → 正文包含关键词 → 仅标签名包含关键词；
    /// 正文有命中时不再看「只是标签同名」的想法，避免改错对象。
    ///
    /// 只认 AI 可见的想法：候选首行会回传给模型，口径必须与想法查询一致，私密想法不进 AI 通道。
    @MainActor
    private static func matchSingleThought(
        keyword: String,
        includeArchived: Bool,
        repo: ThoughtRepository
    ) -> ThoughtMatchResult {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let contains: (String?) -> Bool = { text in
            text?.range(of: keyword, options: options) != nil
        }
        let isTagMatch: (Thought) -> Bool = { thought in
            ((thought.tags as? Set<ThoughtTag>) ?? []).contains { contains($0.name) }
        }
        let resolve: ([Thought]) -> ThoughtMatchResult = { hits in
            switch hits.count {
            case 0: return .notFound
            case 1: return .matched(hits[0])
            default: return .ambiguous(hits)
            }
        }

        // search 命中「正文或标签名」；归档想法不进 search，删除时按同口径补进候选池
        var pool = (try? repo.search(query: keyword)) ?? []
        if includeArchived {
            pool += ((try? repo.fetchArchived()) ?? []).filter { contains($0.content) || isTagMatch($0) }
        }
        pool = ThoughtAIAudience.aiVisibleOnly(pool)

        let firstLineExact = pool.filter {
            ($0.firstLine ?? "").compare(keyword, options: options) == .orderedSame
        }
        if !firstLineExact.isEmpty { return resolve(firstLineExact) }
        let contentHits = pool.filter { contains($0.content) }
        if !contentHits.isEmpty { return resolve(contentHits) }
        return resolve(pool.filter(isTagMatch))
    }

    /// 想法域动作的定位关键词（target_keyword 优先，其次 title）
    private static func noteTargetKeyword(_ args: [String: Any]) -> String {
        ((args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 想法在对话里的展示摘要：首行摘要优先，没有则取正文首行
    @MainActor
    private static func thoughtSnippet(_ thought: Thought) -> String {
        thoughtSnippet(thought.firstLine ?? RichContentSerializer.firstLine(fromPlainText: thought.content))
    }

    /// 摘要截断：超过 40 字折成「前 40 字…」；无文字的想法给占位
    nonisolated private static func thoughtSnippet(_ text: String) -> String {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return "（无文字的想法）" }
        return source.count > 40 ? String(source.prefix(40)) + "…" : source
    }

    /// 想法域关键词命中多条：不猜是哪条，列出候选首行让用户指明（库内无任何变化）
    @MainActor
    private static func noteTargetAmbiguous(action: String, keyword: String, candidates: [Thought]) -> ChatAgentToolExecutionOutput {
        let titles = candidates.prefix(5).map { thoughtSnippet($0) }
        return needsClarification(
            action: action,
            message: "找到 \(candidates.count) 条想法都包含「\(keyword)」：\(titles.joined(separator: "、"))。请让用户说明是哪一条，切勿自行选择，也切勿声称已完成。",
            matchedTitles: titles
        )
    }

    nonisolated private static func parseHourMinute(_ raw: String?) -> (hour: Int, minute: Int)? {
        guard let raw else { return nil }
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count >= 2,
              let h = Int(parts[0]), (0...23).contains(h),
              let m = Int(parts[1]), (0...59).contains(m) else {
            return nil
        }
        return (h, m)
    }

    nonisolated static func buildManageLifeRecordsFields(action: String, args: [String: Any]) -> [String: String] {
        var fields: [String: String] = [:]
        // 上一轮已向用户确认过的习惯（调度器注入，见 ChatAgentLocalToolDispatcher）
        if let confirmedHabitID = args["confirmed_habit_id"] as? String, !confirmedHabitID.isEmpty {
            fields["confirmedHabitId"] = confirmedHabitID
        }
        if let title = args["title"] as? String, !title.isEmpty {
            fields["title"] = title
            fields["habitName"] = title
            if action == "log_metric_value", fields["targetHint"] == nil {
                fields["targetHint"] = title
            }
        }
        if let kw = (args["target_keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !kw.isEmpty {
            if fields["habitName"] == nil,
               action == "check_in_habit" || action == "log_metric_value" {
                fields["habitName"] = kw
            }
            if fields["targetHint"] == nil, action == "log_metric_value" {
                fields["targetHint"] = kw
            }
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
        if let unit = (args["unit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !unit.isEmpty {
            fields["unit"] = unit
        }
        if let numStr = formattedNumericString(args["value"]) {
            fields["weight"] = numStr
            fields["habitValue"] = numStr
            fields["value"] = numStr
            if action == "record_weight", fields["unit"] == nil {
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
        if (action == "create_anniversary" || action == "update_anniversary") {
            if let title = fields["title"] {
                fields["anniversaryTitle"] = title
            }
            if action == "update_anniversary" {
                fields["anniversaryKeyword"] = (args["target_keyword"] as? String) ?? fields["title"]
            }
        }
        if let goalTitle = args["goal_title"] as? String, !goalTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["goalTitle"] = goalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if (action == "update_goal" || action == "toggle_goal_visibility"),
                  let fallbackGoal = ((args["title"] as? String) ?? (args["target_keyword"] as? String))?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !fallbackGoal.isEmpty {
            fields["goalTitle"] = fallbackGoal
        }
        if let goalField = args["goal_field"] as? String, !goalField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["field"] = goalField.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let trimmed = formattedNumericString(args["goal_value"]) {
            fields["value"] = (fields["field"] == "deadline") ? normalizeRelativeDateToken(trimmed) : trimmed
        }
        if let targetTitle = args["target_title"] as? String, !targetTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = targetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            fields["taskTitle"] = trimmed
            fields["habitName"] = trimmed
            fields["targetHint"] = trimmed
        } else if action == "link_task_to_goal",
                  let fallbackTask = ((args["title"] as? String) ?? (args["target_keyword"] as? String))?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !fallbackTask.isEmpty {
            fields["taskTitle"] = fallbackTask
        }
        let tags = parseStringArray(args["tags"])
        if !tags.isEmpty {
            fields["tags"] = tags.joined(separator: ",")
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

    nonisolated static func convertHabitUnit(_ value: Double, from rawFrom: String, to rawTo: String) -> Double? {
        let f = rawFrom.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let t = rawTo.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if f == t { return value }
        // 体积（以 ml 为基准）
        let volToML: [String: Double] = ["ml": 1, "毫升": 1, "l": 1000, "升": 1000, "杯": 250]
        if let a = volToML[f], let b = volToML[t] { return value * a / b }
        // 质量（以 g 为基准）
        let massToG: [String: Double] = ["g": 1, "克": 1, "kg": 1000, "公斤": 1000, "千克": 1000, "斤": 500, "lb": 453.59237, "lbs": 453.59237, "磅": 453.59237]
        if let a = massToG[f], let b = massToG[t] { return value * a / b }
        // 长度（以 m 为基准）
        let lenToM: [String: Double] = ["m": 1, "米": 1, "km": 1000, "公里": 1000, "千米": 1000]
        if let a = lenToM[f], let b = lenToM[t] { return value * a / b }
        // 时长（以分钟为基准）
        let timeToMin: [String: Double] = ["min": 1, "分钟": 1, "分": 1, "h": 60, "hr": 60, "小时": 60, "个小时": 60]
        if let a = timeToMin[f], let b = timeToMin[t] { return value * a / b }
        return nil
    }

    nonisolated static func localizedMoodFallback(_ mood: String) -> String {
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
}
