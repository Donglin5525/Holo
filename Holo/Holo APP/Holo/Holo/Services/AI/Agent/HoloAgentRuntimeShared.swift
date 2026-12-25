//
//  HoloAgentRuntimeShared.swift
//  Holo
//
//  HoloAI Agent V3.1 — Task 5.1 接线：App 生命周期共享入口
//  为 HoloApp scenePhase（5.1）与后续 ChatViewModel（6.2）提供单一 runtime / 续跑管理器。
//  仅在 HoloAIFeatureFlags.agentRuntimeEnabled 开启时被访问；产品默认开启。
//

import Foundation

struct HoloDefaultCrossDomainDataSource: HoloCrossDomainDataSource, HoloDynamicRowDataSource {
    func rows(source: String, timeRange: HoloAgentTimeRange?) async -> [HoloQueryRow] {
        let historicalRange = HoloAgentHistoricalTimePolicy.resolve(timeRange)
        guard !historicalRange.isEntirelyFuture else { return [] }
        let timeRange = historicalRange.effectiveRange
        let healthKind: HoloHealthMetricKind? = switch source {
        case "health.steps": .steps
        case "health.stand": .stand
        case "health.activity": .activity
        default: nil
        }
        if source == "health.sleep" {
            // 睡眠行走富字段行构造器：与目录承诺的字段身份证对齐
            // （阶段/效率/入睡起床/中断…），云端快照与本地动态查询同源同结构。
            return await HoloDefaultHealthDataSource()
                .sleepRecords(timeRange: timeRange)
                .map { HoloHealthTool.sleepQueryRow($0) }
        }
        if source == "health.activity_pattern" {
            return await HoloDefaultHealthDataSource()
                .activityPatternRecords(timeRange: timeRange)
                .map { HoloHealthTool.activityPatternQueryRow($0) }
        }
        if source == "health.workout" {
            // 运动会话（一行=一次训练）：会话级明细进云端快照与本地动态查询
            return await HoloDefaultHealthDataSource()
                .workoutSessionRecords(timeRange: timeRange)
                .map { HoloHealthTool.workoutSessionQueryRow($0) }
        }
        if source == "health.energy" {
            // 目录早已注册、此前 rows() 缺分发导致云端快照恒空——此处补齐断点
            return await HoloDefaultHealthDataSource()
                .energyRecords(timeRange: timeRange)
                .filter { $0.value > 0 }
                .map { HoloHealthTool.scalarDailyQueryRow($0, source: "health.energy", label: "活动能量") }
        }
        if source == "health.distance" {
            return await HoloDefaultHealthDataSource()
                .distanceRecords(timeRange: timeRange)
                .filter { $0.value > 0 }
                .map { HoloHealthTool.scalarDailyQueryRow($0, source: "health.distance", label: "步行距离") }
        }
        if source == "health.vitals" {
            return await HoloDefaultHealthDataSource()
                .vitalsRecords(timeRange: timeRange)
                .map { HoloHealthTool.vitalsQueryRow($0) }
        }
        if let kind = healthKind {
            return await HoloDefaultHealthDataSource()
                .dailyRecords(for: kind, timeRange: timeRange)
                .filter { $0.value > 0 }
                .map { HoloHealthTool.queryRow($0, kind: kind) }
        }
        if source == "finance.transactions" {
            return await HoloDefaultFinanceDataSource().queryRows(timeRange: timeRange, parameters: [:])
        }
        if source == "finance.line_items" {
            return await HoloDefaultFinanceDataSource().queryLineItemRows(timeRange: timeRange, parameters: [:])
        }
        if source == "habit.daily" {
            let habits = await HoloDefaultHabitDataSource().habits(timeRange: timeRange)
            let calendar = Calendar.current
            let end = timeRange?.end ?? Date()
            // Agent 时间范围统一为 [start, end)，dailyCounts 的 dayOffset=0 对应 end 前一天。
            let exclusiveEnd = calendar.startOfDay(for: end)
            let anchorDay = calendar.date(byAdding: .day, value: -1, to: exclusiveEnd)
                ?? calendar.startOfDay(for: Date())
            return habits.flatMap { habit -> [HoloQueryRow] in
                // 整窗内一次记录都没有的休眠习惯不发射每日 0 行，避免重度多习惯用户撑爆 2000 行截断线
                guard habit.dailyCounts.contains(where: { $0.count > 0 }) else { return [] }
                let unitText = habit.unit?.isEmpty == false ? habit.unit! : "次"
                // 行级携带判定口径：goal（每日目标/上限）+ type（check/count/measure）+ unit，
                // AI 统计完成天数靠 value≥goal（负向 ≤goal），而不是数行数
                let habitType = habit.isMeasureType ? "measure" : (habit.unit == nil ? "check" : "count")
                return habit.dailyCounts.compactMap { count -> HoloQueryRow? in
                    // 测量型习惯（体重/体脂）：未记录日 count==0 是缺失值而非真实测量，
                    // 若发射会污染 average/trend（如全年体重平均被 ~330 个 0 稀释到 ≈0）。
                    // 打卡/计数型：count==0 表示"今天没做"，是真实语义，必须保留。
                    if habit.isMeasureType, count.count == 0 { return nil }
                    guard let date = calendar.date(byAdding: .day, value: -count.dayOffset, to: anchorDay) else { return nil }
                    // 后补条数 >0 时行级标注，让 AI 知道该日含事后补录的记录（行为真实，仅记录时间靠后）
                    let retroCount = count.retroactiveCount ?? 0
                    var fields: [String: HoloQueryValue] = [
                        "date": .date(date),
                        "value": .number(count.count),
                        "habit": .text(habit.name),
                        "polarity": .text(habit.polarity.rawValue),
                        "type": .text(habitType)
                    ]
                    if let goal = habit.dailyGoal { fields["goal"] = .number(goal) }
                    if let unit = habit.unit, !unit.isEmpty { fields["unit"] = .text(unit) }
                    if retroCount > 0 { fields["retroactiveCount"] = .number(Double(retroCount)) }
                    // 自定义结算时间的习惯行级标注：date 已按它归属，AI 不得按打卡时刻重新切天
                    if let cutoff = habit.dayCutoff { fields["dayCutoff"] = .text(cutoff) }
                    let excerptSuffix = retroCount > 0 ? "（其中 \(retroCount) 次后补）" : ""
                    return HoloQueryRow(
                        id: "\(habit.id)-d\(count.dayOffset)",
                        occurredAt: date,
                        fields: fields,
                        excerpt: "\(habit.name) \(count.count) \(unitText)\(excerptSuffix)"
                    )
                }
            }
        }
        if source == "task.daily" {
            return await Self.taskRows(timeRange: timeRange)
        }
        if source == "goal.progress.daily" {
            return await Self.goalProgressRows(timeRange: timeRange)
        }
        if source == "thought.daily" {
            let snapshot = await HoloDefaultThoughtDataSource().snapshot(timeRange: timeRange)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            return snapshot.dailyCounts.compactMap { key, count in
                guard let date = formatter.date(from: key) else { return nil }
                return HoloQueryRow(
                    id: "thought-day-\(key)", occurredAt: date,
                    fields: ["date": .date(date), "value": .number(Double(count))],
                    excerpt: "想法 \(count) 条"
                )
            }
        }
        if source == "memory.entries" {
            let dataSource = await MainActor.run { HoloDefaultMemoryDataSource() }
            let records = await dataSource.queryRecords(
                question: "查询近期与长期记忆",
                currentStateOnly: false
            )
            return records.compactMap { record in
                guard let date = record.occurredAt, Self.contains(date, in: timeRange) else { return nil }
                return HoloQueryRow(
                    id: record.id,
                    occurredAt: date,
                    fields: [
                        "date": .date(date),
                        "kind": .text(record.persistenceClass.rawValue),
                        "title": .text(record.title),
                        "summary": .text(record.summary),
                        "value": .number(1)
                    ],
                    excerpt: "\(record.title)：\(record.summary)"
                )
            }
        }
        if source == "insight.records" {
            return await HoloDefaultInsightDataSource().recentInsights(limit: 50).compactMap { record in
                guard Self.contains(record.generatedAt, in: timeRange) else { return nil }
                return HoloQueryRow(
                    id: record.id.uuidString, occurredAt: record.generatedAt,
                    fields: [
                        "date": .date(record.generatedAt), "periodType": .text(record.periodType), "status": .text(record.status),
                        "title": .text(record.title), "summary": .text(record.summary), "value": .number(1)
                    ],
                    excerpt: "\(record.title)：\(record.summary)"
                )
            }
        }
        if source == "profile.items" {
            guard let profile = await HoloDefaultProfileDataSource().snapshot() else { return [] }
            let now = Date()
            let optionalItems: [(String, String?)] = [
                ("preferredName", profile.preferredName), ("language", profile.language), ("timezone", profile.timezone),
                ("city", profile.city), ("profession", profile.profession)
            ]
            var items: [(String, String)] = optionalItems.compactMap { key, value in value.map { (key, $0) } }
            items += profile.communicationStyle.map { ("communicationStyle", $0) }
            items += profile.currentFocus.map { ("currentFocus", $0) }
            items += profile.lifeContext.map { ("lifeContext", $0) }
            items += profile.healthHabitContext.map { ("healthHabitContext", $0) }
            items += profile.sensitiveBoundaries.map { ("sensitiveBoundary", $0) }
            return items.enumerated().map { index, item in
                HoloQueryRow(
                    id: "profile-\(item.0)-\(index)", occurredAt: now,
                    fields: ["date": .date(now), "category": .text(item.0), "valueText": .text(item.1), "value": .number(1)],
                    excerpt: "\(item.0)：\(item.1)"
                )
            }
        }
        if source == "anniversary.events" {
            // 纪念日是「下一次发生」语义的少量固定事件，不按历史时间窗过滤（过滤会丢未来事件）
            return await HoloDefaultAnniversaryDataSource().activeAnniversaries().map { record in
                HoloQueryRow(
                    id: "anniversary-\(record.id.uuidString)",
                    occurredAt: record.nextDate,
                    fields: [
                        "date": .date(record.nextDate),
                        "title": .text(record.title),
                        "daysUntil": .number(Double(record.daysUntil)),
                        "repeatYearly": .text(record.repeatYearly ? "true" : "false")
                    ],
                    excerpt: "\(record.title)：\(record.daysUntil) 天后"
                )
            }
        }
        if source == "conversation.metadata" {
            return await HoloDefaultConversationDataSource().recentRecords(limit: 200).compactMap { record in
                guard Self.contains(record.timestamp, in: timeRange) else { return nil }
                return HoloQueryRow(
                    id: "conversation-\(Int(record.timestamp.timeIntervalSince1970))-\(record.role)", occurredAt: record.timestamp,
                    fields: ["date": .date(record.timestamp), "role": .text(record.role), "intent": .text(record.intent ?? "unknown"), "value": .number(1)],
                    excerpt: "\(record.role) · \(record.intent ?? "unknown")"
                )
            }
        }
        if source == "project.items" {
            let snapshot = await HoloDefaultProjectDataSource().snapshot()
            return snapshot.projects.map { item in
                let occurredAt = item.nextOccurrenceDate ?? item.startDate
                var fields: [String: HoloQueryValue] = [
                    "date": .date(occurredAt),
                    "name": .text(item.name),
                    "kind": .text(item.kind),
                    "amount": .number(item.amount),
                    "isPaused": .boolean(item.isPaused)
                ]
                if let freq = item.frequency, !freq.isEmpty { fields["frequency"] = .text(freq) }
                if let monthly = item.monthlyCommitment { fields["monthlyCommitment"] = .number(monthly) }
                if let daily = item.dailyCost { fields["dailyCost"] = .number(daily) }
                let detail = item.monthlyCommitment.map { String(format: "月均 ¥%.0f", $0) }
                    ?? item.dailyCost.map { String(format: "日均 ¥%.1f", $0) }
                    ?? String(format: "¥%.0f", item.amount)
                return HoloQueryRow(
                    id: "project-\(item.id.uuidString)",
                    occurredAt: occurredAt,
                    fields: fields,
                    excerpt: "\(item.name)（\(detail)\(item.isPaused ? "·已暂停" : "")）"
                )
            }
        }
        if source == "schedule.events" {
            // 成本护栏：日程只拉近 30 天 + 未来 14 天（共 44 天），上限 200 条；未授权返回空
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            let windowStart = calendar.date(byAdding: .day, value: -30, to: today) ?? today
            guard let events = await HoloDefaultScheduleDataSource().events(from: windowStart, days: 44),
                  !events.isEmpty else {
                return []
            }
            let sorted = events.sorted { $0.start > $1.start }.prefix(200)
            return sorted.enumerated().map { index, event in
                HoloQueryRow(
                    id: "schedule-\(Int(event.start.timeIntervalSince1970))-\(index)",
                    occurredAt: event.start,
                    fields: [
                        "date": .date(event.start),
                        "title": .text(event.title),
                        "durationMinutes": .number(Double(event.durationMinutes)),
                        "isAllDay": .boolean(event.isAllDay),
                        "calendar": .text(event.calendarTitle)
                    ],
                    excerpt: "\(event.title)（\(event.isAllDay ? "全天" : "\(event.durationMinutes) 分钟")）"
                )
            }
        }
        if source == "matter.active" {
            let snapshot = await HoloDefaultMatterDataSource().activeSnapshot(limit: 30)
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            return snapshot.activeMatters.map { item in
                let anchorDate = item.targetDate ?? item.updatedAt
                var fields: [String: HoloQueryValue] = [
                    "date": .date(anchorDate),
                    "title": .text(item.title),
                    "openLoopCount": .number(Double(item.openLoopCount)),
                    "waitingCount": .number(Double(item.waitingLoopCount))
                ]
                if let phase = item.phase, !phase.isEmpty { fields["phase"] = .text(phase) }
                if let typeLabel = item.typeLabel, !typeLabel.isEmpty { fields["typeLabel"] = .text(typeLabel) }
                if let targetDate = item.targetDate {
                    let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: targetDate)).day ?? 0
                    fields["daysUntilTarget"] = .number(Double(days))
                }
                return HoloQueryRow(
                    id: "matter-\(item.id.uuidString)",
                    occurredAt: anchorDate,
                    fields: fields,
                    excerpt: "\(item.title)（未闭环 \(item.openLoopCount) 项，等待 \(item.waitingLoopCount) 项）"
                )
            }
        }
        return []
    }

    private static func contains(_ date: Date, in range: HoloAgentTimeRange?) -> Bool {
        guard let range else { return true }
        if let start = range.start, date < start { return false }
        if let end = range.end, date >= end { return false }
        return true
    }

    private static func taskRows(timeRange: HoloAgentTimeRange?) async -> [HoloQueryRow] {
        let (start, end, days) = dayRange(timeRange)
        return await MainActor.run {
            let tasks = TodoRepository.shared.getTasks(completedFrom: start, completedTo: end)
            let calendar = Calendar.current
            let grouped = Dictionary(grouping: tasks) { task in
                calendar.startOfDay(for: task.completedAt ?? start)
            }
            return days.map { day in
                let records = grouped[day] ?? []
                let sourceIDs = records.map { $0.id.uuidString }
                return HoloQueryRow(
                    id: sourceIDs.isEmpty ? "task-day-\(Int(day.timeIntervalSince1970))" : sourceIDs.joined(separator: ","),
                    occurredAt: day,
                    fields: [
                        "date": .date(day),
                        "value": .number(Double(records.count)),
                        "highPriorityValue": .number(Double(records.filter { $0.priority >= 2 }.count))
                    ],
                    excerpt: "完成任务 \(records.count) 个，其中高优 \(records.filter { $0.priority >= 2 }.count) 个"
                )
            }
        }
    }

    private static func goalProgressRows(timeRange: HoloAgentTimeRange?) async -> [HoloQueryRow] {
        let (_, _, days) = dayRange(timeRange)
        // 主线程只取一次值快照（目标创建时间 + 关联任务的创建/完成时间），
        // 逐日 × 逐目标的嵌套计算放后台——跨年查询时这段循环最坏 366 天 × 20 目标，
        // 此前整个跑在 MainActor.run 里，是跨域分析期间主线程的长阻塞块之一。
        let snapshots: [(goalID: UUID, createdAt: Date, tasks: [(id: UUID, createdAt: Date, completedAt: Date?)])] =
            await MainActor.run {
                GoalRepository.shared.activeGoalsForAI(limit: 20).map { goal in
                    (goal.id, goal.createdAt, goal.sortedTasks.map { ($0.id, $0.createdAt, $0.completedAt) })
                }
            }
        let calendar = Calendar.current
        return days.compactMap { day in
            let nextDay = calendar.date(byAdding: .day, value: 1, to: day) ?? day
            let progress = snapshots.compactMap { goal -> (Double, [String])? in
                guard goal.createdAt < nextDay else { return nil }
                let availableTasks = goal.tasks.filter { $0.createdAt < nextDay }
                guard !availableTasks.isEmpty else { return nil }
                let completed = availableTasks.filter { task in
                    guard let completedAt = task.completedAt else { return false }
                    return completedAt < nextDay
                }
                return (
                    Double(completed.count) / Double(availableTasks.count) * 100,
                    [goal.goalID.uuidString] + completed.map { $0.id.uuidString }
                )
            }
            guard !progress.isEmpty else { return nil }
            let value = progress.map(\.0).reduce(0, +) / Double(progress.count)
            let sourceIDs = progress.flatMap(\.1)
            return HoloQueryRow(
                id: sourceIDs.joined(separator: ","),
                occurredAt: day,
                fields: ["date": .date(day), "value": .number(value)],
                excerpt: "活跃目标关联任务平均完成进度 \(String(format: "%.1f", value))%"
            )
        }
    }

    private static func dayRange(_ timeRange: HoloAgentTimeRange?) -> (start: Date, end: Date, days: [Date]) {
        let calendar = Calendar.current
        let historicalRange = HoloAgentHistoricalTimePolicy.resolve(timeRange)
        let effectiveRange = historicalRange.effectiveRange
        let end = effectiveRange?.end ?? Date()
        let start = effectiveRange?.start ?? (calendar.date(byAdding: .day, value: -13, to: end) ?? end)
        var days: [Date] = []
        var cursor = calendar.startOfDay(for: start)
        while cursor < end, days.count < 366 {
            days.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return (start, end, days)
    }
}

extension HoloLocalAgentRuntime {
    /// 全 App 共享的生产 Agent runtime（真实后端 LLM + Memory 工具）。
    /// 同时服务后台续跑（Phase 5.1）与对话深度分析（Phase 6.2）。
    /// 生产 dataSource 已覆盖 11 类用户数据域 + 5 类反馈/引用/项目/跨域/探查工具。
    /// 生产装配放此处（而非 Factory），避免 standalone test 拉 Factory 时引入后端重依赖。
    @MainActor
    static let shared: HoloLocalAgentRuntime = {
        let jobStore = HoloAgentJobStore()
        let checkpointStore = HoloAgentCheckpointStore()
        let resultStore = HoloAgentResultStore()
        let ledger = HoloEvidenceLedger()
        let persistence = HoloAgentPersistenceManager(
            evidenceLedger: ledger,
            checkpointStore: checkpointStore,
            jobStore: jobStore,
            resultStore: resultStore
        )
        let provider = HoloBackendAIProvider(baseURL: HoloBackendEnvironment.baseURL)
        let llmClient = HoloAgentLLMClient(provider: provider)
        let dynamicDataSource = HoloDefaultCrossDomainDataSource()
        let productionTools: [HoloDataTool] = [
            HoloDynamicToolDecorator(base: HoloMemoryTool(dataSource: HoloDefaultMemoryDataSource()), catalog: HoloAgentDynamicCatalogs.memory, dataSource: dynamicDataSource),
            HoloDynamicToolDecorator(base: HoloHabitTool(dataSource: HoloDefaultHabitDataSource()), catalog: HoloAgentDynamicCatalogs.habit, dataSource: dynamicDataSource),
            HoloHealthTool(dataSource: HoloDefaultHealthDataSource()),
            HoloFinanceTool(dataSource: HoloDefaultFinanceDataSource()),
            HoloDynamicToolDecorator(base: HoloGoalTool(dataSource: HoloDefaultGoalDataSource()), catalog: HoloAgentDynamicCatalogs.goal, dataSource: dynamicDataSource),
            HoloDynamicToolDecorator(base: HoloThoughtTool(dataSource: HoloDefaultThoughtDataSource()), catalog: HoloAgentDynamicCatalogs.thought, dataSource: dynamicDataSource),
            HoloDynamicToolDecorator(base: HoloTaskTool(dataSource: HoloDefaultTaskDataSource()), catalog: HoloAgentDynamicCatalogs.task, dataSource: dynamicDataSource),
            HoloDynamicToolDecorator(base: HoloProfileTool(dataSource: HoloDefaultProfileDataSource()), catalog: HoloAgentDynamicCatalogs.profile, dataSource: dynamicDataSource),
            HoloDynamicToolDecorator(base: HoloConversationTool(dataSource: HoloDefaultConversationDataSource()), catalog: HoloAgentDynamicCatalogs.conversation, dataSource: dynamicDataSource),
            HoloDynamicToolDecorator(base: HoloAnniversaryTool(dataSource: HoloDefaultAnniversaryDataSource()), catalog: HoloAgentDynamicCatalogs.anniversary, dataSource: dynamicDataSource),
            HoloDynamicToolDecorator(base: HoloInsightTool(dataSource: HoloDefaultInsightDataSource()), catalog: HoloAgentDynamicCatalogs.insight, dataSource: dynamicDataSource),
            // 用户可见能力同样属于发布契约，不再以“增强非必需”规避覆盖校验。
            HoloFeedbackTool(dataSource: HoloDefaultFeedbackDataSource()),
            HoloThoughtReferenceTool(dataSource: HoloDefaultThoughtReferenceDataSource()),
            HoloDynamicToolDecorator(base: HoloProjectTool(dataSource: HoloDefaultProjectDataSource()), catalog: HoloAgentDynamicCatalogs.project, dataSource: dynamicDataSource),
            HoloCrossDomainTool(dataSource: dynamicDataSource),
            // 系统日历日程（一期只读；未开启/未授权时返回空态语义）
            HoloDynamicToolDecorator(base: HoloScheduleTool(dataSource: HoloDefaultScheduleDataSource()), catalog: HoloAgentDynamicCatalogs.schedule, dataSource: dynamicDataSource),
            // 进行中的事（只读活跃事项摘要）
            HoloDynamicToolDecorator(base: HoloMatterTool(dataSource: HoloDefaultMatterDataSource()), catalog: HoloAgentDynamicCatalogs.matter, dataSource: dynamicDataSource),
            // 数据探查工具：让模型在写 dynamicPlan 前先看到用户实际有哪些数据（习惯名/类型等），
            // 避免盲猜数据归属（如把体重猜到 profile）。
            HoloDiscoverTool()
        ]
        assert(
            HoloAgentToolCoverage.missingToolNames(in: productionTools).isEmpty,
            "生产 Agent 工具注册不完整"
        )
        assert(
            HoloAgentToolCoverage.missingDynamicDatasets(in: productionTools).isEmpty,
            "生产 Agent 动态数据目录注册不完整"
        )
        let registry = HoloToolRegistry(tools: productionTools)
        let toolExecutor = HoloToolExecutor(registry: registry)
        return HoloLocalAgentRuntime(
            persistence: persistence,
            jobStore: jobStore,
            checkpointStore: checkpointStore,
            llmClient: llmClient,
            toolExecutor: toolExecutor,
            eventRecorder: HoloAgentEventStore.shared,
            // 云端报告追问（方案B）：按 agentResultID 从消息库重读 canonical 父报告
            cloudParentLoader: { resultID in
                await ChatMessageRepository.shared.loadRenderedResultByResultID(resultID)
            }
        )
    }()
}

extension HoloBackgroundContinuationManager {
    /// 全 App 共享的后台续跑管理器，绑定 shared runtime。
    static let shared = HoloBackgroundContinuationManager(
        runtime: HoloLocalAgentRuntime.shared,
        scheduler: HoloAgentScheduler.shared,
        eventRecorder: HoloAgentEventStore.shared
    )
}
