//
//  HabitRepository+InteractionRebuild.swift
//  Holo
//
//  2026-10 习惯交互重构新增的仓库能力：带回执动作、三态编辑、
//  归档查询、投影批量取数。仅主 App target 编译（Holo/ 同步组），
//  不进小组件 target——小组件不依赖展示层类型。
//

import Foundation
import CoreData
import os.log

extension HabitRepository {

    // MARK: - 带回执动作（2026-10 重构：协调器专用，旧 API 不动）
    // 保存失败时做「本操作范围」的内存恢复：新插入对象删除、翻转字段还原，
    // 绝不全局 rollback 共享 context（会抹掉其他模块待保存数据）。

    /// 打卡回执数据
    struct CheckInReceiptData {
        let recordId: UUID
        let previousState: Bool
        let newState: Bool
    }

    /// 带回执路径的打卡埋点（2026-11-08 断线修复）：本文件写入路径不走主文件老 API，
    /// 此前漏发埋点通知导致每日看板等新 UI 的打卡全部漏记（生产库 habit_checkin 为零）。
    /// 语义与老 API 对齐：仅成功完成记事件，撤销打卡不记
    private func postCheckinAnalytics(kind: String, to completed: Bool, source: String) {
        guard completed else { return }
        NotificationCenter.default.post(
            name: .holoHabitCheckinDidRecord,
            object: nil,
            userInfo: ["kind": kind, "source": source]
        )
    }

    /// 打卡（返回回执；幂等复用既有取消态行，保持一天一条数据形态）
    func performCheckInReceipt(habitId: UUID, note: String? = nil, analyticsSource: String = "manual") throws -> CheckInReceiptData {
        if !isReady { setup() }
        guard let habit = findHabit(by: habitId) else { throw HabitError.notFound }
        guard habit.isCheckInType else { throw HabitError.invalidData }
        guard !habit.isPaused else { throw HabitError.habitIsPaused }

        if let existing = findTodayCheckInRecord(for: habit) {
            let previous = existing.isCompleted
            let oldNote = existing.note
            let oldDate = existing.date
            existing.isCompleted.toggle()
            if existing.isCompleted {
                if !existing.isRetroactive && existing.date > Date() {
                    existing.date = Date()
                }
                if let note, !note.isEmpty {
                    existing.note = note
                }
            }
            do {
                try context.save()
            } catch {
                existing.isCompleted = previous
                existing.note = oldNote
                existing.date = oldDate
                throw error
            }
            notifyDataChange(habitId: habit.id)
            postCheckinAnalytics(kind: "check", to: existing.isCompleted, source: analyticsSource)
            return CheckInReceiptData(recordId: existing.id, previousState: previous, newState: existing.isCompleted)
        }

        let record = HabitRecord.createCheckIn(in: context, habit: habit, isCompleted: true, note: note)
        do {
            try context.save()
        } catch {
            context.delete(record)
            throw error
        }
        notifyDataChange(habitId: habit.id)
        postCheckinAnalytics(kind: "check", to: true, source: analyticsSource)
        return CheckInReceiptData(recordId: record.id, previousState: false, newState: true)
    }

    /// 新增数值记录（调用方负责值合法性校验）
    func performAddNumericReceipt(habitId: UUID, value: Double, note: String? = nil, analyticsSource: String = "manual") throws -> UUID {
        if !isReady { setup() }
        guard let habit = findHabit(by: habitId) else { throw HabitError.notFound }
        guard habit.isNumericType else { throw HabitError.invalidData }
        guard !habit.isPaused else { throw HabitError.habitIsPaused }
        guard value.isFinite else { throw HabitError.invalidData }

        let record = HabitRecord.createNumeric(in: context, habit: habit, value: value, note: note)
        do {
            try context.save()
        } catch {
            context.delete(record)
            throw error
        }
        notifyDataChange(habitId: habit.id)
        postCheckinAnalytics(kind: "numeric", to: true, source: analyticsSource)
        return record.id
    }

    // MARK: - 三态编辑（2026-10 重构：nil=不更新 无法表达「清除」，方案 §12.4）

    /// 完整编辑意图提交：基础字段 + 三态可清除字段 + 目标关系，一项用户意图一次事务。
    /// 保存失败时恢复本操作涉及的全部字段（scoped），草稿由 UI 保留重试。
    func applyHabitEdits(habitId: UUID, payload: HabitEditPayload) throws {
        if !isReady { setup() }
        guard let habit = findHabit(by: habitId) else { throw HabitError.notFound }

        // 原值快照（值类型，scoped 恢复用）
        let oName = habit.name
        let oIcon = habit.icon
        let oColor = habit.color
        let oType = habit.type
        let oFrequency = habit.frequency
        let oAggregation = habit.aggregationType
        let oCumulativeStartDay = habit.cumulativeStartDay
        let oFolderID = habit.folderID
        let oPrefersQuantity = habit.prefersQuantityInput
        let oTargetCount = habit.targetCount
        let oTargetValue = habit.targetValue
        let oUnit = habit.unit
        let oDescription = habit.habitDescription
        let oIsBad = habit.isBadHabit
        let oReminderMode = habit.habitReminderMode
        let oReminderTime = habit.reminderTime
        let oDayEndTime = habit.dayEndTime
        let oGoal = habit.goal

        func restore() {
            habit.name = oName
            habit.icon = oIcon
            habit.color = oColor
            habit.type = oType
            habit.frequency = oFrequency
            habit.aggregationType = oAggregation
            habit.cumulativeStartDay = oCumulativeStartDay
            habit.folderID = oFolderID
            habit.prefersQuantityInput = oPrefersQuantity
            habit.targetCount = oTargetCount
            habit.targetValue = oTargetValue
            habit.unit = oUnit
            habit.habitDescription = oDescription
            habit.isBadHabit = oIsBad
            habit.habitReminderMode = oReminderMode
            habit.reminderTime = oReminderTime
            habit.dayEndTime = oDayEndTime
            habit.goal = oGoal
        }

        let trimmedName = payload.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw HabitError.invalidData }
        switch payload.unit {
        case .keep: break
        case .set(let unit): try validateStorageUnitChange(for: habit, to: unit)
        case .clear: try validateStorageUnitChange(for: habit, to: nil)
        }
        if case .set(let id) = payload.folderID { try validateHabitFolder(id) }
        let requestedGoal: Goal?
        if case .set(let goalID?) = payload.goalId {
            let request = Goal.fetchRequest()
            request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", goalID as CVarArg)
            request.fetchLimit = 1
            guard let goal = try context.fetch(request).first else { throw HabitError.notFound }
            requestedGoal = goal
        } else {
            requestedGoal = nil
        }

        let typeChanged = payload.type.rawValue != habit.type
        let aggregationChanged = payload.aggregationType != habit.configuredAggregationType
        if typeChanged || aggregationChanged {
            if !typeChanged, habit.isNumericType, payload.aggregationType == .sum,
               hasRecordedMeasurement(for: habit) {
                let dayEndMinutes = payload.dayEndTime.hour * 60 + payload.dayEndTime.minute
                // 保留旧版能识别的测量配置，升级版从生效日使用累计。
                habit.cumulativeStartDay = habit.nextCumulativeDay(dayEndMinutes: dayEndMinutes)
            } else {
                habit.habitAggregationType = payload.aggregationType
                habit.cumulativeStartDay = nil
            }
        }
        habit.name = trimmedName
        habit.icon = payload.icon
        habit.color = payload.color
        habit.frequency = payload.frequency.rawValue
        habit.isBadHabit = payload.isBadHabit
        habit.habitReminderMode = payload.reminderMode
        habit.reminderTime = payload.reminderTime
        habit.dayEndTime = payload.dayEndTime
        if typeChanged {
            habit.type = payload.type.rawValue
            bridgeRecordsForTypeChange(habit, to: payload.type)
        }

        switch payload.targetCount {
        case .keep: break
        case .set(let value): habit.targetCount = NSNumber(value: value)
        case .clear: habit.targetCount = nil
        }
        switch payload.targetValue {
        case .keep: break
        case .set(let value): habit.targetValue = NSNumber(value: value)
        case .clear: habit.targetValue = nil
        }
        switch payload.unit {
        case .keep: break
        case .set(let value): habit.unit = value
        case .clear: habit.unit = nil
        }
        switch payload.habitDescription {
        case .keep: break
        case .set(let value): habit.habitDescription = Habit.normalizedDescription(value)
        case .clear: habit.habitDescription = nil
        }
        switch payload.folderID {
        case .keep: break
        case .set(let id): habit.folderID = id
        case .clear: habit.folderID = nil
        }
        switch payload.prefersQuantityInput {
        case .keep: break
        case .set(let enabled): habit.prefersQuantityInput = NSNumber(value: enabled)
        case .clear: habit.prefersQuantityInput = nil
        }
        switch payload.goalId {
        case .keep: break
        case .set: habit.goal = requestedGoal
        case .clear: habit.goal = nil
        }

        habit.updatedAt = Date()

        do {
            try context.save()
        } catch {
            restore()
            throw error
        }
        loadActiveHabits()
        notifyDataChange(habitId: habit.id)
    }

    // MARK: - 归档与投影取数（2026-10 重构）

    /// 通过 ID 取消归档（管理页；归档时保留的暂停状态不动，§6.1）
    func unarchiveHabitById(_ habitId: UUID) throws {
        if !isReady { setup() }
        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@ AND deletedAt == nil", habitId as CVarArg)
        request.fetchLimit = 1
        guard let habit = try context.fetch(request).first else { return }
        habit.isArchived = false
        habit.updatedAt = Date()
        try context.save()
        loadActiveHabits()
        notifyDataChange(habitId: habit.id)
    }

    /// 已归档习惯（管理页「已归档」分组；软删排除）
    func fetchArchivedHabits() -> [Habit] {
        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "isArchived == YES AND deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]
        return Self.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 一次性取全部有效习惯的记录值（投影底座；固定 1 次 fetch，不随习惯数增长）
    func allRecordFacts() -> [HabitRecordFact] {
        (try? tryAllRecordFacts()) ?? []
    }

    /// 同 allRecordFacts，但查询失败可报告（V2 回顾不能用「空数组」冒充「从未记录」，§10）
    func tryAllRecordFacts() throws -> [HabitRecordFact] {
        let request = HabitRecord.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]

        return try context.fetch(request).map { record in
            HabitRecordFact(
                id: record.id,
                habitId: record.habitId,
                date: record.date,
                isCompleted: record.isCompleted,
                value: record.valueDouble,
                isRetroactive: record.isRetroactive,
                recordedAt: record.isRetroactive ? record.createdAt : record.date
            )
        }
    }

    /// 仅取单个习惯的有效记录（单习惯打卡/计数增量刷新用，避免全库扫描）
    func tryRecordFacts(for habitId: UUID) throws -> [HabitRecordFact] {
        let request = HabitRecord.fetchRequest()
        request.predicate = NSPredicate(format: "habitId == %@ AND deletedAt == nil", habitId as CVarArg)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]

        return try context.fetch(request).map { record in
            HabitRecordFact(
                id: record.id,
                habitId: record.habitId,
                date: record.date,
                isCompleted: record.isCompleted,
                value: record.valueDouble,
                isRetroactive: record.isRetroactive,
                recordedAt: record.isRetroactive ? record.createdAt : record.date
            )
        }
    }

    /// 指定习惯集合的暂停窗口（解码一次，投影判定复用）
    func pauseWindowsByIds(_ ids: [UUID]) -> [UUID: [HabitPauseWindow]] {
        var result: [UUID: [HabitPauseWindow]] = [:]
        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "id IN %@ AND deletedAt == nil", ids as NSArray)
        for habit in (try? context.fetch(request)) ?? [] {
            result[habit.id] = habit.pauseWindows
        }
        return result
    }

    /// 全部未删除习惯的每日结算时间（投影底座按它把记录平移到各习惯的日界坐标）。
    /// 习惯表很小，一次全取比按 id 分批更省事，归档习惯的历史痕迹也同口径。
    func dayEndMinutesByHabit() -> [UUID: Int] {
        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        var result: [UUID: Int] = [:]
        for habit in (try? context.fetch(request)) ?? [] where habit.hasCustomDayEnd {
            result[habit.id] = habit.dayEndMinutes
        }
        return result
    }

    /// V2 回顾的默认集合：全部未删除习惯（active + paused + archived），主排序。
    /// 历史记录不随当前生命周期隐去（§6.2）。
    func fetchAllHabitsForReview() -> [Habit] {
        let request = Habit.fetchRequest()
        request.predicate = NSPredicate(format: "deletedAt == nil")
        request.sortDescriptors = [NSSortDescriptor(key: "sortOrder", ascending: true)]
        return Self.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 今天列表排序落库（拖拽/排序弹层共用，2026-10-07）：
    /// 只重排参与集合的相对顺序，未参与习惯（暂停/归档/被筛选隐藏）位置不变
    /// （穿插合并见 HabitOrderMerge）。入参 = 参与习惯按用户感知顺序排列的 id
    /// （今天页=每日组+周月组拼接）。
    func persistTodayOrder(_ orderedActiveIds: [UUID]) throws {
        if !isReady { setup() }
        let all = fetchAllHabitsForReview()
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let mergedIds = HabitOrderMerge.interleaveActive(
            allIds: all.map(\.id),
            newActiveOrder: orderedActiveIds
        )
        let reordered = mergedIds.compactMap { byId[$0] }
        try updateHabitOrder(reordered)
    }
}
