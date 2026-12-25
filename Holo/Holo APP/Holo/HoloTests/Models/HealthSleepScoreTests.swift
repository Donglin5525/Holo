//
//  HealthSleepScoreTests.swift
//  HoloTests
//
//  主睡眠评分 v1 测试：计分验收表 14 条合成输入、出分门槛顺序、清醒可观测的覆盖核对、
//  首尾清醒不计、重复写入只算一次、样本换序不变、跨午夜/跨中午/白天睡眠同分、
//  双长睡主次判定、补觉不改主睡眠评分、取整边界与达标判断。
//  完成条件真源：docs/health/plans/2026-12-24-Holo主睡眠评分/产品与实施方案.md §3–4、§8 与 计分验收.csv。
//

import Foundation
import HealthKit
@testable import Holo

struct HealthSleepScoreTests {

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fatalError(message) }
    }

    static func main() {
        test计分验收表()
        test首尾清醒不计且重复写入只算一次()
        test样本换序结果不变()
        test完整分期无清醒为一百分()
        test覆盖缺口不评分()
        test在床填空不评分()
        test笼统睡着混入不评分()
        test同源冲突不评分()
        test仅有时长无法判断清醒()
        test分期待确认不评分()
        test来源冲突阻止评分()
        test主睡眠并列不评分()
        test双长睡主次分明时继续校验()
        test最短可评门槛()
        test未结束与可能不完整不评分()
        test跨午夜跨中午与白天睡眠同分()
        test仅午睡不评分()
        test取整边界与达标判断()
        test取整前不先折成分钟()
        print("HealthSleepScoreTests passed")
    }

    // MARK: - 夹具

    private static let calendar = Calendar.current
    private static let fallbackTZ = TimeZone.current.identifier
    private static let goal: TimeInterval = HealthThresholds.sleepGoalHours * 3600

    /// 固定基准日（本地时区 00:00）
    private static let day = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
    private static var prevDay: Date { calendar.date(byAdding: .day, value: -1, to: day)! }

    private typealias Stage = (rawValue: Int, start: Date, end: Date)

    private static func at(_ base: Date, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base)!
    }

    /// 相对 base 偏移若干分钟
    private static func after(_ base: Date, _ minutes: Double) -> Date {
        base.addingTimeInterval(minutes * 60)
    }

    private static func core(_ start: Date, _ minutes: Double) -> Stage {
        (HKCategoryValueSleepAnalysis.asleepCore.rawValue, start, after(start, minutes))
    }
    private static func deep(_ start: Date, _ minutes: Double) -> Stage {
        (HKCategoryValueSleepAnalysis.asleepDeep.rawValue, start, after(start, minutes))
    }
    private static func awake(_ start: Date, _ minutes: Double) -> Stage {
        (HKCategoryValueSleepAnalysis.awake.rawValue, start, after(start, minutes))
    }
    private static func unspecified(_ start: Date, _ minutes: Double) -> Stage {
        (HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue, start, after(start, minutes))
    }
    private static func inBed(_ start: Date, _ minutes: Double) -> Stage {
        (HKCategoryValueSleepAnalysis.inBed.rawValue, start, after(start, minutes))
    }

    /// 一段已证实分期的睡眠：从 start 起共 asleepMinutes，awakeMinutes 清醒放在正中间；
    //  睡着段每段不超过 4 小时、深浅交替，贴近真实 Watch 分期。
    private static func stagedSleep(from start: Date, asleepMinutes: Double, awakeMinutes: Double = 0) -> [Stage] {
        var stages: [Stage] = []
        var cursor = start
        var useDeep = false
        func appendSleep(_ length: Double) {
            stages.append(useDeep ? deep(cursor, length) : core(cursor, length))
            useDeep.toggle()
            cursor = after(cursor, length)
        }
        if awakeMinutes > 0 {
            let first = (asleepMinutes / 2).rounded(.down)
            appendSleep(first)
            stages.append(awake(cursor, awakeMinutes))
            cursor = after(cursor, awakeMinutes)
            appendSleep(asleepMinutes - first)
        } else {
            var remaining = asleepMinutes
            while remaining > 0 {
                let length = min(remaining, 240)
                appendSleep(length)
                remaining -= length
            }
        }
        return stages
    }

    private static func sample(_ stage: Stage, source: String = "Watch") -> HealthNightSample {
        HealthNightSample(value: stage.rawValue, start: stage.start, end: stage.end, sourceName: source, sourceBundleID: nil, deviceName: nil, timezoneID: nil)
    }

    private static let wideWindow = HealthSleepSampleAggregator.Interval(
        start: day.addingTimeInterval(-72 * 3600), end: day.addingTimeInterval(12 * 3600)
    )

    private static func resolve(_ samples: [HealthNightSample], readWindow: HealthSleepSampleAggregator.Interval? = nil) -> [HealthNightSleepRecord] {
        HealthNightSleepResolver.resolve(
            samples: samples,
            readWindow: readWindow ?? wideWindow,
            calendar: calendar,
            fallbackTimezoneID: fallbackTZ
        )
    }

    /// 归属到指定结束日的一晚
    private static func night(
        _ stages: [Stage], endDay: Date? = nil,
        samplesOverride: [HealthNightSample]? = nil,
        readWindow: HealthSleepSampleAggregator.Interval? = nil,
        callerLine: UInt = #line
    ) -> HealthNightSleepRecord {
        let target = endDay ?? day
        let records = resolve(samplesOverride ?? stages.map { sample($0) }, readWindow: readWindow)
        guard let record = records.first(where: { calendar.isDate($0.endDate, inSameDayAs: target) }) else {
            fatalError("未还原出 \(target) 的按晚记录（调用点第 \(callerLine) 行）")
            return records[0]  // 桥接的 fatalError 不中断，此处不可达
        }
        return record
    }

    private static func evaluate(_ record: HealthNightSleepRecord, now: Date = .distantFuture) -> HealthSleepScore.Outcome {
        HealthSleepScore.evaluate(record: record, goalSeconds: goal, now: now)
    }

    private static func expectScored(
        _ record: HealthNightSleepRecord, _ message: String,
        now: Date = .distantFuture,
        _ assertions: (HealthSleepScore.Scored) -> Bool
    ) {
        let outcome = evaluate(record, now: now)
        guard case .scored(let scored) = outcome else {
            fatalError("\(message)：应出分，实际 \(outcome)")
            return  // 桥接的 fatalError 不中断，此处不可达
        }
        expect(assertions(scored), "\(message)：\(scored)")
    }

    private static func expectUnavailable(
        _ record: HealthNightSleepRecord, _ reason: HealthSleepScore.UnavailableReason, _ message: String,
        now: Date = .distantFuture
    ) {
        let outcome = evaluate(record, now: now)
        guard case .unavailable(let actual) = outcome else {
            fatalError("\(message)：应因 \(reason) 不出分，实际 \(outcome)")
            return  // 桥接的 fatalError 不中断，此处不可达
        }
        expect(actual == reason, "\(message)：应为 \(reason)，实际 \(actual)")
    }

    /// 23:00 入睡（归基准日）的一晚：主睡 asleepMinutes、中途清醒 awakeMinutes
    private static func scoredNight(asleepMinutes: Double, awakeMinutes: Double = 0, startHour: Int = 23, startDay: Date? = nil) -> HealthNightSleepRecord {
        night(stagedSleep(from: at(startDay ?? prevDay, startHour), asleepMinutes: asleepMinutes, awakeMinutes: awakeMinutes))
    }

    // MARK: - 计分验收表（计分验收.csv 14 条）

    private static func test计分验收表() {
        // (场景, 主睡分钟, 清醒分钟, 额外小睡分钟, 时长基础分, 清醒扣分, 总分)
        let cases: [(String, Double, Double, Double, Int, Int, Int)] = [
            ("提前入睡", 462, 18, 0, 96, 4, 92),
            ("推迟两小时", 462, 18, 0, 96, 4, 92),
            ("补觉前", 360, 5, 0, 75, 0, 75),
            ("补觉后", 360, 5, 120, 75, 0, 75),
            ("清醒较久", 462, 60, 0, 96, 25, 71),
            ("刚好达标", 480, 10, 0, 100, 0, 100),
            ("超额不加分", 660, 10, 0, 100, 0, 100),
            ("首次扣分", 480, 11, 0, 100, 1, 99),
            ("清醒扣分封顶", 480, 90, 0, 100, 25, 75),
            ("时长不足", 240, 10, 0, 50, 0, 50),
            ("最短可评", 180, 60, 0, 38, 25, 13),
            ("取整提前满分", 478, 10, 0, 100, 0, 100),
            ("取整边界", 477, 10, 0, 99, 0, 99),
            ("多次合计", 450, 20, 0, 94, 5, 89)
        ]
        for testCase in cases {
            let shifted = testCase.0 == "推迟两小时"
            var stages = stagedSleep(
                from: at(shifted ? day : prevDay, shifted ? 1 : 23),
                asleepMinutes: testCase.1, awakeMinutes: testCase.2
            )
            if testCase.3 > 0 { stages.append(core(at(day, 15), testCase.3)) }
            expectScored(night(stages), "验收表·\(testCase.0)") { scored in
                scored.durationPoints == testCase.4 && scored.awakePenalty == testCase.5 && scored.total == testCase.6
            }
        }
    }

    // MARK: - 首尾清醒、重复写入、换序

    private static func test首尾清醒不计且重复写入只算一次() {
        let start = at(prevDay, 23)
        // 睡前清醒 30 分钟、末次睡着后清醒 30 分钟：都在主段窗口之外
        var stages: [Stage] = [awake(after(start, -30), 30)]
        stages += stagedSleep(from: start, asleepMinutes: 462)
        stages.append(awake(after(start, 462), 30))
        expectScored(night(stages), "首尾清醒") { $0.asleepSeconds == 462 * 60 && $0.awakeSeconds == 0 && $0.total == 96 }

        // 同一 18 分钟中途清醒：拆成两条相邻样本，再整段重复写入一遍
        let mid = after(start, 231)
        let duplicated: [Stage] = [
            core(start, 231), awake(mid, 7), awake(after(mid, 7), 11), core(after(mid, 18), 231),
            awake(mid, 18), core(start, 231)
        ]
        expectScored(night(duplicated), "重复写入只算一次") { $0.awakeSeconds == 18 * 60 && $0.total == 92 }
    }

    private static func test样本换序结果不变() {
        let stages = stagedSleep(from: at(prevDay, 23), asleepMinutes: 462, awakeMinutes: 18)
        let forward = evaluate(night(stages))
        let reversed = evaluate(night(stages.reversed()))
        expect(forward == reversed, "样本换序后结果应一致：\(forward) vs \(reversed)")
    }

    // MARK: - 覆盖核对

    private static func test完整分期无清醒为一百分() {
        expectScored(scoredNight(asleepMinutes: 480), "完整分期无清醒") { $0.total == 100 && $0.awakeSeconds == 0 && $0.meetsDurationGoal }
    }

    private static func test覆盖缺口不评分() {
        // 连续 480 分钟里删去中间 5 分钟
        let start = at(prevDay, 23)
        expectUnavailable(night([core(start, 240), core(after(start, 245), 235)]), .unreliableCoverage, "中间缺 5 分钟")
    }

    private static func test在床填空不评分() {
        let start = at(prevDay, 23)
        expectUnavailable(night([core(start, 240), inBed(after(start, 240), 5), core(after(start, 245), 235)]), .unreliableCoverage, "在床填空")
    }

    private static func test笼统睡着混入不评分() {
        let start = at(prevDay, 23)
        expectUnavailable(night([core(start, 240), unspecified(after(start, 240), 5), core(after(start, 245), 235)]), .unreliableCoverage, "仅笼统睡着覆盖的片段")
    }

    private static func test同源冲突不评分() {
        // 睡着与清醒同时覆盖 5 分钟
        let start = at(prevDay, 23)
        let stages = [core(start, 245), awake(after(start, 240), 5), core(after(start, 245), 235)]
        expectUnavailable(night(stages), .unreliableCoverage, "同源冲突")
    }

    // MARK: - 清醒不可观测

    private static func test仅有时长无法判断清醒() {
        let record = night([unspecified(at(prevDay, 23), 480)])
        expect(record.mainSession?.stageStatus == .unstaged, "仅有笼统睡着应为未分期")
        expect(record.mainSession?.asleepSeconds == 480 * 60, "可信时长照常保留")
        expectUnavailable(record, .wakeUnobservable, "手填 8 小时")
    }

    private static func test分期待确认不评分() {
        // 两个来源记录完全一致：分期难分伯仲 → 时长并集、分期待确认
        let stages = stagedSleep(from: at(prevDay, 23), asleepMinutes: 462, awakeMinutes: 18)
        let samples = stages.map { sample($0, source: "Watch") } + stages.map { sample($0, source: "AutoSleep") }
        let record = night(stages, samplesOverride: samples)
        expect(record.mainSession?.stageStatus == .corroboratedPending, "两来源分期难分伯仲应分期待确认，实际 \(String(describing: record.mainSession?.stageStatus))")
        expectUnavailable(record, .wakeUnobservable, "分期待确认")
    }

    // MARK: - 出分门槛顺序

    private static func test来源冲突阻止评分() {
        // 第二个来源把同一段睡眠整体记早 90 分钟（首尾偏差超过 30 分钟）
        let start = at(prevDay, 23)
        let stages = stagedSleep(from: start, asleepMinutes: 462)
        let shifted = stages.map { stage -> Stage in (stage.rawValue, after(stage.start, -90), after(stage.end, -90)) }
        let samples = stages.map { sample($0, source: "Watch") } + shifted.map { sample($0, source: "AutoSleep") }
        let record = night(stages, samplesOverride: samples)
        expect(record.mainSession == nil && record.extraSessions.contains { $0.stageStatus == .conflicting }, "冲突段应被放进额外记录")
        expectUnavailable(record, .sourceConflict, "冲突被放入额外记录")
    }

    private static func test主睡眠并列不评分() {
        // 两段 4 小时与 3 小时 1 分，间隔超过 3 小时
        expectUnavailable(night([core(at(prevDay, 12), 240), core(at(prevDay, 20), 181)], endDay: prevDay), .mainAmbiguous, "双长睡难分主次")
    }

    private static func test双长睡主次分明时继续校验() {
        // 第二段改为整 3 小时：相差恰为 60 分钟，主段明确后按主段 4 小时出分
        let record = night([core(at(prevDay, 12), 240), core(at(prevDay, 20), 180)], endDay: prevDay)
        expectScored(record, "主次分明的双长睡") { $0.asleepSeconds == 240 * 60 && $0.total == 50 && $0.endDate == prevDay }
        expect(record.extraSessions.count == 1, "第二段单列为额外睡眠，不拼进主睡眠")
    }

    private static func test最短可评门槛() {
        let start = at(prevDay, 23)
        // 179 分 59 秒
        let tooShort = night([core(start, 179), deep(after(start, 179), 59.0 / 60)])
        expect(tooShort.mainSession != nil, "179 分 59 秒仍是主段")
        expectUnavailable(tooShort, .mainTooShort, "179 分 59 秒")
        expectScored(night([core(start, 180)]), "180 分钟") { $0.durationPoints == 38 && $0.total == 38 }
    }

    private static func test未结束与可能不完整不评分() {
        let record = scoredNight(asleepMinutes: 480)
        let asleepEnd = record.mainSession!.asleepEnd
        // 末次睡着结束晚于查询时刻 = 未结束
        expectUnavailable(record, .possiblyIncomplete, "未结束", now: after(asleepEnd, -1.0 / 60))
        // 手表分段写入、段段已结束：末段睡着刚结束不久（睡到一半 / 刚醒未同步完）同样不出分
        expectUnavailable(record, .possiblyIncomplete, "末段结束 14 分 59 秒", now: after(asleepEnd, 14 + 59.0 / 60))
        expectScored(record, "末段结束 15 分钟", now: after(asleepEnd, 15)) { $0.total == 100 }
        // 会话触及读取窗口边界：标记可能不完整
        let start = at(prevDay, 23)
        let window = HealthSleepSampleAggregator.Interval(start: start, end: after(start, 480))
        let boundary = night(stagedSleep(from: start, asleepMinutes: 480), readWindow: window)
        expect(boundary.mainSession?.possiblyIncomplete == true, "触边会话应标可能不完整")
        expectUnavailable(boundary, .possiblyIncomplete, "读取边界")
    }

    // MARK: - 同分、补觉、短睡

    private static func test跨午夜跨中午与白天睡眠同分() {
        // 同样 462 分钟主睡、18 分钟清醒：22:00 入睡、01:00 入睡、09:00–17:00 白天睡眠、10:00–18:00
        // 默认读取窗口只到结束日 12:00；白天睡眠到傍晚才结束，需给足窗口
        let variants: [(String, Date, Date?, HealthSleepSampleAggregator.Interval?)] = [
            ("跨午夜 22:00", at(prevDay, 22), day, nil),
            ("跨午夜 01:00", at(day, 1), day, nil),
            ("跨中午 09:00", at(day, 9), day, HealthSleepSampleAggregator.Interval(start: wideWindow.start, end: after(at(day, 9), 600))),
            ("白天 10:00", at(prevDay, 10), prevDay, HealthSleepSampleAggregator.Interval(start: wideWindow.start, end: after(at(prevDay, 10), 600)))
        ]
        let baseline = evaluate(scoredNight(asleepMinutes: 462, awakeMinutes: 18))
        for (name, start, endDay, readWindow) in variants {
            let record = night(stagedSleep(from: start, asleepMinutes: 462, awakeMinutes: 18), endDay: endDay, readWindow: readWindow)
            let outcome = evaluate(record)
            guard case .scored(let scored) = outcome, case .scored(let expected) = baseline else {
                fatalError("\(name)：应出分，实际 \(outcome)")
                return
            }
            expect(
                scored.asleepSeconds == expected.asleepSeconds && scored.awakeSeconds == expected.awakeSeconds
                    && scored.total == expected.total && scored.start == start,
                "\(name)：应与 23:00 入睡同分"
            )
            expect(scored.endDate == calendar.startOfDay(for: scored.asleepEnd), "\(name)：归属应为末次睡着结束日")
        }
    }

    private static func test仅午睡不评分() {
        // 45 分钟午睡会被选为主段，但不足门槛；20 分钟短记录不推断主睡眠
        expectUnavailable(night([core(at(day, 13), 45)]), .mainTooShort, "仅午睡 45 分钟")
        let short = night([core(at(day, 13), 20)])
        expect(short.mainSession == nil, "20 分钟短记录不应推断主睡眠")
        expectUnavailable(short, .mainTooShort, "仅 20 分钟短记录")
    }

    private static func test取整边界与达标判断() {
        // 7 小时 58 分的基础分四舍五入到 100，但达标仍按原始时长判断
        expectScored(scoredNight(asleepMinutes: 478, awakeMinutes: 10), "取整提前满分") { $0.total == 100 && !$0.meetsDurationGoal }
        expectScored(scoredNight(asleepMinutes: 477, awakeMinutes: 10), "取整边界") { $0.total == 99 && !$0.meetsDurationGoal }
        expectScored(scoredNight(asleepMinutes: 480, awakeMinutes: 10), "刚好达标") { $0.total == 100 && $0.meetsDurationGoal }
    }

    private static func test取整前不先折成分钟() {
        // 10 分 59 秒不扣，11 分钟扣 1；13 分钟（6.5 分钟超额）恰好半分向上扣 2；59 分钟扣满 25
        expect(HealthSleepScore.awakePenalty(awakeSeconds: 659) == 0, "10 分 59 秒应不扣分")
        expect(HealthSleepScore.awakePenalty(awakeSeconds: 660) == 1, "11 分钟应扣 1 分")
        expect(HealthSleepScore.awakePenalty(awakeSeconds: 780) == 2, "13 分钟应扣 2 分")
        expect(HealthSleepScore.awakePenalty(awakeSeconds: 3539) == 24, "58 分 59 秒应扣 24 分")
        expect(HealthSleepScore.awakePenalty(awakeSeconds: 3540) == 25, "59 分钟应扣满 25 分")
        // 477 分 30 秒：先折成 478 分钟会得 100，按秒算是 99
        expect(HealthSleepScore.durationPoints(asleepSeconds: 477 * 60 + 30, goalSeconds: goal) == 99, "477 分 30 秒应得 99")
        expect(HealthSleepScore.durationPoints(asleepSeconds: 240 * 60, goalSeconds: goal) == 50, "睡 4 小时最多 50 分")
    }
}

#if !HOLO_XCTEST_BRIDGE
@main
private struct HoloStandaloneLauncher {
    static func main() {
        HealthSleepScoreTests.main()
    }
}
#endif

#if HOLO_XCTEST_BRIDGE
import XCTest
// 进测试工程后的断言出口：记为用例失败并继续，不再崩掉整个测试进程。
// 只在本文件、只在测试工程编译时生效；独立脚本运行仍用标准库的 fatalError / precondition。
private func fatalError(_ message: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line) {
    XCTFail(message(), file: file, line: line)
}
#endif
