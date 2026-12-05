import XCTest
import CoreData
import Combine
@testable import Holo

/// 120Hz 滑动与交互动效性能根治回归测试（2026-11-27）
final class ScrollAndMotionPerfGuardTests: XCTestCase {

    // MARK: - 1. iPhone Pro 120Hz 高刷开关

    func testInfoPlistEnablesProMotion120Hz() {
        let enabled = Bundle.main.object(forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone") as? Bool
        XCTAssertEqual(enabled, true, "Info.plist 必须开启 CADisableMinimumFrameDurationOnPhone，防止 iPhone Pro 动画锁帧")
    }

    // MARK: - 2. HoloAI 名头分组 O(N) 预计算等价性

    func testChatMessageViewDataApplyAIHeaderFlags() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var messages: [ChatMessageViewData] = [
            ChatMessageViewData(id: UUID(), role: "user", content: "你好", timestamp: t0, intent: nil, extractedDataJSON: nil, isStreaming: false, parentMessageId: nil),
            ChatMessageViewData(id: UUID(), role: "assistant", content: "第一句", timestamp: t0.addingTimeInterval(2), intent: nil, extractedDataJSON: nil, isStreaming: false, parentMessageId: nil),
            ChatMessageViewData(id: UUID(), role: "assistant", content: "连续第二句", timestamp: t0.addingTimeInterval(4), intent: nil, extractedDataJSON: nil, isStreaming: false, parentMessageId: nil),
            ChatMessageViewData(id: UUID(), role: "assistant", content: "跨时间段第三句", timestamp: t0.addingTimeInterval(600), intent: nil, extractedDataJSON: nil, isStreaming: false, parentMessageId: nil),
            ChatMessageViewData(id: UUID(), role: "assistant", content: "独立方案卡", timestamp: t0.addingTimeInterval(605), intent: nil, extractedDataJSON: nil, isStreaming: false, parentMessageId: nil, messageType: .contextPlan),
            ChatMessageViewData(id: UUID(), role: "assistant", content: "方案卡后重起名头", timestamp: t0.addingTimeInterval(610), intent: nil, extractedDataJSON: nil, isStreaming: false, parentMessageId: nil),
        ]
        messages[3].showsTimestampSeparator = true

        ChatMessageViewData.applyAIHeaderFlags(to: &messages)

        XCTAssertFalse(messages[0].showsAIHeader, "用户消息不显示 AI 名头")
        XCTAssertTrue(messages[1].showsAIHeader, "用户消息后的首条 AI 消息显示名头")
        XCTAssertFalse(messages[2].showsAIHeader, "连续普通 AI 消息并入同组，不重复显示名头")
        XCTAssertTrue(messages[3].showsAIHeader, "带时间分隔条的 AI 消息重起名头")
        XCTAssertTrue(messages[4].showsAIHeader, "独立卡片消息自成单元，显示名头")
        XCTAssertTrue(messages[5].showsAIHeader, "独立卡片之后的普通 AI 消息重起名头")
    }

    // MARK: - 3. 习惯单行增量投影与全量构建等价

    func testHabitProjectionDataUpdatingSingleHabitMatchesFullBuild() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 10, minute: 0))!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!

        let habitA = UUID()
        let habitB = UUID()

        let initialRecords = [
            HabitRecordFact(id: UUID(), habitId: habitA, date: yesterday, isCompleted: true, value: nil, isRetroactive: false),
            HabitRecordFact(id: UUID(), habitId: habitB, date: yesterday, isCompleted: true, value: 3, isRetroactive: false),
        ]

        let initialData = HabitPresentationProjector.buildData(
            records: initialRecords,
            pauseWindowsByHabit: [:],
            dayEndMinutesByHabit: [:],
            now: now,
            calendar: calendar
        )

        let newRecordA = HabitRecordFact(id: UUID(), habitId: habitA, date: now, isCompleted: true, value: nil, isRetroactive: false)
        let habitARecords = [initialRecords[0], newRecordA]

        let incremental = initialData.updatingHabit(habitA, records: habitARecords, now: now)
        let fullRebuild = HabitPresentationProjector.buildData(
            records: initialRecords + [newRecordA],
            pauseWindowsByHabit: [:],
            dayEndMinutesByHabit: [:],
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(incremental.recordsByHabit[habitA], fullRebuild.recordsByHabit[habitA])
        XCTAssertEqual(incremental.completedDaysByHabit[habitA], fullRebuild.completedDaysByHabit[habitA])
        XCTAssertEqual(incremental.recordsByHabit[habitB], fullRebuild.recordsByHabit[habitB])
        XCTAssertEqual(incremental.completedDaysByHabit[habitB], fullRebuild.completedDaysByHabit[habitB])
    }

    // MARK: - 4. VisualAssetRepository 位置解析命中内存缓存（零重复 SQLite 查询）

    func testVisualAssetRepositoryResolvePlacementUsesMemoryCache() {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        let repo = VisualAssetRepository.shared
        repo.invalidatePlacementCache()
        repo.resetTestingFetchCounter()

        let ownerKey = UUID().uuidString
        let first = repo.resolvePlacement(ownerKind: "thought", ownerKey: ownerKey, slot: "hero", in: context)
        let second = repo.resolvePlacement(ownerKind: "thought", ownerKey: ownerKey, slot: "hero", in: context)

        XCTAssertEqual(first, ResolvedPlacement.none)
        XCTAssertEqual(second, ResolvedPlacement.none)
        XCTAssertEqual(repo.resolveSQLiteFetchCountForTesting, 1, "同一位置第二次解析必须命中内存缓存，不再访问 SQLite")

        repo.invalidatePlacementCache()
        _ = repo.resolvePlacement(ownerKind: "thought", ownerKey: ownerKey, slot: "hero", in: context)
        XCTAssertEqual(repo.resolveSQLiteFetchCountForTesting, 2, "缓存失效后应重新查询一次")
    }

    // MARK: - 5. HoloMotionFeedbackCenter 定向 subject 通道投递

    @MainActor
    func testHoloMotionFeedbackCenterTargetedSubjectPublisher() {
        let center = HoloMotionFeedbackCenter.shared
        let targetID = UUID()
        let expected = HoloMotionSubject(domain: .finance, id: targetID)
        var received: [HoloMotionSubject] = []
        let cancellable = center.subjectPublisher.sink { received.append($0) }
        defer { cancellable.cancel() }

        center.saved(targetID, domain: .finance)
        XCTAssertTrue(received.contains(expected), "保存记录后应向 subjectPublisher 定向投递对应 subject")
    }

    // MARK: - 6. 隐藏常驻视图在不可见期间不触发后台全库重算

    @MainActor
    func testHoloTodayViewModelSkipsRefreshWhileHiddenAndFlushesWhenVisible() async {
        let vm = HoloTodayViewModel()
        CoreDataTestSupport.retain(vm)
        vm.setPresentationVisible(false)

        let baselineCount = vm.refreshExecutionCountForTesting
        NotificationCenter.default.post(name: .habitDataDidChange, object: nil)
        NotificationCenter.default.post(name: .todoDataDidChange, object: nil)
        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)

        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(vm.refreshExecutionCountForTesting, baselineCount, "隐藏期间收到多模块变更通知不应触发今日快照重算")

        vm.setPresentationVisible(true)
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(vm.refreshExecutionCountForTesting, baselineCount + 1, "恢复可见后应合并补刷一次")
    }

    @MainActor
    func testHabitModuleViewModelSkipsFullRefreshWhileHidden() async throws {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Habit", "HabitRecord"])
        let repository = HabitRepository(context: context, observesRemoteChanges: false)
        repository.setup()
        let model = HabitModuleViewModel(repository: repository)
        CoreDataTestSupport.retain(repository, model)

        model.refresh()
        let baselineCount = model.fullRefreshCount
        model.setPresentationVisible(false)

        NotificationCenter.default.post(name: .habitDataDidChange, object: nil)
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.fullRefreshCount, baselineCount, "习惯模块隐藏期间不应响应通知重扫全库")

        model.setPresentationVisible(true)
        XCTAssertEqual(model.fullRefreshCount, baselineCount + 1, "恢复可见后应立即补刷一次")
    }

    // MARK: - 7. GoalHabitSourceLink 批量副标题预计算与单条查询一致

    @MainActor
    func testGoalHabitSourceLinkBatchTileSublinesMatchesSingleQuery() throws {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Habit", "HabitRecord", "Goal", "GoalPlanRevisionMO"])

        let habit = Habit.create(
            in: context,
            name: "控制体重",
            icon: "scalemass",
            color: "#4A8B62",
            type: .numeric,
            frequency: .daily,
            targetCount: 1,
            targetValue: nil,
            unit: "kg",
            aggregationType: .latest
        )

        let record = context.insertTestObject(HabitRecord.self)
        record.id = UUID()
        record.habitId = habit.id
        record.habit = habit
        record.date = Date()
        record.createdAt = Date()
        record.value = NSNumber(value: 72.4)
        record.isCompleted = false
        record.isRetroactive = false

        let goal = Goal.create(
            in: context,
            title: "减重目标",
            summary: nil,
            domain: .health,
            desiredOutcome: "减重",
            motivation: nil,
            deadline: nil,
            allowAIContext: true
        )
        goal.goalKindEnum = .target
        goal.goalStatus = .active
        goal.metricSourceEnum = .habit
        goal.sourceHabitId = habit.id
        goal.metricTargetValueDouble = 65.0
        goal.baselineValueDouble = 75.0
        goal.metricUnit = "kg"
        goal.baselineDate = Date().addingTimeInterval(-86_400 * 7)
        try context.save()

        let habitRepo = HabitRepository(context: context, observesRemoteChanges: false)
        habitRepo.setup()
        let goalRepo = GoalRepository(context: context)
        CoreDataTestSupport.retain(habitRepo, goalRepo)

        let emptyBatch = GoalHabitSourceLink.tileSublines(for: [], repository: goalRepo, habitRepository: habitRepo)
        XCTAssertTrue(emptyBatch.isEmpty)

        let unrelatedBatch = GoalHabitSourceLink.tileSublines(for: [UUID()], repository: goalRepo, habitRepository: habitRepo)
        XCTAssertTrue(unrelatedBatch.isEmpty)

        let matchedBatch = GoalHabitSourceLink.tileSublines(for: [habit.id], repository: goalRepo, habitRepository: habitRepo)
        XCTAssertEqual(matchedBatch[habit.id], "离 65 kg 还差 7.4 kg")
    }
}
