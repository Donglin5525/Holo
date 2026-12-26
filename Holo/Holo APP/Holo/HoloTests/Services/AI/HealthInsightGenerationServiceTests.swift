//
//  HealthInsightGenerationServiceTests.swift
//  HoloTests
//
//  健康洞察生成服务编排测试：成功 / 数据不足 / 失败回退；
//  后台隐性生成（2026-11-09）：取消≠失败 / 新鲜度规则 / 单飞行 / 7 天门控。
//

import XCTest
@testable import Holo

@MainActor
final class HealthInsightGenerationServiceTests: XCTestCase {

    // MARK: - 后台生成测试夹具（独立 defaults + 临时缓存目录 + 可注入 now）

    private var defaults: UserDefaults!
    private var cacheDir: URL!
    private var cache: HealthInsightCache!
    private var fixedNow: Date!
    private var suiteName: String!

    override func setUp() async throws {
        suiteName = "health-insight-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("health-insight-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        cache = HealthInsightCache(directory: cacheDir, defaults: defaults)
        // 固定时刻 15:00（本地时区当日下午）：-3h/-7h 均不跨天，缓存年龄断言稳定
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = 15
        fixedNow = Calendar.current.date(from: comps) ?? Date()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: cacheDir)
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        cacheDir = nil
        cache = nil
        fixedNow = nil
        suiteName = nil
    }

    private static let validResponse =
        #"{"coreInsight":{"id":"c","domain":"mixed","title":"恢复不足","summary":"摘要","confidence":0.7,"evidenceIds":["health-sleep-20260622"]}}"#

    private func makeProvider() -> MockHealthInsightProvider {
        let provider = MockHealthInsightProvider()
        provider.response = Self.validResponse
        return provider
    }

    private func makeScheduler(
        dataSource: HealthInsightDataSource = StubHealthDataSource(),
        provider: MockHealthInsightProvider,
        lastVisitAgo: TimeInterval? = 24 * 3600
    ) -> HealthInsightScheduler {
        if let lastVisitAgo {
            defaults.set(fixedNow.timeIntervalSince1970 - lastVisitAgo, forKey: "com.holo.healthInsight.lastHealthPageVisitAt")
        }
        return HealthInsightScheduler(
            service: HealthInsightGenerationService(
                contextBuilder: HealthInsightContextBuilder(dataSource: dataSource),
                provider: provider,
                cache: cache
            ),
            cache: cache,
            defaults: defaults,
            now: { [fixedNow] in fixedNow },
            isConsentGranted: { true }
        )
    }

    private func seedTodayCache(contextHashInput: String, savedAt: Date) {
        let outcome = HealthInsightGenerationOutcome(
            snapshot: GeneratedHealthInsightSnapshot(
                generatedAt: savedAt,
                period: HealthInsightPeriod(start: savedAt, end: savedAt, days: 1),
                status: .fresh,
                coreInsight: nil,
                lifestyleLoops: [],
                evidence: [],
                fallbackReason: nil
            ),
            contextHashInput: contextHashInput,
            promptVersion: nil
        )
        cache.save(outcome, for: Calendar.current.startOfDay(for: fixedNow), now: savedAt)
    }

    // MARK: - 纯生成（generate）

    func testGenerateReturnsFreshSnapshotOnSuccess() async throws {
        let provider = MockHealthInsightProvider()
        provider.response = #"{"coreInsight":{"id":"c","domain":"mixed","title":"恢复不足","summary":"摘要","confidence":0.7,"evidenceIds":["health-sleep-20260622"]}}"#
        provider.version = 1

        let service = HealthInsightGenerationService(
            contextBuilder: HealthInsightContextBuilder(dataSource: StubHealthDataSource()),
            provider: provider
        )
        let outcome = await service.generate()

        XCTAssertEqual(outcome.snapshot.status, .fresh)
        XCTAssertNotNil(outcome.snapshot.coreInsight)
        XCTAssertEqual(outcome.promptVersion, 1)
        XCTAssertFalse(outcome.contextHashInput.isEmpty)
    }

    func testGenerateReturnsInsufficientWhenNoSleepData() async {
        let provider = MockHealthInsightProvider()
        let service = HealthInsightGenerationService(
            contextBuilder: HealthInsightContextBuilder(dataSource: EmptyHealthDataSource()),
            provider: provider
        )

        let outcome = await service.generate()

        XCTAssertEqual(outcome.snapshot.status, .insufficientData)
        XCTAssertNil(outcome.snapshot.coreInsight)
        XCTAssertFalse(provider.wasCalled, "数据不足时不应调用 provider")
    }

    func testGenerateReturnsFallbackOnProviderError() async {
        let provider = MockHealthInsightProvider()
        provider.shouldThrow = true

        let service = HealthInsightGenerationService(
            contextBuilder: HealthInsightContextBuilder(dataSource: StubHealthDataSource()),
            provider: provider
        )

        let outcome = await service.generate()

        XCTAssertEqual(outcome.snapshot.status, .fallback)
        // fallback 提供本地规则 core（方案 5.3），lifestyleLoops 为空（不展示伪跨模块）
        XCTAssertNotNil(outcome.snapshot.coreInsight)
        XCTAssertTrue(outcome.snapshot.lifestyleLoops.isEmpty)
        XCTAssertNotNil(outcome.snapshot.fallbackReason)
    }

    // MARK: - 取消≠失败

    func testCancellationErrorDoesNotThrottleOrOverwriteCache() async {
        let provider = makeProvider()
        let scheduler = makeScheduler(provider: provider)

        // 先成功生成一次：今日缓存 + 页面显示 fresh
        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        await scheduler.waitUntilIdle()
        let seededTitle = cache.loadSnapshot(for: Calendar.current.startOfDay(for: fixedNow))?.coreInsight?.title
        XCTAssertNotNil(seededTitle)

        // provider 抛取消：手动刷新绕过新鲜度，命中取消路径
        provider.thrownError = CancellationError()
        scheduler.refreshManually()
        await scheduler.waitUntilIdle()

        XCTAssertFalse(cache.isThrottled(now: fixedNow), "取消不得触发失败节流")
        XCTAssertEqual(
            cache.loadSnapshot(for: Calendar.current.startOfDay(for: fixedNow))?.coreInsight?.title,
            seededTitle,
            "取消不得用保底文案覆盖已有缓存"
        )
        XCTAssertEqual(scheduler.snapshot?.coreInsight?.title, seededTitle, "取消不得改变页面已显示内容")
    }

    func testURLErrorCancelledDoesNotThrottleOrOverwriteCache() async {
        let provider = makeProvider()
        let scheduler = makeScheduler(provider: provider)

        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        await scheduler.waitUntilIdle()
        let seededTitle = cache.loadSnapshot(for: Calendar.current.startOfDay(for: fixedNow))?.coreInsight?.title
        XCTAssertNotNil(seededTitle)

        provider.thrownError = URLError(.cancelled)
        scheduler.refreshManually()
        await scheduler.waitUntilIdle()

        XCTAssertFalse(cache.isThrottled(now: fixedNow), "URL 层取消同样不记失败")
        XCTAssertEqual(scheduler.snapshot?.coreInsight?.title, seededTitle)
    }

    func testRealFailureKeepsThrottleAndDisplay() async {
        let provider = makeProvider()
        let scheduler = makeScheduler(provider: provider)

        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        await scheduler.waitUntilIdle()
        let seededTitle = cache.loadSnapshot(for: Calendar.current.startOfDay(for: fixedNow))?.coreInsight?.title
        XCTAssertNotNil(seededTitle)

        provider.thrownError = APIError.networkUnavailable
        scheduler.refreshManually()
        await scheduler.waitUntilIdle()

        XCTAssertTrue(cache.isThrottled(now: fixedNow), "真失败保持 30 分钟失败节流")
        XCTAssertEqual(
            cache.loadSnapshot(for: Calendar.current.startOfDay(for: fixedNow))?.coreInsight?.title,
            seededTitle,
            "失败不得用保底文案覆盖已有缓存"
        )
        XCTAssertEqual(scheduler.snapshot?.coreInsight?.title, seededTitle, "页面保持已有显示")
    }

    // MARK: - 新鲜度规则

    func testNoTodayCacheGenerates() async {
        let provider = makeProvider()
        let scheduler = makeScheduler(provider: provider)

        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        await scheduler.waitUntilIdle()

        XCTAssertEqual(provider.callCount, 1, "今天没有成功缓存 → 生成")
        XCTAssertEqual(scheduler.snapshot?.status, .fresh)
        XCTAssertNotNil(cache.loadSnapshot(for: Calendar.current.startOfDay(for: fixedNow)), "成功结果写入今日缓存")
    }

    func testRecentCacheWithChangedHashSkipsGeneration() async {
        // 缓存 3 小时前保存、hash 与当前 context 不一致 → 未满 6 小时跳过
        seedTodayCache(contextHashInput: "seed-hash-input", savedAt: fixedNow.addingTimeInterval(-3 * 3600))

        let provider = makeProvider()
        let scheduler = makeScheduler(provider: provider)

        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        await scheduler.waitUntilIdle()

        XCTAssertEqual(provider.callCount, 0, "hash 变了但缓存未满 6 小时 → 跳过，不调模型")
    }

    func testStaleCacheWithChangedHashRegenerates() async {
        // 缓存 7 小时前保存、hash 与当前 context 不一致 → 超过 6 小时重新生成
        seedTodayCache(contextHashInput: "seed-hash-input", savedAt: fixedNow.addingTimeInterval(-7 * 3600))

        let provider = makeProvider()
        let scheduler = makeScheduler(provider: provider)

        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        await scheduler.waitUntilIdle()

        XCTAssertEqual(provider.callCount, 1, "hash 变了且缓存超过 6 小时 → 重新生成")
        XCTAssertEqual(scheduler.snapshot?.status, .fresh)
    }

    // MARK: - 单飞行

    func testConcurrentTriggersCallProviderOnlyOnce() async {
        let provider = makeProvider()
        provider.delayNanos = 100_000_000   // 100ms 挂起点：保证第二次触发时首飞仍在途

        let scheduler = makeScheduler(provider: provider)
        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        scheduler.refreshIfNeeded(trigger: .appBecameActive)
        await scheduler.waitUntilIdle()

        XCTAssertEqual(provider.callCount, 1, "同一时刻重复触发只跑一次")
    }

    // MARK: - 7 天门控（回到前台自动生成）

    func testForegroundRefreshSkipsWhenHealthPageNeverVisited() async {
        let provider = makeProvider()
        let scheduler = makeScheduler(provider: provider, lastVisitAgo: nil)

        scheduler.refreshIfNeeded(trigger: .appBecameActive)
        await scheduler.waitUntilIdle()

        XCTAssertEqual(provider.callCount, 0, "从未访问过健康页 → 回到前台不自动生成")
    }

    func testForegroundRefreshSkipsWhenLastVisitOlderThanSevenDays() async {
        let provider = makeProvider()
        let scheduler = makeScheduler(provider: provider, lastVisitAgo: 8 * 24 * 3600)

        scheduler.refreshIfNeeded(trigger: .appBecameActive)
        await scheduler.waitUntilIdle()

        XCTAssertEqual(provider.callCount, 0, "超过 7 天未访问健康页 → 回到前台不自动生成")
    }

    // MARK: - 数据不足不调模型（后台入口）

    func testBackgroundGenerationSkipsProviderWhenDataInsufficient() async {
        let provider = makeProvider()
        let scheduler = makeScheduler(dataSource: EmptyHealthDataSource(), provider: provider)

        scheduler.seedSnapshotForDisplay()
        XCTAssertEqual(scheduler.snapshot?.status, .fallback, "无缓存时种子为保底文案")

        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        await scheduler.waitUntilIdle()

        XCTAssertEqual(provider.callCount, 0, "数据不足不调模型")
        XCTAssertEqual(scheduler.snapshot?.status, .insufficientData, "无有效缓存时更新为诚实空态")
    }

    // MARK: - 生成在飞状态（健康页「分析中」态的唯一真源，2026-12-25 接回健康页）

    func testIsGeneratingTracksInFlightTask() async {
        let provider = makeProvider()
        provider.delayNanos = 300_000_000   // 300ms 挂起点：断言期间首飞仍在途
        let scheduler = makeScheduler(provider: provider)

        XCTAssertFalse(scheduler.isGenerating, "未发起生成时不在飞")
        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        XCTAssertTrue(scheduler.isGenerating, "发起后同步进入在飞，页面立刻显示「分析中」")
        await scheduler.waitUntilIdle()
        XCTAssertFalse(scheduler.isGenerating, "任务结束必离开在飞态，页面不会停在「分析中」")
    }

    func testIsGeneratingClearsWhenGenerationFails() async {
        let provider = makeProvider()
        provider.shouldThrow = true
        let scheduler = makeScheduler(provider: provider)

        scheduler.seedSnapshotForDisplay()
        scheduler.refreshIfNeeded(trigger: .healthPageAppeared)
        await scheduler.waitUntilIdle()

        XCTAssertFalse(scheduler.isGenerating)
        XCTAssertEqual(scheduler.snapshot?.status, .fallback, "失败保持保底种子：无缓存可显示时页面据此说明「这次分析没有完成」")
    }

    // MARK: - 视图模型接回健康页（页面出现即播种并按需生成）

    func testViewModelLoadSeedsThenShowsGeneratedInsight() async {
        // 让 mock 响应引用上下文里真实存在的低睡眠证据，核心洞察才能通过校验（否则只得到本地兜底 core）
        let windowStart = Calendar.current.date(byAdding: .day, value: -(HealthThresholds.insightWindowDays - 1), to: Calendar.current.startOfDay(for: fixedNow))!
        let sleepEvidenceID = "health-sleep-\(HealthInsightContextBuilder.dayKey(from: windowStart))"
        let provider = makeProvider()
        provider.response = #"{"coreInsight":{"id":"c","domain":"health","title":"恢复不足","summary":"摘要","confidence":0.7,"evidenceIds":["\#(sleepEvidenceID)"]}}"#
        let scheduler = makeScheduler(provider: provider)
        let viewModel = HealthInsightViewModel(scheduler: scheduler)

        XCTAssertEqual(viewModel.displayState(isConsentGranted: true), .waiting(.analyzing), "未播种前不出空卡，按分析中处理")

        viewModel.load()
        await scheduler.waitUntilIdle()

        XCTAssertEqual(viewModel.displayState(isConsentGranted: false), .hidden, "未授权 AI 数据处理：整组卡不出现")
        let state = viewModel.displayState(isConsentGranted: true)
        guard case .content(let core, _) = state else {
            return XCTFail("生成成功后应进入有结论态，实际 \(state)")
        }
        XCTAssertEqual(core?.title, "恢复不足", "通过校验的核心洞察才上卡")
        XCTAssertEqual(core?.evidenceIds, [sleepEvidenceID])
        XCTAssertNotNil(viewModel.periodBadgeText, "有快照即有真实日期范围徽章")
    }
}

// MARK: - 页面展示状态推导与周期徽章（纯函数，不依赖生成链路）

@MainActor
final class HealthInsightDisplayStateTests: XCTestCase {

    private func insight(id: String, kind: HealthInsightKind = .core) -> GeneratedHealthInsight {
        GeneratedHealthInsight(
            id: id,
            kind: kind,
            domain: .health,
            title: "睡眠足的第二天任务完成得更早",
            summary: "近两周睡眠超过 7 小时的日子，上午完成的任务更多。",
            suggestedAction: nil,
            confidence: 0.7,
            evidenceIds: ["health-sleep-2026-12-20"],
            caveat: nil
        )
    }

    private func snapshot(
        status: HealthInsightGenerationStatus,
        core: GeneratedHealthInsight?,
        loops: [GeneratedHealthInsight] = []
    ) -> GeneratedHealthInsightSnapshot {
        GeneratedHealthInsightSnapshot(
            generatedAt: Date(timeIntervalSince1970: 1_815_000_000),
            period: HealthInsightPeriod(start: .distantPast, end: .distantPast, days: HealthThresholds.insightWindowDays),
            status: status,
            coreInsight: core,
            lifestyleLoops: loops,
            evidence: [],
            fallbackReason: nil
        )
    }

    private func resolve(
        _ snapshot: GeneratedHealthInsightSnapshot?,
        isGenerating: Bool = false,
        isConsentGranted: Bool = true
    ) -> HealthInsightDisplayState {
        HealthInsightViewModel.resolve(
            snapshot: snapshot,
            isGenerating: isGenerating,
            isConsentGranted: isConsentGranted
        )
    }

    // MARK: 未授权

    func testHiddenWhenAIDataProcessingNotGranted() {
        let withContent = snapshot(status: .cached, core: insight(id: "core-1"))
        XCTAssertEqual(resolve(withContent, isConsentGranted: false), .hidden, "关闭 AI 的用户不出现洞察卡")
    }

    // MARK: 分析中（不出空卡，也不可能在任务结束后卡住）

    func testNilSnapshotIsAnalyzing() {
        XCTAssertEqual(resolve(nil), .waiting(.analyzing))
    }

    func testFallbackSeedWhileGeneratingIsAnalyzing() {
        let seed = snapshot(status: .fallback, core: HealthInsightFallbackBuilder().buildFallbackCore(now: Date()))
        XCTAssertEqual(resolve(seed, isGenerating: true), .waiting(.analyzing))
    }

    func testCachedInsightKeepsShowingWhileRefreshing() {
        let core = insight(id: "core-1")
        XCTAssertEqual(
            resolve(snapshot(status: .cached, core: core), isGenerating: true),
            .content(core: core, loops: []),
            "刷新在途时保留旧结论，不退回「分析中」"
        )
    }

    // MARK: 无数据 / 没完成 / 没发现

    func testInsufficientDataIsHonestEmptyState() {
        XCTAssertEqual(resolve(snapshot(status: .insufficientData, core: nil)), .waiting(.insufficientData))
    }

    func testFallbackSeedIdleIsNotFinished() {
        let seed = snapshot(status: .fallback, core: HealthInsightFallbackBuilder().buildFallbackCore(now: Date()))
        XCTAssertEqual(resolve(seed), .waiting(.failed), "无缓存的保底种子且没有生成在跑 = 最近一次没跑完")
    }

    func testFreshWithoutVerifiedInsightIsNothingFound() {
        let fallbackCore = HealthInsightFallbackBuilder().buildFallbackCore(now: Date())
        XCTAssertEqual(resolve(snapshot(status: .fresh, core: fallbackCore)), .waiting(.nothingFound))
        XCTAssertEqual(resolve(snapshot(status: .cached, core: nil)), .waiting(.nothingFound))
    }

    // MARK: 有真结论

    func testVerifiedCoreShowsAsContent() {
        let core = insight(id: "core-recovery-1")
        XCTAssertEqual(resolve(snapshot(status: .fresh, core: core)), .content(core: core, loops: []))
    }

    func testFallbackCoreWithLoopsShowsLoopsOnly() {
        // 11-10 诊断 P0：本地兜底话不是真洞察，不算结论；通过校验的生活闭环照常上卡
        let fallbackCore = HealthInsightFallbackBuilder().buildFallbackCore(now: Date())
        let loop = insight(id: "loop-sleep-task-1", kind: .lifestyleLoop)
        XCTAssertEqual(
            resolve(snapshot(status: .fresh, core: fallbackCore, loops: [loop])),
            .content(core: nil, loops: [loop])
        )
    }

    // MARK: 周期徽章日期（跟随语言；止日 = 窗口内最后一天，period.end 是开区间上界）
    // 日期部分来自显式传入的 locale；外层「近 N 天 ·」的句式跟测试宿主语言走，
    // 所以英文用例只断言日期片段，不断言整句。

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day))!
    }

    func testBadgeShowsInclusiveLastDayInChinese() {
        let period = HealthInsightPeriod(start: date(2026, 12, 12), end: date(2026, 12, 26), days: 14)
        let text = HealthInsightViewModel.periodBadgeText(for: period, locale: Locale(identifier: "zh_CN"))
        XCTAssertTrue(text.hasSuffix("12月12日–12月25日"), "实际：\(text)")
        XCTAssertTrue(text.contains("14"), "天数来自快照真实窗口：\(text)")
        XCTAssertFalse(text.contains("2026年"), "同年窗口不带年份：\(text)")
    }

    func testBadgeShowsInclusiveLastDayInEnglish() {
        let period = HealthInsightPeriod(start: date(2026, 12, 12), end: date(2026, 12, 26), days: 14)
        let text = HealthInsightViewModel.periodBadgeText(for: period, locale: Locale(identifier: "en_US"))
        XCTAssertTrue(text.contains("Dec 12") && text.contains("Dec 25"), "实际：\(text)")
        XCTAssertFalse(text.contains("Dec 26"), "止日是窗口内最后一天，不能多显示一天：\(text)")
    }

    func testCrossYearBadgeCarriesYearOnBothEnds() {
        let period = HealthInsightPeriod(start: date(2025, 12, 30), end: date(2026, 1, 13), days: 14)
        let zh = HealthInsightViewModel.periodBadgeText(for: period, locale: Locale(identifier: "zh_CN"))
        XCTAssertTrue(zh.hasSuffix("2025年12月30日–2026年1月12日"), "实际：\(zh)")
        let en = HealthInsightViewModel.periodBadgeText(for: period, locale: Locale(identifier: "en_US"))
        XCTAssertTrue(en.contains("Dec 30, 2025") && en.contains("Jan 12, 2026"), "实际：\(en)")
    }

    // MARK: 现状说明句（每态都有话说，不出空白卡）

    func testEveryWaitReasonHasALine() {
        for reason in [HealthInsightWaitReason.analyzing, .insufficientData, .failed, .nothingFound] {
            XCTAssertFalse(reason.line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(reason) 缺少现状说明")
        }
    }
}

// MARK: - Mock Provider

@MainActor
final class MockHealthInsightProvider: AIProvider {
    var lastCallLog: LLMCallLog?

    var response: String = "{}"
    var version: Int? = nil
    var shouldThrow = false
    /// 优先于 shouldThrow 的显式错误（取消/URLError 注入用）。
    var thrownError: (any Error)?
    /// 模拟在途生成（单飞行测试的挂起点）。
    var delayNanos: UInt64 = 0
    private(set) var wasCalled = false
    private(set) var callCount = 0

    func generateHealthInsight(contextJSON: String) async throws -> HealthInsightGenerationResult {
        wasCalled = true
        callCount += 1
        if let thrownError {
            throw thrownError
        }
        if shouldThrow {
            throw APIError.serverError("mock 生成失败")
        }
        if delayNanos > 0 {
            try await Task.sleep(nanoseconds: delayNanos)
        }
        return HealthInsightGenerationResult(rawResponse: response, promptVersion: version)
    }

    func parseUserInput(_ input: String, context: UserContext) async throws -> ParsedResult {
        throw APIError.serverError("not implemented")
    }

    func chat(messages: [ChatMessageDTO], userContext: UserContext) async throws -> String {
        throw APIError.serverError("not implemented")
    }

    func chatStreaming(
        messages: [ChatMessageDTO],
        userContext: UserContext,
        systemContextOverride: String?,
        promptType: PromptManager.PromptType
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: APIError.serverError("not implemented"))
        }
    }
}

// MARK: - Stub DataSources

/// 提供一天低睡眠数据（isDataSufficient=true）。
private struct StubHealthDataSource: HealthInsightDataSource {
    func dailySleep(from start: Date, to end: Date) async -> [DailyHealthData] {
        [DailyHealthData(date: start, value: 5.5)]
    }
    func dailySteps(from start: Date, to end: Date) async -> [DailyHealthData] { [] }
    func dailyStand(from start: Date, to end: Date) async -> [DailyHealthData] { [] }
    func dailyActive(from start: Date, to end: Date) async -> [DailyHealthData] { [] }
    func dailyWorkouts(from start: Date, to end: Date) async -> [DailyWorkoutData] { [] }
    func financeRecords(from start: Date, to end: Date) async -> [HealthInsightFinanceRecord] { [] }
    func habitDailyCompletion(from start: Date, to end: Date) async -> [HealthInsightHabitRecord] { [] }
    func taskDailyCompletion(from start: Date, to end: Date) async -> [HealthInsightTaskRecord] { [] }
    func thoughtDailyCount(from start: Date, to end: Date) async -> [HealthInsightThoughtRecord] { [] }
}

/// 无任何健康数据（isDataSufficient=false）。
private struct EmptyHealthDataSource: HealthInsightDataSource {
    func dailySleep(from start: Date, to end: Date) async -> [DailyHealthData] { [] }
    func dailySteps(from start: Date, to end: Date) async -> [DailyHealthData] { [] }
    func dailyStand(from start: Date, to end: Date) async -> [DailyHealthData] { [] }
    func dailyActive(from start: Date, to end: Date) async -> [DailyHealthData] { [] }
    func dailyWorkouts(from start: Date, to end: Date) async -> [DailyWorkoutData] { [] }
    func financeRecords(from start: Date, to end: Date) async -> [HealthInsightFinanceRecord] { [] }
    func habitDailyCompletion(from start: Date, to end: Date) async -> [HealthInsightHabitRecord] { [] }
    func taskDailyCompletion(from start: Date, to end: Date) async -> [HealthInsightTaskRecord] { [] }
    func thoughtDailyCount(from start: Date, to end: Date) async -> [HealthInsightThoughtRecord] { [] }
}
