import XCTest
@testable import Holo

final class SharedUnderstandingBaseTests: XCTestCase {

    private func makeCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        return cal
    }

    private func makeDate(
        year: Int = 2026,
        month: Int = 12,
        day: Int = 5,
        hour: Int = 12,
        minute: Int = 0,
        calendar: Calendar
    ) -> Date {
        calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: 0
        )) ?? Date()
    }

    // 1. 刚性支出识别：关键词 + 分期/长期项目标志 + 90天跨月同额大额周期 + 代买报销
    func testRigidExpenseIsolation_KeywordsInstallmentAndRecurring() {
        let cal = makeCalendar()
        let now = makeDate(day: 5, hour: 12, calendar: cal)

        let inputs = [
            FinanceFeatureInput(
                id: "rent",
                note: "12月房租",
                categoryName: "居住",
                occurredAt: makeDate(day: 4, hour: 10, calendar: cal),
                isMidnightDefault: false,
                amount: 4800
            ),
            FinanceFeatureInput(
                id: "inst",
                note: "耳机分期",
                categoryName: "数码",
                occurredAt: makeDate(day: 4, hour: 15, calendar: cal),
                isMidnightDefault: false,
                amount: 600,
                isFixedOrRecurring: true
            ),
            FinanceFeatureInput(
                id: "proxy",
                note: "帮同事代买午餐",
                categoryName: "餐饮",
                occurredAt: makeDate(day: 4, hour: 12, calendar: cal),
                isMidnightDefault: false,
                amount: 120
            ),
            // 跨月同额大额账单（无刚性关键词，但连续两月金额在 ±15% 内且 >= 300）
            FinanceFeatureInput(
                id: "gym_nov",
                note: "月度私教卡",
                categoryName: "运动",
                occurredAt: makeDate(month: 11, day: 5, hour: 19, calendar: cal),
                isMidnightDefault: false,
                amount: 1200
            ),
            FinanceFeatureInput(
                id: "gym_dec",
                note: "月度私教卡",
                categoryName: "运动",
                occurredAt: makeDate(month: 12, day: 4, hour: 19, calendar: cal),
                isMidnightDefault: false,
                amount: 1250
            ),
            FinanceFeatureInput(
                id: "coffee",
                note: "咖啡",
                categoryName: "饮品",
                occurredAt: makeDate(day: 4, hour: 15, calendar: cal),
                isMidnightDefault: false,
                amount: 28
            )
        ]

        let classes = HoloExpenseRigidityClassifier.classify(inputs, now: now, calendar: cal)
        XCTAssertEqual(classes["rent"], .rigid)
        XCTAssertEqual(classes["inst"], .rigid)
        XCTAssertEqual(classes["proxy"], .proxyOrOrg)
        XCTAssertEqual(classes["gym_nov"], .rigid)
        XCTAssertEqual(classes["gym_dec"], .rigid)
        XCTAssertEqual(classes["coffee"], .discretionary)
    }

    // 2. 财务可控消费对比：刚性账单绝不拉高昨日可控消费基线，且原始金额只留本地槽位
    func testFinanceDiscretionaryAnalysis_ExcludesRigidFromBaselineAndKeepsAmountsLocal() {
        let cal = makeCalendar()
        let now = makeDate(month: 12, day: 5, hour: 10, calendar: cal)
        var inputs: [FinanceFeatureInput] = []

        // 10 天可控消费基线，每日约 ¥60
        for offset in 2...11 {
            let dayDate = cal.date(byAdding: .day, value: -offset, to: now) ?? now
            inputs.append(FinanceFeatureInput(
                id: "base_\(offset)",
                note: "午餐",
                categoryName: "餐饮",
                occurredAt: dayDate,
                isMidnightDefault: false,
                amount: 60
            ))
        }

        // 昨日：1 笔 ¥5000 房租（刚性） + 1 笔 ¥50 晚餐（可控，属于常态）
        let yesterday = cal.date(byAdding: .day, value: -1, to: now) ?? now
        inputs.append(FinanceFeatureInput(
            id: "y_rent",
            note: "房租",
            categoryName: "居住",
            occurredAt: yesterday,
            isMidnightDefault: false,
            amount: 5000
        ))
        inputs.append(FinanceFeatureInput(
            id: "y_dinner",
            note: "晚餐",
            categoryName: "餐饮",
            occurredAt: yesterday,
            isMidnightDefault: false,
            amount: 50
        ))

        let analysis = HoloExpenseRigidityClassifier.analyzeDiscretionary(inputs, now: now, calendar: cal)
        XCTAssertEqual(analysis.summary.yesterdayRigidCount, 1)
        XCTAssertEqual(analysis.summary.yesterdayDiscretionaryCount, 1)
        XCTAssertEqual(analysis.summary.yesterdayVsBaselineLevel, "normal")
        XCTAssertEqual(analysis.summary.yesterdayRigidLabels, ["房租"])
        XCTAssertEqual(analysis.localSlots["finance.yesterday_discretionary"], "¥50")
        XCTAssertEqual(analysis.localSlots["finance.yesterday_rigid_total"], "¥5000")
        // 脱敏结论中不泄露 ¥5000 等具体金额
        let conclusion = analysis.summary.deterministicConclusion ?? ""
        XCTAssertFalse(conclusion.contains("5000"))
        XCTAssertFalse(conclusion.contains("50"))
    }

    // 3. 习惯节律：补签与跨天补录必须从时段推断剔除，但保留今日/周次统计
    func testHabitRhythm_ExcludesRetroactiveAndCrossDayBackfillFromWindow() {
        let cal = makeCalendar()
        let now = makeDate(month: 12, day: 5, hour: 18, calendar: cal)
        var inputs: [HabitFeatureInput] = []

        // 7 条在午休时间补签昨天或标记为 isRetroactive 的记录
        for d in 1...7 {
            let targetDate = makeDate(month: 11, day: 20 + d, hour: 12, minute: 30, calendar: cal)
            let createdNextDay = makeDate(month: 11, day: 21 + d, hour: 12, minute: 30, calendar: cal)
            inputs.append(HabitFeatureInput(
                habitID: "h_vit",
                habitName: "维生素",
                isNumeric: false,
                unit: nil,
                isPaused: false,
                date: targetDate,
                isCompleted: true,
                numericValue: nil,
                createdAt: createdNextDay,
                isRetroactive: d % 2 == 0
            ))
        }

        let result = HoloHabitRhythmDistiller.distill(inputs, now: now, calendar: cal)
        let profile = result.profiles.first
        XCTAssertNotNil(profile)
        XCTAssertEqual(profile?.realtimeSampleCount30d, 0)
        XCTAssertEqual(profile?.excludedRetroactiveCount30d, 7)
        XCTAssertNil(profile?.reliableWindow)
    }

    // 4. 习惯时段集中度门槛：至少 5 条实时记录且单一时段 >= 65% 才标记稳定时段
    func testHabitRhythm_RequiresFiveRealtimeSamplesAnd65PercentConcentration() {
        let cal = makeCalendar()
        let now = makeDate(month: 12, day: 5, hour: 18, calendar: cal)
        var inputs: [HabitFeatureInput] = []

        // A 习惯：只有 4 条晨间记录（不够 5 条）
        for d in 1...4 {
            let dt = makeDate(month: 12, day: d, hour: 8, calendar: cal)
            inputs.append(HabitFeatureInput(
                habitID: "h_a", habitName: "晨读", isNumeric: false, unit: nil,
                isPaused: false, date: dt, isCompleted: true, numericValue: nil,
                createdAt: dt, isRetroactive: false
            ))
        }

        // B 习惯：6 条记录，3 条晨间 + 3 条晚间（50% < 65%，不固定）
        for d in 1...3 {
            let dt1 = makeDate(month: 12, day: d, hour: 8, calendar: cal)
            let dt2 = makeDate(month: 11, day: 25 + d, hour: 21, calendar: cal)
            inputs.append(HabitFeatureInput(
                habitID: "h_b", habitName: "拉伸", isNumeric: false, unit: nil,
                isPaused: false, date: dt1, isCompleted: true, numericValue: nil,
                createdAt: dt1, isRetroactive: false
            ))
            inputs.append(HabitFeatureInput(
                habitID: "h_b", habitName: "拉伸", isNumeric: false, unit: nil,
                isPaused: false, date: dt2, isCompleted: true, numericValue: nil,
                createdAt: dt2, isRetroactive: false
            ))
        }

        // C 习惯：6 条记录中 5 条在晚间（83% >= 65%，稳定晚间）
        for d in 1...5 {
            let dt = makeDate(month: 11, day: 20 + d, hour: 21, calendar: cal)
            inputs.append(HabitFeatureInput(
                habitID: "h_c", habitName: "俯卧撑", isNumeric: true, unit: "个",
                isPaused: false, date: dt, isCompleted: false, numericValue: 20,
                createdAt: dt, isRetroactive: false
            ))
        }
        let dtMorning = makeDate(month: 12, day: 4, hour: 9, calendar: cal)
        inputs.append(HabitFeatureInput(
            habitID: "h_c", habitName: "俯卧撑", isNumeric: true, unit: "个",
            isPaused: false, date: dtMorning, isCompleted: false, numericValue: 20,
            createdAt: dtMorning, isRetroactive: false
        ))

        let result = HoloHabitRhythmDistiller.distill(inputs, now: now, calendar: cal)
        let byID = Dictionary(grouping: result.profiles, by: \.habitID)
        XCTAssertNil(byID["h_a"]?.first?.reliableWindow)
        XCTAssertNil(byID["h_b"]?.first?.reliableWindow)
        XCTAssertEqual(byID["h_c"]?.first?.reliableWindow, .evening)
    }

    // 5. 确定性算术：测量型（体重）最新与上次差值 + 近7天方向；累计型 30 天中位数典型量
    func testHabitRhythm_DeterministicMeasurementDeltaAndCumulativeTypicalMedian() {
        let cal = makeCalendar()
        let now = makeDate(month: 12, day: 5, hour: 9, calendar: cal)

        let weightRecords: [(Int, Double)] = [
            (25, 76.0), (28, 75.8), (1, 75.0), (5, 74.6)
        ]
        var inputs: [HabitFeatureInput] = weightRecords.enumerated().map { idx, item in
            let dt = item.0 <= 5
                ? makeDate(month: 12, day: item.0, hour: 8, calendar: cal)
                : makeDate(month: 11, day: item.0, hour: 8, calendar: cal)
            return HabitFeatureInput(
                habitID: "h_wt_\(idx == 999 ? 0 : 1)",
                habitName: "体重",
                isNumeric: true,
                unit: "kg",
                isPaused: false,
                date: dt,
                isCompleted: false,
                numericValue: item.1,
                createdAt: dt,
                isRetroactive: false,
                aggregationTypeRaw: 1
            )
        }

        // 累计型习惯：3 天总量为 [15, 20, 40]，中位数应为 20
        let pushupDays: [(Int, Double)] = [(1, 15), (2, 20), (3, 40)]
        for (day, val) in pushupDays {
            let dt = makeDate(month: 12, day: day, hour: 21, calendar: cal)
            inputs.append(HabitFeatureInput(
                habitID: "h_pushup",
                habitName: "俯卧撑",
                isNumeric: true,
                unit: "个",
                isPaused: false,
                date: dt,
                isCompleted: false,
                numericValue: val,
                createdAt: dt,
                isRetroactive: false,
                aggregationTypeRaw: 0
            ))
        }

        let result = HoloHabitRhythmDistiller.distill(inputs, now: now, calendar: cal)
        let wtProfile = result.profiles.first { $0.habitName == "体重" }
        let pushupProfile = result.profiles.first { $0.habitName == "俯卧撑" }

        XCTAssertEqual(wtProfile?.measurementTrendDirection, "down")
        XCTAssertTrue(wtProfile?.deterministicConclusion?.contains("下降") == true)
        XCTAssertEqual(result.localSlots["habit.h_wt_1.latest"], "74.6 kg")
        XCTAssertEqual(result.localSlots["habit.h_wt_1.delta_prev"], "0.4 kg")
        XCTAssertEqual(pushupProfile?.typicalDailyValue, 20)
        XCTAssertEqual(result.localSlots["habit.h_pushup.typical"], "20 个")
    }

    // 6. 周频习惯周后半程滞后信号 + 坏习惯昨日超限判定
    func testHabitRhythm_WeeklyLagAndYesterdayBadHabitOverLimit() {
        let cal = makeCalendar()
        // 2026-12-04 是周五
        let friday = makeDate(year: 2026, month: 12, day: 4, hour: 11, calendar: cal)
        let yesterday = makeDate(year: 2026, month: 12, day: 3, hour: 20, calendar: cal)

        let inputs = [
            // 周频习惯，周一到周五均未打卡
            HabitFeatureInput(
                habitID: "h_weekly",
                habitName: "深度清理",
                isNumeric: false,
                unit: nil,
                isPaused: false,
                date: makeDate(year: 2026, month: 11, day: 25, hour: 10, calendar: cal),
                isCompleted: true,
                numericValue: nil,
                frequencyRaw: "weekly",
                targetCount: 1
            ),
            // 坏习惯：昨日记录 3 杯，目标上限 2 杯
            HabitFeatureInput(
                habitID: "h_bad",
                habitName: "奶茶",
                isNumeric: true,
                unit: "杯",
                isPaused: false,
                date: yesterday,
                isCompleted: false,
                numericValue: 3,
                isBadHabit: true,
                frequencyRaw: "daily",
                targetValue: 2,
                aggregationTypeRaw: 0
            )
        ]

        let result = HoloHabitRhythmDistiller.distill(inputs, now: friday, calendar: cal)
        let weekly = result.profiles.first { $0.habitID == "h_weekly" }
        let bad = result.profiles.first { $0.habitID == "h_bad" }

        XCTAssertEqual(weekly?.weeklyLagSignal, true)
        XCTAssertEqual(bad?.yesterdayBadHabitOverLimit, true)
    }

    // 7. 短期事件账本 TTL 自动过期与跨消费面隔离
    func testShortTermEventLedger_TTLExpirationAndSurfaceIsolation() {
        let cal = makeCalendar()
        let t0 = makeDate(month: 12, day: 4, hour: 21, calendar: cal)
        var ledger = HoloShortTermEventLedger()

        ledger.upsertEvent(
            id: "ev_transient",
            sourceDomain: "thought",
            kind: .transientState,
            summary: "今天加班通勤很累",
            occurredAt: t0
        )
        ledger.upsertEvent(
            id: "ev_reflection",
            sourceDomain: "thought",
            kind: .openReflection,
            summary: "最近在想工作节奏太赶了",
            occurredAt: t0
        )

        // 12 小时后：两个都未过期；今天可见全部，发现只见 openReflection，长期记忆永远不见短期状态
        let after12h = t0.addingTimeInterval(12 * 3600)
        XCTAssertEqual(ledger.activeEvents(for: .today, now: after12h, calendar: cal).count, 2)
        XCTAssertEqual(ledger.activeEvents(for: .discovery, now: after12h, calendar: cal).map(\.id), ["ev_reflection"])
        XCTAssertEqual(ledger.activeEvents(for: .memory, now: after12h, calendar: cal).count, 0)

        // 20 小时后：transientState (18h) 已过期，仅剩 openReflection (72h)
        let after20h = t0.addingTimeInterval(20 * 3600)
        XCTAssertEqual(ledger.activeEvents(for: .today, now: after20h, calendar: cal).map(\.id), ["ev_reflection"])

        // 80 小时后：全部过期清理
        let after80h = t0.addingTimeInterval(80 * 3600)
        ledger.pruneExpired(now: after80h)
        XCTAssertTrue(ledger.events.isEmpty)
    }

    // 8. 跨天/跨端防重复锁：Today 承接过的反思事件次日在 Today 与 Discovery 均不再重复
    func testShortTermEventLedger_CrossDayAndCrossSurfaceDedup() {
        let cal = makeCalendar()
        let day1Evening = makeDate(month: 12, day: 3, hour: 21, calendar: cal)
        let day2Morning = makeDate(month: 12, day: 4, hour: 9, calendar: cal)
        let day3Morning = makeDate(month: 12, day: 5, hour: 9, calendar: cal)

        var ledger = HoloShortTermEventLedger()
        ledger.upsertEvent(
            id: "ev_refl",
            sourceDomain: "thought",
            kind: .openReflection,
            summary: "昨晚写下的一段自我复盘",
            occurredAt: day1Evening
        )

        // 第 2 天早上 Today 首次承接并打标
        XCTAssertEqual(ledger.activeEvents(for: .today, now: day2Morning, calendar: cal).map(\.id), ["ev_refl"])
        ledger.markAddressed(eventID: "ev_refl", surface: .today, now: day2Morning, calendar: cal)

        // 第 2 天同一天在 Today 仍可见（避免用户当天重进页面消失），但 Discovery 已锁住不重复
        XCTAssertEqual(ledger.activeEvents(for: .today, now: day2Morning, calendar: cal).map(\.id), ["ev_refl"])
        XCTAssertTrue(ledger.activeEvents(for: .discovery, now: day2Morning, calendar: cal).isEmpty)

        // 第 3 天早上：Today 也不再把第 2 天已经承接过的事件当新事件复述
        XCTAssertTrue(ledger.activeEvents(for: .today, now: day3Morning, calendar: cal).isEmpty)
    }

    // 9. 明确钟点时间表达：永远不输出容易误算跨天的「X小时前」
    func testShortTermEventLedger_HumanTimeLabelNeverUsesHoursAgo() {
        let cal = makeCalendar()
        let now = makeDate(month: 12, day: 5, hour: 9, minute: 0, calendar: cal)

        let sameDayEarly = ShortTermEvent(
            id: "e1", sourceDomain: "thought", sourceRecordID: nil,
            kind: .transientState, summary: "还没睡着",
            occurredAt: makeDate(month: 12, day: 5, hour: 1, minute: 10, calendar: cal),
            expiresAt: now.addingTimeInterval(3600),
            addressedRecords: []
        )
        let yesterdayNight = ShortTermEvent(
            id: "e2", sourceDomain: "thought", sourceRecordID: nil,
            kind: .transientState, summary: "晚饭吃撑了",
            occurredAt: makeDate(month: 12, day: 4, hour: 21, minute: 30, calendar: cal),
            expiresAt: now.addingTimeInterval(3600),
            addressedRecords: []
        )

        let label1 = sameDayEarly.humanTimeLabel(relativeTo: now, calendar: cal)
        let label2 = yesterdayNight.humanTimeLabel(relativeTo: now, calendar: cal)

        XCTAssertEqual(label1, "今晨 01:10")
        XCTAssertEqual(label2, "昨晚 21:30")
        XCTAssertFalse(label1.contains("小时前"))
        XCTAssertFalse(label2.contains("小时前"))
    }

    // 10. 反馈分流：「今天不做」仅今日有效不进黑名单；「不适用我」永久写黑名单
    func testFeedbackRouter_TemporarySkipVsPermanentNotApplicable() {
        let cal = makeCalendar()
        let today = makeDate(month: 12, day: 5, hour: 10, calendar: cal)
        let tomorrow = makeDate(month: 12, day: 6, hour: 10, calendar: cal)

        var ledger = HoloShortTermEventLedger()
        var portraitStore = PortraitStore()

        UnderstandingFeedbackRouter.apply(
            .temporarySkip(itemKey: "habit:pushup"),
            ledger: &ledger,
            portraitStore: &portraitStore,
            now: today,
            calendar: cal
        )
        XCTAssertTrue(ledger.isTemporarilySkipped(itemKey: "habit:pushup", now: today, calendar: cal))
        XCTAssertFalse(ledger.isTemporarilySkipped(itemKey: "habit:pushup", now: tomorrow, calendar: cal))
        XCTAssertTrue(portraitStore.rejectedBlacklist.isEmpty)

        UnderstandingFeedbackRouter.apply(
            .notApplicableToMe(key: "rule_no_lunch_supplement", statement: "午间补服习惯不适用工作时间", reason: "物品放家里"),
            ledger: &ledger,
            portraitStore: &portraitStore,
            now: today,
            calendar: cal
        )
        XCTAssertEqual(portraitStore.rejectedBlacklist.count, 1)
        XCTAssertEqual(portraitStore.rejectedBlacklist.first?.key, "rule_no_lunch_supplement")
    }

    // 11. 输出核验器：缺失睡眠禁猜起床时间 + 拦截无本地真值支撑的编造数字
    func testOutputVerifier_BlocksHallucinatedWakeTimeAndInventedNumbers() {
        let cal = makeCalendar()
        let now = makeDate(month: 12, day: 5, hour: 9, calendar: cal)

        let pushupDate = makeDate(month: 12, day: 3, hour: 21, calendar: cal)
        let snapshot = HoloSharedUnderstandingSnapshotBuilder.build(
            now: now,
            calendar: cal,
            finance: [],
            sleep: [],
            habits: [
                HabitFeatureInput(
                    habitID: "h_push", habitName: "俯卧撑", isNumeric: true, unit: "个",
                    isPaused: false, date: pushupDate, isCompleted: false, numericValue: 20,
                    createdAt: pushupDate, isRetroactive: false, aggregationTypeRaw: 0
                )
            ],
            ledger: HoloShortTermEventLedger(),
            portraitStore: PortraitStore()
        )

        // 反面用例 1：无睡眠数据却编造起床时间
        let badSleepText = "今早7点半才睡醒，先喘口气吧。"
        let sleepRes = HoloUnderstandingOutputVerifier.verify(text: badSleepText, snapshot: snapshot)
        XCTAssertFalse(sleepRes.isValid)
        XCTAssertTrue(sleepRes.issues.contains { $0.code == "sleep_assumption_without_data" })

        // 反面用例 2：典型量是 20 个，模型擅自编造 5 个
        let badNumText = "今天轻松做 5 个俯卧撑就好。"
        let numRes = HoloUnderstandingOutputVerifier.verify(text: badNumText, snapshot: snapshot)
        XCTAssertFalse(numRes.isValid)
        XCTAssertTrue(numRes.issues.contains { $0.code == "unbacked_number" })

        // 正面用例：使用本地典型量 20 且包含英文时段词自动清洗
        let goodText = "evening 把 20 个俯卧撑顺手做完，这 1 件事做完就够了。"
        let goodRes = HoloUnderstandingOutputVerifier.verify(text: goodText, snapshot: snapshot)
        XCTAssertTrue(goodRes.isValid)
        XCTAssertTrue(goodRes.sanitizedText.hasPrefix("晚间"))
    }

    // 12. 短期事件账本落盘持久化与加载自动过期清理往返测试
    func testShortTermEventLedger_SaveAndLoadRoundTrip() throws {
        let cal = makeCalendar()
        let now = makeDate(month: 12, day: 5, hour: 10, calendar: cal)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SharedUnderstandingBaseTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var ledger = HoloShortTermEventLedger()
        ledger.upsertEvent(
            id: "ev_valid",
            sourceDomain: "thought",
            kind: .openReflection,
            summary: "值得过两天再看一次的想法",
            occurredAt: now.addingTimeInterval(-3600)
        )
        ledger.upsertEvent(
            id: "ev_old",
            sourceDomain: "thought",
            kind: .transientState,
            summary: "已经失效的昨夜状态",
            occurredAt: now.addingTimeInterval(-25 * 3600)
        )
        try ledger.save(to: dir)

        let reloaded = HoloShortTermEventLedger.load(directory: dir, now: now)
        XCTAssertEqual(Array(reloaded.events.keys), ["ev_valid"])
    }

    // 13. 零记录新用户习惯保留 & 安全医学/道德底线拦截 & 多语言清洗不误伤英文
    func testHardening_ZeroRecordHabitSafeVerifierAndSanitizer() {
        let cal = makeCalendar()
        let now = makeDate(month: 12, day: 6, hour: 9, calendar: cal)

        let habitResult = HoloHabitRhythmDistiller.distill([
            HabitFeatureInput(
                habitID: "h_brand_new", habitName: "Morning Stretch", isNumeric: false, unit: nil,
                isPaused: false, date: .distantPast, isCompleted: false, numericValue: nil
            )
        ], now: now, calendar: cal)
        XCTAssertEqual(habitResult.profiles.count, 1)
        XCTAssertEqual(habitResult.profiles.first?.habitName, "Morning Stretch")
        XCTAssertEqual(habitResult.profiles.first?.completedToday, false)
        XCTAssertEqual(habitResult.profiles.first?.realtimeSampleCount30d, 0)
        XCTAssertNil(habitResult.profiles.first?.reliableWindow)

        let snapshot = HoloSharedUnderstandingSnapshotBuilder.build(
            now: now, calendar: cal, finance: [], sleep: [], habits: [],
            ledger: HoloShortTermEventLedger(), portraitStore: PortraitStore()
        )
        let clinicalCheck = HoloUnderstandingOutputVerifier.verify(text: "可能有点焦虑症，建议就医调整", snapshot: snapshot)
        XCTAssertFalse(clinicalCheck.isValid)
        XCTAssertTrue(clinicalCheck.issues.contains { $0.code == "unsafe_clinical_or_moral_label" })

        let moralCheck = HoloUnderstandingOutputVerifier.verify(text: "近期自律差容易拖延症", snapshot: snapshot)
        XCTAssertFalse(moralCheck.isValid)
        XCTAssertTrue(moralCheck.issues.contains { $0.code == "unsafe_clinical_or_moral_label" })

        // 英文整句与中文里的英文习惯名原样保留，只清洗泄露的机翻时段词
        XCTAssertEqual(
            PortraitTextSanitizer.sanitize("Keep your Morning Stretch light this evening."),
            "Keep your Morning Stretch light this evening."
        )
        XCTAssertEqual(
            PortraitTextSanitizer.sanitize("有空完成「Morning Stretch」"),
            "有空完成「Morning Stretch」"
        )
        XCTAssertEqual(
            PortraitTextSanitizer.sanitize("集中在evening时段"),
            "集中在晚间时段"
        )
        XCTAssertEqual(
            PortraitTextSanitizer.sanitize("先把overdue的报销单处理掉"),
            "先把逾期的报销单处理掉"
        )
    }

    // 14. 远端黑名单长度封顶：上送模型仅保留最新 40 条，本地完整黑名单无损保留
    func testPortraitStore_CapsRemoteBlacklistAt40WhilePreservingFullLocalList() {
        let cal = makeCalendar()
        let now = makeDate(month: 12, day: 6, hour: 9, calendar: cal)
        var store = PortraitStore()
        for idx in 1...55 {
            store.rejectedBlacklist.append(PortraitRejectedItem(
                key: "k_\(idx)",
                statement: "被否决规则\(idx)",
                reason: nil,
                rejectedAt: now.addingTimeInterval(TimeInterval(idx))
            ))
        }
        let emptyPacket = HoloLifeFeatureDistiller.distill(
            now: now, calendar: cal, finance: [], sleep: [], steps: [], activeMinutes: [],
            habits: [], thoughts: [], tasks: [], goals: [], profileMarkdown: nil
        )
        let payload = store.buildPromptPayload(packet: emptyPacket)
        XCTAssertEqual(store.rejectedBlacklist.count, 55)
        XCTAssertEqual(payload.rejectedBlacklist.count, 40)
        XCTAssertEqual(payload.rejectedBlacklist.first?.key, "k_55")
        XCTAssertEqual(payload.rejectedBlacklist.last?.key, "k_16")
    }

    // 15. 删号与关闭授权清理：UnderstandingShadow 目录内全部三端状态文件同步彻底清除
    @MainActor
    func testConsentSweeper_RemovesAllUnderstandingAndTodayFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SweeperCleanupTest-\(UUID().uuidString)", isDirectory: true)
        let docs = FileManager.default.temporaryDirectory
            .appendingPathComponent("SweeperDocsTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: docs)
        }

        try PortraitStore().save(to: dir)
        try HoloShortTermEventLedger().save(to: dir)
        try HoloTodayBriefCacheStore().save(to: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("today_daily_brief_cache.json").path))

        UnderstandingConsentSweeper.clearShadowArtifacts(storage: dir, documents: docs)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    // 16. 星期名称计算与 220 字短期事件摘要保留（防止长想法后半句约定/取消被截断）
    func testShortTermEventLedger_WeekdayNameAndExtendedSummaryLimit() {
        let cal = makeCalendar()
        let tuesday = makeDate(year: 2026, month: 12, day: 8, hour: 9, calendar: cal)
        let saturday = makeDate(year: 2026, month: 12, day: 5, hour: 17, calendar: cal)
        XCTAssertEqual(HoloShortTermEventLedger.weekdayName(for: tuesday, calendar: cal), "Tuesday")
        XCTAssertEqual(HoloShortTermEventLedger.weekdayName(for: saturday, calendar: cal), "Saturday")
        XCTAssertEqual(HoloShortTermEventLedger.weekdayName(fromDayKey: "2026-12-08"), "Tuesday")
        XCTAssertEqual(HoloShortTermEventLedger.weekdayName(fromDayKey: "2026-12-05"), "Saturday")

        var ledger = HoloShortTermEventLedger()
        let prefix90 = String(repeating: "白天开了几个很长的需求评审会。", count: 6)
        let suffix = "明天上午十点记得给房东转这个月房租，别拖过中午。"
        let longText = prefix90 + suffix
        XCTAssertGreaterThan(longText.count, 100)
        ledger.upsertEvent(
            id: "ev_long",
            sourceDomain: "thought",
            kind: .openReflection,
            summary: longText,
            occurredAt: tuesday
        )
        let savedSummary = ledger.events["ev_long"]?.summary ?? ""
        XCTAssertTrue(savedSummary.contains("给房东转这个月房租"), "超过80字的后半句明确约定必须保留")
    }
}
