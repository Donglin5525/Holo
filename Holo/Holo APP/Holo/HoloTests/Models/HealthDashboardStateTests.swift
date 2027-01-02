//
//  HealthDashboardStateTests.swift
//  HoloTests
//
//  健康模块展示状态测试
//

import XCTest
import HealthKit
@testable import Holo

final class HealthDashboardStateTests: XCTestCase {

    func testSleepSampleAggregatorDoesNotDoubleCountOverlappingStages() {
        let calendar = Calendar(identifier: .gregorian)
        let base = calendar.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 2))!
        let samples = [
            HealthSleepSampleAggregator.Interval(
                start: base,
                end: base.addingTimeInterval(6 * 3600)
            ),
            HealthSleepSampleAggregator.Interval(
                start: base,
                end: base.addingTimeInterval(2 * 3600)
            ),
            HealthSleepSampleAggregator.Interval(
                start: base.addingTimeInterval(2 * 3600),
                end: base.addingTimeInterval(4 * 3600)
            ),
            HealthSleepSampleAggregator.Interval(
                start: base.addingTimeInterval(4 * 3600),
                end: base.addingTimeInterval(6 * 3600)
            )
        ]

        XCTAssertEqual(HealthSleepSampleAggregator.totalHours(for: samples), 6, accuracy: 0.001)
    }

    func testStandHourAggregatorCountsUniqueHours() {
        let calendar = Calendar(identifier: .gregorian)
        let base = calendar.date(from: DateComponents(year: 2026, month: 6, day: 8, hour: 9))!
        let window = HealthSleepSampleAggregator.Interval(
            start: calendar.startOfDay(for: base),
            end: calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: base))!
        )
        let samples = [
            HKCategorySample(
                type: HKObjectType.categoryType(forIdentifier: .appleStandHour)!,
                value: HKCategoryValueAppleStandHour.stood.rawValue,
                start: base,
                end: base.addingTimeInterval(3600)
            ),
            HKCategorySample(
                type: HKObjectType.categoryType(forIdentifier: .appleStandHour)!,
                value: HKCategoryValueAppleStandHour.stood.rawValue,
                start: base.addingTimeInterval(20 * 60),
                end: base.addingTimeInterval(3600)
            ),
            HKCategorySample(
                type: HKObjectType.categoryType(forIdentifier: .appleStandHour)!,
                value: HKCategoryValueAppleStandHour.stood.rawValue,
                start: base.addingTimeInterval(3600),
                end: base.addingTimeInterval(2 * 3600)
            )
        ]

        XCTAssertEqual(HealthStandHourAggregator.stoodHours(for: samples, in: window), 2)
    }

    func testBodyScoreUsesWeightedProgressAndCapsAtOneHundred() {
        let snapshot = HealthDashboardSnapshot(
            steps: HealthMetricSnapshot(type: .steps, value: 8_000, availability: .available),
            sleep: HealthMetricSnapshot(type: .sleep, value: 8, availability: .available),
            workout: HealthMetricSnapshot(type: .workout, value: 45, availability: .available),
            standOrActivity: HealthMetricSnapshot(type: .standHours, value: 18, availability: .available),
            dataSourceState: .connected
        )

        // 运动不参与身体分数（45 分钟满进度但分数与三指标口径一致）
        XCTAssertEqual(snapshot.bodyScore, 94)
    }

    func testBodyScoreIsNilWhenNoReliableDataExists() {
        let snapshot = HealthDashboardSnapshot(
            steps: HealthMetricSnapshot(type: .steps, value: 0, availability: .noData),
            sleep: HealthMetricSnapshot(type: .sleep, value: 0, availability: .noData),
            workout: HealthMetricSnapshot(type: .workout, value: 0, availability: .noData),
            standOrActivity: HealthMetricSnapshot(type: .standHours, value: 0, availability: .unsupported),
            dataSourceState: .connected
        )

        XCTAssertNil(snapshot.bodyScore)
        XCTAssertEqual(snapshot.bodyScoreText, "—")
        XCTAssertEqual(snapshot.goalCompletionDisplayText, "—")
        XCTAssertEqual(snapshot.goalCompletionAccessibilityValue, "暂无数据")
        XCTAssertEqual(snapshot.statusTitle, "等待健康数据")
        XCTAssertEqual(snapshot.verdictText, "Apple Health 里还没有这一天的记录。")
    }

    /// 至少两项有数据才出分：单项折算=单项完成度，走满一万步就 100 分不代表身体状态
    func testBodyScoreRequiresAtLeastTwoReliableMetrics() {
        let stepsOnly = HealthDashboardSnapshot(
            steps: HealthMetricSnapshot(type: .steps, value: 10_000, availability: .available),
            sleep: HealthMetricSnapshot(type: .sleep, value: 0, availability: .noData),
            workout: HealthMetricSnapshot(type: .workout, value: 0, availability: .noData),
            standOrActivity: HealthMetricSnapshot(type: .standHours, value: 0, availability: .noData),
            dataSourceState: .connected
        )

        XCTAssertNil(stepsOnly.bodyScore)
        XCTAssertEqual(stepsOnly.goalCompletionDisplayText, "—")
        XCTAssertEqual(stepsOnly.statusTitle, "数据不全")
        XCTAssertEqual(stepsOnly.verdictText, "只有步数有记录，暂不计算目标达成度。")
        XCTAssertNil(stepsOnly.scoringBadgeText)

        // 两项可用即出分；缺项时徽章必须注明按几项算，且不得暗示第三项达标
        let twoItems = HealthDashboardSnapshot(
            steps: HealthMetricSnapshot(type: .steps, value: 10_000, availability: .available),
            sleep: HealthMetricSnapshot(type: .sleep, value: 8, availability: .available),
            workout: HealthMetricSnapshot(type: .workout, value: 0, availability: .noData),
            standOrActivity: HealthMetricSnapshot(type: .standHours, value: 0, availability: .noData),
            dataSourceState: .connected
        )

        XCTAssertNotNil(twoItems.bodyScore)
        XCTAssertEqual(twoItems.bodyScore, 100)
        XCTAssertEqual(twoItems.goalCompletionDisplayText, "100%")
        XCTAssertEqual(twoItems.scoringRingCount, 2)
        XCTAssertEqual(twoItems.scoringBadgeText, "按 2 项算")
        XCTAssertEqual(twoItems.statusTitle, "已记录的两项均达标")
        XCTAssertEqual(twoItems.verdictText, "站立暂无记录。")
    }

    func testGoalCompletionStatusThresholds() {
        // 阈值 44 / 45 / 69 / 70 / 84 / 85
        // 三项全可用：steps 0.30, sleep 0.45, stand 0.25 -> 若三项等进度 p，score = round(p * 100)
        func snapshot(uniformPercent: Double) -> HealthDashboardSnapshot {
            makeRingSnapshot(
                steps: 10_000 * uniformPercent,
                sleep: 8 * uniformPercent,
                stand: 12 * uniformPercent
            )
        }

        let s44 = snapshot(uniformPercent: 0.44)
        XCTAssertEqual(s44.bodyScore, 44)
        XCTAssertEqual(s44.statusTitle, "目标刚起步")
        XCTAssertEqual(s44.goalCompletionDisplayText, "44%")

        let s45 = snapshot(uniformPercent: 0.45)
        XCTAssertEqual(s45.bodyScore, 45)
        XCTAssertEqual(s45.statusTitle, "目标推进中")

        let s69 = snapshot(uniformPercent: 0.69)
        XCTAssertEqual(s69.bodyScore, 69)
        XCTAssertEqual(s69.statusTitle, "目标推进中")

        let s70 = snapshot(uniformPercent: 0.70)
        XCTAssertEqual(s70.bodyScore, 70)
        XCTAssertEqual(s70.statusTitle, "目标已完成大半")

        let s84 = snapshot(uniformPercent: 0.84)
        XCTAssertEqual(s84.bodyScore, 84)
        XCTAssertEqual(s84.statusTitle, "目标已完成大半")

        let s85 = snapshot(uniformPercent: 0.85)
        XCTAssertEqual(s85.bodyScore, 85)
        XCTAssertEqual(s85.statusTitle, "接近目标")
        XCTAssertEqual(s85.goalCompletionAccessibilityValue, "85%")
    }

    func testGoalCompletionSample81AndWorkoutIndependence() {
        // 步数 5,184 (差 4,816 步)，站立 12 (达标)，睡眠 7.2 (0.9) -> 0.5184*30 + 0.9*45 + 1*25 = 15.552 + 40.5 + 25 = 81.052 -> 81
        let base = HealthDashboardSnapshot(
            steps: HealthMetricSnapshot(type: .steps, value: 5_184, availability: .available),
            sleep: HealthMetricSnapshot(type: .sleep, value: 7.2, availability: .available),
            workout: HealthMetricSnapshot(type: .workout, value: 0, availability: .noData),
            standOrActivity: HealthMetricSnapshot(type: .standHours, value: 12, availability: .available),
            dataSourceState: .connected
        )
        let withWorkout = HealthDashboardSnapshot(
            steps: base.steps,
            sleep: base.sleep,
            workout: HealthMetricSnapshot(type: .workout, value: 60, availability: .available),
            standOrActivity: base.standOrActivity,
            dataSourceState: .connected
        )

        XCTAssertEqual(base.bodyScore, 81)
        XCTAssertEqual(base.goalCompletionDisplayText, "81%")
        XCTAssertEqual(base.statusTitle, "目标已完成大半")
        XCTAssertEqual(base.verdictClauses, ["站立已达标，", "步数还差 4,816 步。"])
        XCTAssertFalse(base.statusTitle.contains("今日"))
        XCTAssertFalse(base.statusTitle.contains("状态不错"))
        XCTAssertFalse(base.verdictText.contains("身体分"))

        XCTAssertEqual(withWorkout.bodyScore, base.bodyScore)
        XCTAssertEqual(withWorkout.statusTitle, base.statusTitle)
        XCTAssertEqual(withWorkout.goalCompletionDisplayText, base.goalCompletionDisplayText)
    }

    func testRoundedFullScoreWithGapDoesNotClaimAllMet() {
        // 步数 9,980 (0.998 * 30 = 29.94) + 睡眠 8 (45) + 站立 12 (25) = 99.94 -> 四舍五入 100，但步数仍差 20 步
        let snapshot = makeRingSnapshot(steps: 9_980, sleep: 8, stand: 12)
        XCTAssertEqual(snapshot.bodyScore, 100)
        XCTAssertFalse(snapshot.areReliableGoalsMet)
        XCTAssertTrue(snapshot.isRoundedFullWithGap)
        XCTAssertEqual(snapshot.goalCompletionDisplayText, "<100%")
        XCTAssertEqual(snapshot.goalCompletionAccessibilityValue, "接近百分之百")
        XCTAssertEqual(snapshot.statusTitle, "接近目标")
        XCTAssertEqual(snapshot.verdictText, "睡眠、站立已达标，步数还差 20 步。")
    }

    func testStandFallbackActivityParticipatesInGoalCompletion() {
        let fallback = HealthDashboardSnapshot.standOrActivitySnapshot(
            standHours: 0,
            activeMinutes: 30,
            standAvailability: .unsupported
        )
        let snapshot = HealthDashboardSnapshot(
            steps: HealthMetricSnapshot(type: .steps, value: 10_000, availability: .available),
            sleep: HealthMetricSnapshot(type: .sleep, value: 8, availability: .available),
            workout: HealthMetricSnapshot(type: .workout, value: 0, availability: .noData),
            standOrActivity: fallback,
            dataSourceState: .connected
        )
        XCTAssertEqual(snapshot.standOrActivity.type, .activeMinutes)
        XCTAssertEqual(snapshot.scoringRingCount, 3)
        XCTAssertEqual(snapshot.scoringBadgeText, "按 3 项算")
        XCTAssertEqual(snapshot.bodyScore, 100)
        XCTAssertEqual(snapshot.statusTitle, "三项目标均已达成")
        XCTAssertTrue(snapshot.verdictClauses.isEmpty)
    }

    /// 阅读动线（睡眠优先）：指标行为 睡眠→步数→运动→站立
    func testMetricsOrderIsSleepFirst() {
        let snapshot = HealthDashboardSnapshot(
            steps: HealthMetricSnapshot(type: .steps, value: 10_000, availability: .available),
            sleep: HealthMetricSnapshot(type: .sleep, value: 8, availability: .available),
            workout: HealthMetricSnapshot(type: .workout, value: 30, availability: .available),
            standOrActivity: HealthMetricSnapshot(type: .standHours, value: 12, availability: .available),
            dataSourceState: .connected
        )

        XCTAssertEqual(snapshot.metrics.map(\.type), [.sleep, .steps, .workout, .standHours])
        XCTAssertEqual(snapshot.ringMetrics.count, 3)
    }

    func testStandFallbackUsesActiveMinutesWhenStandIsUnsupported() {
        let fallback = HealthDashboardSnapshot.standOrActivitySnapshot(
            standHours: 0,
            activeMinutes: 24,
            standAvailability: .unsupported
        )

        XCTAssertEqual(fallback.type, .activeMinutes)
        XCTAssertEqual(fallback.value, 24)
        XCTAssertEqual(fallback.availability, .available)
        XCTAssertEqual(fallback.title, "活动")
    }

    func testConnectedDataSourceCopyMentionsReadOnlySync() {
        XCTAssertEqual(HealthDataSourceState.connected.title, "Apple Health 已连接")
        XCTAssertEqual(HealthDataSourceState.connected.subtitle, "只读同步 · 步数 / 睡眠 / 站立")
        XCTAssertEqual(HealthDataSourceState.connected.badgeText, "在线")
    }

    // MARK: - 今天卡判词（方案 A：一句话说清达标了什么、差在哪）

    private func makeRingSnapshot(
        steps: Double,
        sleep: Double,
        stand: Double
    ) -> HealthDashboardSnapshot {
        HealthDashboardSnapshot(
            steps: HealthMetricSnapshot(type: .steps, value: steps, availability: steps > 0 ? .available : .noData),
            sleep: HealthMetricSnapshot(type: .sleep, value: sleep, availability: sleep > 0 ? .available : .noData),
            workout: HealthMetricSnapshot(type: .workout, value: 0, availability: .noData),
            standOrActivity: HealthMetricSnapshot(type: .standHours, value: stand, availability: stand > 0 ? .available : .noData),
            dataSourceState: .connected
        )
    }

    func testVerdictNamesMetMetricsAndWorstGap() {
        // 步数、站立达标，睡眠 7/8 差 1 小时（整数小时不带小数）
        let snapshot = makeRingSnapshot(steps: 10_000, sleep: 7, stand: 12)
        XCTAssertEqual(snapshot.verdictText, "步数、站立已达标，睡眠还差 1 小时。")
        // 分行版：达标一句、差距一句（整段换行会把「睡眠」拆开）
        XCTAssertEqual(snapshot.verdictClauses, ["步数、站立已达标，", "睡眠还差 1 小时。"])
        XCTAssertEqual(snapshot.scoringBadgeText, "按 3 项算")
    }

    func testVerdictWhenNothingMetSpeaksGapOnly() {
        // 三项都没达标：完成度最低的是步数（0.3），判词只说它差多少
        let snapshot = makeRingSnapshot(steps: 3_000, sleep: 5, stand: 4)
        XCTAssertEqual(snapshot.verdictText, "步数还差 7,000 步。")
    }

    func testVerdictWhenAllRingMetricsMet() {
        let snapshot = makeRingSnapshot(steps: 10_000, sleep: 8, stand: 12)
        XCTAssertEqual(snapshot.statusTitle, "三项目标均已达成")
        XCTAssertTrue(snapshot.verdictClauses.isEmpty)
        XCTAssertEqual(snapshot.verdictText, "")
    }

    func testGapTextFormats() {
        // 步数差值向上取整、千分位
        XCTAssertEqual(
            HealthMetricSnapshot(type: .steps, value: 8_400, availability: .available).gapText,
            "1,600 步"
        )
        // 半小时保留一位小数
        XCTAssertEqual(
            HealthMetricSnapshot(type: .sleep, value: 7.5, availability: .available).gapText,
            "0.5 小时"
        )
        // 已达标无差值
        XCTAssertNil(HealthMetricSnapshot(type: .standHours, value: 12, availability: .available).gapText)
    }

    // MARK: - 授权状态机（防止授权失败后永久锁死）

    func testAuthorizationRequestSuccessMarksRequestedAndConnected() {
        let resolved = HealthRepository.resolveAuthorizationRequestResult(
            success: true,
            hasError: false,
            wasRequested: false,
            hasAnyFetchedData: false,
            currentState: .notRequested
        )

        XCTAssertTrue(resolved.hasRequestedPermission)
        XCTAssertTrue(resolved.isAuthorized)
        XCTAssertEqual(resolved.dataSourceState, .connected)
        XCTAssertTrue(resolved.shouldFetch)
    }

    func testAuthorizationRequestFailureDoesNotLockPermissionFlag() {
        let resolved = HealthRepository.resolveAuthorizationRequestResult(
            success: false,
            hasError: true,
            wasRequested: false,
            hasAnyFetchedData: false,
            currentState: .notRequested
        )

        XCTAssertFalse(resolved.hasRequestedPermission)
        XCTAssertFalse(resolved.isAuthorized)
        XCTAssertEqual(resolved.dataSourceState, .denied)
        XCTAssertFalse(resolved.shouldFetch)
    }

    func testAuthorizationRequestFailurePreservesConnectedStateWhenDataExists() {
        let resolved = HealthRepository.resolveAuthorizationRequestResult(
            success: false,
            hasError: true,
            wasRequested: true,
            hasAnyFetchedData: true,
            currentState: .partiallyConnected
        )

        XCTAssertTrue(resolved.hasRequestedPermission)
        XCTAssertTrue(resolved.isAuthorized)
        XCTAssertEqual(resolved.dataSourceState, .partiallyConnected)
        XCTAssertFalse(resolved.shouldFetch)
    }

    func testAuthorizationCheckResetsStaleFlagWhenSystemSaysShouldRequest() {
        let reset = HealthRepository.resolveAuthorizationCheck(
            requestStatus: .shouldRequest,
            wasRequested: true,
            hasAnyFetchedData: false,
            currentState: .connected
        )

        XCTAssertFalse(reset.hasRequestedPermission)
        XCTAssertFalse(reset.isAuthorized)
        XCTAssertEqual(reset.dataSourceState, .notRequested)

        let kept = HealthRepository.resolveAuthorizationCheck(
            requestStatus: .unnecessary,
            wasRequested: true,
            hasAnyFetchedData: false,
            currentState: .notRequested
        )

        XCTAssertTrue(kept.hasRequestedPermission)
        XCTAssertTrue(kept.isAuthorized)
        XCTAssertEqual(kept.dataSourceState, .connected)
    }

    func testResolveDataSourceStateAfterFetchDoesNotMisreportPartiallyConnectedWhenNoNewReadTypes() {
        // 已申请过全部健康权限、系统无未请求新指标，即便今天部分指标无数据也应为 connected
        let connected = HealthRepository.resolveDataSourceStateAfterFetch(
            hasRequestedPermission: true,
            hasPendingNewReadTypes: false,
            hasAnyAvailableMetric: true,
            currentState: .connected
        )
        XCTAssertEqual(connected, .connected)

        // 仅当系统存在尚未请求过的新增指标时，才提示 partiallyConnected 引导补全
        let pendingNew = HealthRepository.resolveDataSourceStateAfterFetch(
            hasRequestedPermission: true,
            hasPendingNewReadTypes: true,
            hasAnyAvailableMetric: true,
            currentState: .connected
        )
        XCTAssertEqual(pendingNew, .partiallyConnected)
    }

    // MARK: - 分层睡眠文案（主睡眠 + 小睡拆解与归属说明）

    private func makeTestSleepSession(
        kind: HealthNightSession.Kind,
        hours: Double,
        status: HealthNightSession.StageStatus = .staged
    ) -> HealthNightSession {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(hours * 3600)
        return HealthNightSession(
            kind: kind,
            start: start,
            asleepEnd: end,
            bedStart: nil,
            sessionEnd: end,
            asleepSeconds: hours * 3600,
            timeline: [],
            stageHours: nil,
            awakeInterruptions: nil,
            sources: [HealthSleepSource(name: "Watch", bundleID: nil, deviceName: nil)],
            stageStatus: status,
            candidates: [],
            excludedFromTrends: false,
            excludedFromClockTrends: false,
            possiblyIncomplete: false,
            timezoneID: TimeZone.current.identifier
        )
    }

    func testSleepBreakdownAndAttributionTexts() {
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let tz = TimeZone.current.identifier

        // 1. 仅有主睡眠：不显示多余拆解行
        let mainOnly = HealthNightSleepRecord(
            endDate: day,
            mainSession: makeTestSleepSession(kind: .main, hours: 7.0),
            extraSessions: [],
            mainAmbiguous: false,
            presentationTimezoneID: tz,
            timezoneVerified: true
        )
        XCTAssertNil(HealthDetailView.sleepBreakdownText(for: mainOnly))
        XCTAssertEqual(HealthDetailView.sleepAttributionText(for: mainOnly), "按记录结束日归属")

        // 2. 主睡眠 + 小睡
        let mainAndNap = HealthNightSleepRecord(
            endDate: day,
            mainSession: makeTestSleepSession(kind: .main, hours: 7.0),
            extraSessions: [makeTestSleepSession(kind: .nap, hours: 0.5)],
            mainAmbiguous: false,
            presentationTimezoneID: tz,
            timezoneVerified: true
        )
        XCTAssertEqual(HealthDetailView.sleepBreakdownText(for: mainAndNap), "夜间主睡眠 7小时 · 小睡 30分钟")
        XCTAssertEqual(HealthDetailView.sleepAttributionText(for: mainAndNap), "按记录结束日归属 · 含小睡")

        // 3. 主睡眠 + 小睡 + 其他睡眠
        let mainNapOther = HealthNightSleepRecord(
            endDate: day,
            mainSession: makeTestSleepSession(kind: .main, hours: 7.0),
            extraSessions: [
                makeTestSleepSession(kind: .nap, hours: 0.5),
                makeTestSleepSession(kind: .otherSleep, hours: 1.0)
            ],
            mainAmbiguous: false,
            presentationTimezoneID: tz,
            timezoneVerified: true
        )
        XCTAssertEqual(HealthDetailView.sleepBreakdownText(for: mainNapOther), "夜间主睡眠 7小时 · 小睡 30分钟 · 其他 1小时")
        XCTAssertEqual(HealthDetailView.sleepAttributionText(for: mainNapOther), "按记录结束日归属 · 含小睡")

        // 4. 并列双长睡（无主睡眠）
        let ambiguous = HealthNightSleepRecord(
            endDate: day,
            mainSession: nil,
            extraSessions: [
                makeTestSleepSession(kind: .otherSleep, hours: 4.0),
                makeTestSleepSession(kind: .otherSleep, hours: 4.0)
            ],
            mainAmbiguous: true,
            presentationTimezoneID: tz,
            timezoneVerified: true
        )
        XCTAssertEqual(HealthDetailView.sleepBreakdownText(for: ambiguous), "共 2 段睡眠合计 · 暂未区分主睡眠")
        XCTAssertEqual(HealthDetailView.sleepAttributionText(for: ambiguous), "按记录结束日归属 · 含全部睡眠段")

        // 5. 仅小睡（无主睡眠）
        let napOnly = HealthNightSleepRecord(
            endDate: day,
            mainSession: nil,
            extraSessions: [makeTestSleepSession(kind: .nap, hours: 1.0 / 3.0)],
            mainAmbiguous: false,
            presentationTimezoneID: tz,
            timezoneVerified: true
        )
        XCTAssertEqual(HealthDetailView.sleepBreakdownText(for: napOnly), "仅记录小睡 · 暂无夜间主睡眠")
        XCTAssertEqual(HealthDetailView.sleepAttributionText(for: napOnly), "按记录结束日归属 · 含小睡")
    }

}
