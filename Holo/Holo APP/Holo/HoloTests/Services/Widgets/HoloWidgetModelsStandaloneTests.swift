import Foundation

#if HOLO_XCTEST_BRIDGE
import XCTest
@testable import Holo
#else
@main
private struct HoloStandaloneLauncher {
    static func main() async throws {
        try HoloWidgetModelsStandaloneTests.main()
    }
}
#endif
struct HoloWidgetModelsStandaloneTests {

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fatalError(message)
        }
    }

    static func main() throws {
        testDeepLinkParsesVoiceEntry()
        testDeepLinkParsesFinanceAnalysis()
        testDeepLinkBuildsQuickActionURLs()
        testDeepLinkParsesSecondBatchEntries()
        testFinanceSnapshotComparesBudgetAgainstTimeProgress()
        testThoughtMemorySnapshotProtectsPrivateContentByDefault()
        testHabitSnapshotComputesRemaining()
        testDeepLinkParsesNextBatchEntries()
        testHealthSnapshotComputesProgressAndFormatting()
        testFinanceSnapshotComputesTodayExpense()
        try testSnapshotStoreRoundTripsJSON()
        try testSnapshotStoreResolvesInsightSelection()
        testPlusPaywallAndFreeQuickEntryEntitlement()
        try testBackwardCompatibleHabitItemDecoding()
        testFinanceSnapshotComputesDailyAvailableBudget()
        testDeepLinkParsesHabitDetailAndFocus()
        testSingleHabitEntitlementResolver()
        testHabitModeQuickIncrementVsNumericSheet()
        try testSnapshotStoreRoundTripsSleepAndFocus()
        print("HoloWidgetModels standalone tests passed")
    }

    private static func testPlusPaywallAndFreeQuickEntryEntitlement() {
        expect(!HoloWidgetDeepLink.ai(voiceInput: true).requiresPlus, "语音启动入口应对免费用户开放")
        expect(!HoloWidgetDeepLink.addTransaction.requiresPlus, "快捷记一笔入口应对免费用户开放")
        expect(!HoloWidgetDeepLink.recordThought.requiresPlus, "写想法入口应对免费用户开放")
        expect(!HoloWidgetDeepLink.addTask.requiresPlus, "加待办入口应对免费用户开放")
        expect(HoloWidgetDeepLink.dailyKanban.requiresPlus, "今日全览大卡应保留 Holo Plus 门禁")
        expect(HoloWidgetDeepLink.financeAnalysis.requiresPlus, "本月收支小组件应保留 Holo Plus 门禁")
        expect(HoloWidgetDeepLink.plusPaywall.requiresPlus, "Plus 订阅墙深链应标记为 requiresPlus")
        let emptyFinance = HoloWidgetFinanceSnapshot.empty()
        expect(emptyFinance.monthExpense == 0 && emptyFinance.monthBudget == nil, "收支空快照不应回落假示例数据")
    }

    private static func testDeepLinkParsesVoiceEntry() {
        let target = HoloWidgetDeepLink.parse(URL(string: "holo://ai?voiceInput=true")!)

        expect(target == .ai(voiceInput: true), "语音入口应解析为 AI + voiceInput=true")
    }

    private static func testDeepLinkParsesFinanceAnalysis() {
        let target = HoloWidgetDeepLink.parse(URL(string: "holo://finance/analysis")!)

        expect(target == .financeAnalysis, "今日收支小组件应解析为财务分析深链，而不是记账")
        // 回归保护：记账深链仍应独立可用
        expect(HoloWidgetDeepLink.parse(URL(string: "holo://finance/add")!) == .addTransaction, "记一笔深链不应被影响")
    }

    private static func testDeepLinkParsesSecondBatchEntries() {
        expect(HoloWidgetDeepLink.parse(URL(string: "holo://habits")!) == .habits, "习惯小组件深链应解析为 holo://habits")
        expect(HoloWidgetDeepLink.parse(URL(string: "holo://tasks")!) == .tasks, "待办小组件深链应解析为 holo://tasks")
        expect(HoloWidgetDeepLink.parse(URL(string: "holo://tasks/new")!) == .addTask, "加待办深链不应被 holo://tasks 覆盖")
        expect(
            HoloWidgetDeepLink.parse(URL(string: "holo://goals/detail?id=11111111-1111-1111-1111-111111111111")!)
                == .goalDetail(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!),
            "目标小组件深链应解析为带 id 的目标详情"
        )
        expect(HoloWidgetDeepLink.parse(URL(string: "holo://anniversaries")!) == .anniversaries, "纪念日小组件深链应解析为 holo://anniversaries")
    }

    private static func testDeepLinkBuildsQuickActionURLs() {
        expect(HoloWidgetQuickAction.askHolo.deepLink.absoluteString == "holo://ai", "问 Holo 深链不正确")
        expect(HoloWidgetQuickAction.addTransaction.deepLink.absoluteString == "holo://finance/add", "记一笔深链不正确")
        expect(HoloWidgetQuickAction.recordThought.deepLink.absoluteString == "holo://thoughts/new", "写想法深链不正确")
        expect(HoloWidgetQuickAction.addTask.deepLink.absoluteString == "holo://tasks/new", "加待办深链不正确")
    }

    private static func testFinanceSnapshotComparesBudgetAgainstTimeProgress() {
        let snapshot = HoloWidgetFinanceSnapshot(
            monthExpense: 620,
            monthIncome: 8_500,
            monthBudget: 1_000,
            dayOfMonth: 14,
            daysInMonth: 30,
            weekExpense: nil,
            topCategories: nil,
            updatedAt: Date(timeIntervalSince1970: 0)
        )

        expect(snapshot.budgetProgress == 0.62, "预算进度应等于本月支出 / 本月预算")
        expect(abs(snapshot.timeProgress - 0.4667) < 0.001, "时间进度应等于当前日期 / 当月天数")
        expect(snapshot.budgetStatus == .aheadOfTime, "预算进度明显快于时间进度时应提醒")
    }

    private static func testHabitSnapshotComputesRemaining() {
        let snapshot = HoloWidgetHabitSnapshot(
            completedToday: 3,
            totalToday: 5,
            longestStreakText: "34天",
            habits: [],
            updatedAt: Date(timeIntervalSince1970: 0)
        )

        expect(snapshot.remainingCount == 2, "剩余习惯数应等于总数减已完成")
        expect(HoloWidgetHabitSnapshot.empty().remainingCount == 0, "空数据时剩余数应为 0")
        expect(HoloWidgetGoalSnapshot.empty().goal == nil, "无进行中目标时快照应为空态")
    }

    private static func testThoughtMemorySnapshotProtectsPrivateContentByDefault() {
        let thoughtId = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let snapshot = HoloWidgetThoughtMemorySnapshot(
            thoughtId: thoughtId,
            createdAt: Date(timeIntervalSince1970: 0),
            tags: ["产品灵感", "自我观察"],
            excerpt: "这是一段不应该默认出现在桌面上的原文",
            sourceHint: "来自一次夜间记录",
            showsOriginalExcerpt: false
        )

        expect(snapshot.displayText == "来自一次夜间记录", "默认隐私保护时应显示弱提示而不是原文")
        expect(snapshot.detailDeepLink.absoluteString == "holo://thoughts/detail?id=11111111-1111-1111-1111-111111111111", "想法详情深链不正确")
    }

    private static func testSnapshotStoreRoundTripsJSON() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("holo-widget-store-tests-\(UUID().uuidString)", isDirectory: true)
        let store = HoloWidgetSnapshotStore(directoryURL: directory)
        let quickActions = HoloWidgetQuickActionsSnapshot.defaultSnapshot(date: Date(timeIntervalSince1970: 0))

        try store.writeQuickActions(quickActions)

        expect(store.readQuickActions() == quickActions, "快照存储应能读回快捷动作 JSON")

        let health = HoloWidgetHealthSnapshot.sample(date: Date(timeIntervalSince1970: 0))
        try store.writeHealth(health)
        expect(store.readHealth() == health, "快照存储应能读回健康快照 JSON")

        let memory = HoloWidgetMemorySnapshot.sample(date: Date(timeIntervalSince1970: 0))
        try store.writeMemory(memory)
        expect(store.readMemory() == memory, "快照存储应能读回记忆长廊快照 JSON")
    }

    private static func testDeepLinkParsesNextBatchEntries() {
        expect(HoloWidgetDeepLink.parse(URL(string: "holo://health")!) == .health, "健康小组件深链应解析为 .health")
        expect(HoloWidgetDeepLink.parse(URL(string: "holo://home")!) == .dailyKanban, "今日全览深链应解析为 .dailyKanban")
        expect(HoloWidgetDeepLink.parse(URL(string: "holo://plus")!) == .plusPaywall, "锁定态小组件深链应解析为 .plusPaywall")
        expect(
            HoloWidgetDeepLink.parse(URL(string: "holo://memory?focus=insights")!) == .memoryGallery(focusInsights: true),
            "记忆长廊洞察深链应解析为 focusInsights=true"
        )
        expect(
            HoloWidgetDeepLink.parse(URL(string: "holo://memory")!) == .memoryGallery(focusInsights: false),
            "记忆长廊默认深链应解析为 focusInsights=false"
        )
        let id = UUID(uuidString: "44444444-4444-4444-4444-444444444441")!
        expect(
            HoloWidgetDeepLink.parse(URL(string: "holo://insight/detail?id=\(id.uuidString)")!) == .memoryInsight(id: id),
            "单条洞察深链应解析出 UUID"
        )
        expect(
            HoloWidgetDeepLink.parse(URL(string: "holo://chat?prefill=hello")!) == .chat(prefill: "hello"),
            "AI 预填追问深链应解析出 prefill"
        )
        let followUpInsight = HoloWidgetInsightPoolSnapshot.sample().items[0]
        let followUpURL = followUpInsight.askHoloDeepLink
        let parsedFollowUp = HoloWidgetDeepLink.parse(followUpURL)
        expect(
            parsedFollowUp == .insightFollowUp(
                id: followUpInsight.id,
                fallbackPrefill: "展开说说这条发现：\(followUpInsight.title)"
            ),
            "小组件「追问 Holo」深链应携带 insightId 并解析为 .insightFollowUp"
        )
        expect(
            HoloWidgetDeepLink.parse(URL(string: "holo://chat?insightId=not-a-uuid&prefill=fallback")!)
                == .chat(prefill: "fallback"),
            "insightId 非法时应安全降级为 .chat(prefill:)"
        )
        let taskId = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!
        expect(
            HoloWidgetDeepLink.parse(URL(string: "holo://tasks/detail?id=\(taskId.uuidString)")!) == .taskDetail(id: taskId),
            "待办单行详情深链应解析出任务 UUID"
        )
        let goalSample = HoloWidgetGoalSnapshot.sample()
        expect(goalSample.allGoals.count == 3, "目标快照示例应包含 3 个目标供 Large 总览与编辑器选用")
    }

    private static func testHealthSnapshotComputesProgressAndFormatting() {
        let snapshot = HoloWidgetHealthSnapshot.sample(date: Date(timeIntervalSince1970: 0))
        expect(abs(snapshot.stepsProgress - 0.9275) < 0.001, "步数进度应为 steps / stepsGoal")
        expect(abs(snapshot.sleepProgress - 0.925) < 0.001, "睡眠进度应为 sleepHours / sleepGoalHours")
        expect(snapshot.sleepShortText == "7.4h", "睡眠短文案应保留一位小数")
        expect(snapshot.stepsShortText == "7.4k", "千级步数短文案应显示 k")
    }

    private static func testFinanceSnapshotComputesTodayExpense() {
        let snapshot = HoloWidgetFinanceSnapshot(
            monthExpense: 620,
            monthIncome: 8_500,
            monthBudget: 1_000,
            dayOfMonth: 14,
            daysInMonth: 30,
            weekExpense: [
                HoloWidgetDailyExpense(weekdayText: "六", amount: 50, isToday: false),
                HoloWidgetDailyExpense(weekdayText: "今", amount: 128.5, isToday: true)
            ],
            topCategories: nil,
            updatedAt: Date(timeIntervalSince1970: 0)
        )
        expect(snapshot.todayExpense == 128.5, "今日支出应取 weekExpense 中 isToday == true 的金额")
    }

    private static func testSnapshotStoreResolvesInsightSelection() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("holo-widget-insight-tests-\(UUID().uuidString)", isDirectory: true)
        let store = HoloWidgetSnapshotStore(directoryURL: directory)
        let now = Date()
        let pool = HoloWidgetInsightPoolSnapshot.sample(date: now)
        try store.writeInsightPool(pool)

        expect(store.resolvedInsightItem(on: now)?.id == pool.items[0].id, "未手选时应默认返回第一条洞察")

        let picked = pool.items[1]
        try store.writeInsightSelection(HoloWidgetInsightSelection(insightId: picked.id, date: now))
        expect(store.resolvedInsightItem(on: now)?.id == picked.id, "当天手动换条后应返回手选洞察")

        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        expect(store.resolvedInsightItem(on: tomorrow)?.id == pool.items[0].id, "次日手选失效后应自动恢复第一条洞察")
    }

    private static func testBackwardCompatibleHabitItemDecoding() throws {
        let id = UUID(uuidString: "77777777-7777-7777-7777-777777777777")!
        let legacyJSON = """
        {
          "id": "\(id.uuidString)",
          "name": "早起喝水",
          "icon": "drop.fill",
          "isCompletedToday": true,
          "streakText": "12天",
          "weekPattern": [true, false, true]
        }
        """
        let decoded = try JSONDecoder().decode(HoloWidgetHabitItem.self, from: Data(legacyJSON.utf8))
        expect(decoded.id == id, "旧版习惯快照 JSON 解码后 id 应保持一致")
        expect(decoded.name == "早起喝水", "旧版习惯快照 JSON 解码后 name 应保持一致")
        expect(decoded.isCompletedToday, "旧版习惯快照 JSON 解码后 isCompletedToday 应为 true")
        expect(decoded.streakText == "12天", "旧版习惯快照 JSON 解码后 streakText 应一致")
        expect(decoded.habitKind == .checkIn, "缺失 kindRaw 时应默认回退为打卡型")
        expect(decoded.todayValue == nil && decoded.targetValue == nil, "缺失新增可选字段时应安全为 nil")
        expect(decoded.prefersQuantityInput == nil, "缺失 prefersQuantityInput 时应安全为 nil")
    }

    private static func testHabitModeQuickIncrementVsNumericSheet() {
        let baseID = UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")!
        let checkIn = HoloWidgetHabitItem(id: baseID, name: "冥想", icon: "leaf", streakText: "", isCompletedToday: false, weekPattern: [], kindRaw: "checkIn")
        let countPlusOne = HoloWidgetHabitItem(id: baseID, name: "戒烟", icon: "nosign", streakText: "", isCompletedToday: false, weekPattern: [], kindRaw: "count", prefersQuantityInput: false)
        let countQuantity = HoloWidgetHabitItem(id: baseID, name: "喝水", icon: "drop", streakText: "", isCompletedToday: false, weekPattern: [], kindRaw: "count", prefersQuantityInput: true)
        let measure = HoloWidgetHabitItem(id: baseID, name: "体重", icon: "scalemass", streakText: "", isCompletedToday: false, weekPattern: [], kindRaw: "measure")

        expect(!checkIn.supportsQuickIncrement && !checkIn.prefersNumericSheet, "打卡型不应出现 +1 或输数量")
        expect(countPlusOne.supportsQuickIncrement && !countPlusOne.prefersNumericSheet, "直接 +1 的计数型应允许 +1")
        expect(!countQuantity.supportsQuickIncrement && countQuantity.prefersNumericSheet, "输数量的计数型不应出现 +1，应直达数值键盘")
        expect(!measure.supportsQuickIncrement && measure.prefersNumericSheet, "测量型不应出现 +1，应直达数值键盘")
        expect(countQuantity.recordDeepLink.absoluteString == "holo://habits/record?id=\(baseID.uuidString)", "输数量深链格式不正确")
    }

    private static func testFinanceSnapshotComputesDailyAvailableBudget() {
        let snapshot = HoloWidgetFinanceSnapshot(
            monthExpense: 1_425,
            monthIncome: 8_500,
            monthBudget: 3_000,
            dayOfMonth: 15,
            daysInMonth: 30,
            weekExpense: [
                HoloWidgetDailyExpense(weekdayText: "昨", amount: 60, isToday: false),
                HoloWidgetDailyExpense(weekdayText: "今", amount: 25, isToday: true)
            ],
            topCategories: nil,
            updatedAt: Date(timeIntervalSince1970: 0)
        )
        // 截至昨日已花 1425 - 25 = 1400，剩余 1600，含今天共剩 16 天 → 今日日均可用 100
        expect(snapshot.dailyAvailableBudget == 100, "日均可用预算应为 (本月预算 - 截至昨日已花) / 含今天剩余天数")
        expect(snapshot.todayRemainingBudget == 75, "今日剩余可用应为日均可用 - 今日支出")
        expect(abs((snapshot.todayBudgetProgress ?? 0) - 0.25) < 0.001, "今日预算进度应为 25%")

        let noBudget = HoloWidgetFinanceSnapshot.empty()
        expect(noBudget.dailyAvailableBudget == nil && noBudget.todayRemainingBudget == nil && noBudget.todayBudgetProgress == nil, "无预算时日均可用相关字段应为 nil")
    }

    private static func testDeepLinkParsesHabitDetailAndFocus() {
        let habitID = UUID(uuidString: "88888888-8888-8888-8888-888888888888")!
        let parsedHabit = HoloWidgetDeepLink.parse(URL(string: "holo://habits/detail?id=\(habitID.uuidString)")!)
        expect(parsedHabit == .habitDetail(id: habitID), "单习惯详情深链应解析出 UUID")
        expect(!HoloWidgetDeepLink.habitDetail(id: habitID).requiresPlus, "单习惯详情深链应对免费用户开放")

        let parsedHabitRecord = HoloWidgetDeepLink.parse(URL(string: "holo://habits/record?id=\(habitID.uuidString)")!)
        expect(parsedHabitRecord == .habitRecord(id: habitID), "输数量/测量习惯录入深链应解析出 UUID")
        expect(!HoloWidgetDeepLink.habitRecord(id: habitID).requiresPlus, "输数量/测量习惯录入深链应对免费用户开放")

        let parsedFocus = HoloWidgetDeepLink.parse(URL(string: "holo://focus?minutes=25")!)
        expect(parsedFocus == .focus(minutes: 25), "专注启动深链应解析出分钟数")
        expect(!HoloWidgetDeepLink.focus(minutes: 25).requiresPlus, "专注启动深链应对免费用户开放")

        let parsedFocusNoMin = HoloWidgetDeepLink.parse(URL(string: "holo://focus")!)
        expect(parsedFocusNoMin == .focus(minutes: nil), "无分钟参数的专注深链应解析为 nil 分钟")
    }

    private static func testSingleHabitEntitlementResolver() {
        expect(
            HoloSingleHabitEntitlementResolver.isUnlocked(
                isPlusActive: true,
                configuredHabitID: "b",
                activeWidgetCount: 3,
                claimedHabitID: "a"
            ),
            "Plus 用户应无限制解锁多个单习惯卡"
        )
        expect(
            HoloSingleHabitEntitlementResolver.isUnlocked(
                isPlusActive: false,
                configuredHabitID: "a",
                activeWidgetCount: 1,
                claimedHabitID: nil
            ),
            "免费用户第 1 个单习惯卡应开放"
        )
        expect(
            !HoloSingleHabitEntitlementResolver.isUnlocked(
                isPlusActive: false,
                configuredHabitID: "b",
                activeWidgetCount: 2,
                claimedHabitID: "a"
            ),
            "免费用户第 2 个单习惯卡应进入锁定态"
        )
        expect(
            HoloSingleHabitEntitlementResolver.isUnlocked(
                isPlusActive: false,
                configuredHabitID: "a",
                activeWidgetCount: 2,
                claimedHabitID: "a"
            ),
            "免费用户已认领的第 1 个习惯卡在多开时仍应保持可用"
        )
    }

    private static func testSnapshotStoreRoundTripsSleepAndFocus() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("holo-widget-sleep-focus-tests-\(UUID().uuidString)", isDirectory: true)
        let store = HoloWidgetSnapshotStore(directoryURL: directory)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let sleep = HoloWidgetSleepSnapshot.sample(date: now)
        try store.writeSleep(sleep)
        expect(store.readSleep() == sleep, "快照存储应能读回睡眠快照 JSON")

        let focus = HoloWidgetFocusSnapshot.sample(date: now)
        try store.writeFocus(focus)
        expect(store.readFocus() == focus, "快照存储应能读回专注快照 JSON")

        // 默认遵循各自长按配置的 defaultMode
        expect(store.resolvedFinanceViewMode(family: "small", defaultMode: .today) == .today, "未覆盖时小号应遵循默认 today")
        expect(store.resolvedFinanceViewMode(family: "medium", defaultMode: .today) == .today, "未覆盖时中号应遵循默认 today")
        expect(store.resolvedFinanceViewMode(family: "large", defaultMode: .month) == .month, "未覆盖时大号应遵循默认 month")

        // 中号卡片（默认 today）切到 month，不应影响小号或另一张默认 month 的中号卡
        try store.setFinanceViewModeOverride(.month, family: "medium", defaultMode: .today)
        expect(store.resolvedFinanceViewMode(family: "medium", defaultMode: .today) == .month, "中号卡点切换后应为 month")
        expect(store.resolvedFinanceViewMode(family: "small", defaultMode: .today) == .today, "小号卡不应被中号卡切换影响")
        expect(store.resolvedFinanceViewMode(family: "medium", defaultMode: .month) == .month, "默认 month 的中号卡应独立保持 month")

        // 切回 defaultMode 时自动清除覆盖项
        try store.setFinanceViewModeOverride(.today, family: "medium", defaultMode: .today)
        expect(store.readFinanceViewModeState().overrides.isEmpty, "切回默认视角后应清理覆盖项")

        // 长按改默认视角为 month 时立即生效（无旧覆盖锁死）
        try store.setFinanceViewModeOverride(.month, family: "medium", defaultMode: .today)
        expect(store.resolvedFinanceViewMode(family: "medium", defaultMode: .month) == .month, "长按切换默认视角应立即生效")
        try store.setFinanceViewModeOverride(.today, family: "medium", defaultMode: .month)
        expect(store.resolvedFinanceViewMode(family: "medium", defaultMode: .today) == .month, "两个默认视角作用域应互相独立")

        // 旧版单字符串文件写入磁盘时应安全降级而不崩溃
        let legacyFile = directory.appendingPathComponent(HoloWidgetSharedContainer.financeViewModeFileName)
        try Data("\"month\"".utf8).write(to: legacyFile)
        expect(store.readFinanceViewModeState().overrides.isEmpty, "旧版单字符串文件应安全降级为空覆盖")
        expect(store.resolvedFinanceViewMode(family: "small", defaultMode: .today) == .today, "旧版文件降级后应遵循长按默认视角")

        let slot = HoloWidgetFreeHabitSlotState(claimedHabitID: "habit-1", updatedAt: now)
        try store.writeFreeHabitSlot(slot)
        expect(store.readFreeHabitSlot() == slot, "快照存储应能读回免费单习惯卡名额记录")
    }
}

#if HOLO_XCTEST_BRIDGE
/// 回归保护：直接对真实 CoreData SQLite Store 执行快照刷新，防 NSPredicate 引用不存在的实体字段（2026-11-22 闪退实锤）。
@MainActor
final class HoloWidgetSnapshotServiceTests: XCTestCase {
    func testRefreshMemoryAndInsightSnapshotsExecuteValidCoreDataPredicates() async {
        HoloWidgetSnapshotService.shared.refreshMemorySnapshot(force: true)
        HoloWidgetSnapshotService.shared.refreshInsightSnapshot()
        await HoloWidgetSnapshotService.shared.refreshAllSnapshots()
    }

    func testSleepSnapshotPreservedWhenTemporarilyUnavailableSameDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let morning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 8, minute: 30))!
        let noon = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 12, minute: 0))!
        let nextDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 8, minute: 0))!

        let existing = HoloWidgetSleepSnapshot.sample(date: morning)
        XCTAssertTrue(
            HoloWidgetSnapshotService.shouldPreserveExistingSleepSnapshot(
                existing: existing,
                isTemporarilyUnavailable: true,
                date: noon,
                calendar: calendar
            ),
            "同一天锁屏/临时不可用时，不应把已同步好的昨晚睡眠覆盖成待同步"
        )
        XCTAssertFalse(
            HoloWidgetSnapshotService.shouldPreserveExistingSleepSnapshot(
                existing: existing,
                isTemporarilyUnavailable: false,
                date: noon,
                calendar: calendar
            ),
            "非临时不可用（正常查询返回）时，应允许更新快照"
        )
        XCTAssertFalse(
            HoloWidgetSnapshotService.shouldPreserveExistingSleepSnapshot(
                existing: existing,
                isTemporarilyUnavailable: true,
                date: nextDay,
                calendar: calendar
            ),
            "跨天后不应继续沿用前一天快照"
        )
        XCTAssertFalse(
            HoloWidgetSnapshotService.shouldPreserveExistingSleepSnapshot(
                existing: .empty(isAuthorized: true, date: morning),
                isTemporarilyUnavailable: true,
                date: noon,
                calendar: calendar
            ),
            "现有快照本来就无昨晚记录时无需保留"
        )
    }

    func testHealthSnapshotPreservedWhenIncomingEmptySameDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let morning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 8, minute: 30))!
        let noon = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 12, minute: 0))!
        let nextDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 8, minute: 0))!

        let existing = HoloWidgetHealthSnapshot(
            steps: 3200,
            stepsGoal: 8000,
            sleepHours: 7.4,
            sleepGoalHours: 8.0,
            activeMinutes: 25,
            vitalityScore: 76,
            statusLabel: "平稳",
            insightSummary: nil,
            isAuthorized: true,
            updatedAt: morning
        )
        XCTAssertTrue(
            HoloWidgetSnapshotService.shouldPreserveExistingHealthSnapshot(
                existing: existing,
                steps: 0,
                sleepHours: 0,
                activeMinutes: 0,
                date: noon,
                calendar: calendar
            ),
            "同一天锁屏导致读数全零时，不应覆盖已同步好的健康快照"
        )
        XCTAssertFalse(
            HoloWidgetSnapshotService.shouldPreserveExistingHealthSnapshot(
                existing: existing,
                steps: 4500,
                sleepHours: 7.4,
                activeMinutes: 30,
                date: noon,
                calendar: calendar
            ),
            "新读数有效时应正常覆盖更新"
        )
        XCTAssertFalse(
            HoloWidgetSnapshotService.shouldPreserveExistingHealthSnapshot(
                existing: existing,
                steps: 0,
                sleepHours: 0,
                activeMinutes: 0,
                date: nextDay,
                calendar: calendar
            ),
            "跨天后允许刷新"
        )
    }

    func testRefreshHealthSnapshotWritesValidSleepSnapshot() async {
        await HoloWidgetSnapshotService.shared.refreshHealthSnapshot(forceFetch: true)
        let sleep = HoloWidgetSnapshotStore().readSleep()
        XCTAssertNotNil(sleep, "刷新健康快照后应写入睡眠快照文件")
        XCTAssertEqual(sleep?.isAuthorized, true, "已授权状态下睡眠快照应标记为已授权")
        XCTAssertEqual(sleep?.hasLastNight, true, "存在昨晚睡眠数据时，睡眠小组件不应停留在待同步")
        XCTAssertGreaterThan(sleep?.sleepHours ?? 0, 0, "睡眠小组件应写入大于 0 的睡眠时长")
    }

    func testCompactSleepStageSegmentsPreservesFullNightAndLimitsDensity() {
        let stages = ["core", "deep", "core", "awake", "rem", "core"]
        let raw = (0..<30).map { idx in
            HoloWidgetSleepStageSegment(
                stage: stages[idx % stages.count],
                fraction: idx == 29 ? 0.12 : 0.88 / 29.0
            )
        }
        let compacted = HoloWidgetSnapshotService.compactSleepStageSegments(raw, maxSegments: 12)
        let total = compacted.reduce(0.0) { $0 + $1.fraction }
        XCTAssertLessThanOrEqual(compacted.count, 12, "合并后段数不应超过上限")
        XCTAssertEqual(total, 1.0, accuracy: 0.0001, "合并碎片时总时长占比必须保持 100%，不得截断后半夜")
        XCTAssertEqual(compacted.last?.stage, "core", "后半夜主段应被保留而非截断")
    }
}
#endif
