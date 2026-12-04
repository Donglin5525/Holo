//
//  GoalInertiaAndPivotTests.swift
//  HoloTests
//
//  覆盖切入点 3（目标惯性检测 + 体面放下封存 + 记忆长廊映射）与切入点 1（有效记录日统计）
//

import XCTest
@testable import Holo

final class GoalInertiaAndPivotTests: XCTestCase {

    private let calendar = Calendar(identifier: .gregorian)

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
        var c = DateComponents(year: y, month: m, day: d, hour: hour)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return calendar.date(from: c) ?? Date(timeIntervalSince1970: 0)
    }

    // MARK: - 惯性检测纯逻辑

    func test_停滞满30天且他域任务活跃_触发惯性校准卡() {
        let now = date(2026, 11, 29)
        let lastProgress = date(2026, 10, 18) // 42 天前
        let snap = GoalInertiaEvaluator.evaluatePure(
            isActive: true,
            lastProgressDate: lastProgress,
            otherCompletedTasksCount: 5,
            otherThoughtsCount: 1,
            otherTopDomainLabel: "摄影与暗房",
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(snap.stagnantDays, 42)
        XCTAssertTrue(snap.shouldShowCalibrationCard)
        XCTAssertEqual(snap.otherTopDomainLabel, "摄影与暗房")
    }

    func test_停滞满30天且他域想法活跃_触发惯性校准卡() {
        let now = date(2026, 11, 29)
        let lastProgress = date(2026, 10, 29) // 31 天前
        let snap = GoalInertiaEvaluator.evaluatePure(
            isActive: true,
            lastProgressDate: lastProgress,
            otherCompletedTasksCount: 0,
            otherThoughtsCount: 3,
            otherTopDomainLabel: nil,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(snap.stagnantDays, 31)
        XCTAssertTrue(snap.shouldShowCalibrationCard)
    }

    func test_全App都不活跃_不误触发惯性校准卡() {
        let now = date(2026, 11, 29)
        let lastProgress = date(2026, 10, 1)
        let snap = GoalInertiaEvaluator.evaluatePure(
            isActive: true,
            lastProgressDate: lastProgress,
            otherCompletedTasksCount: 2,
            otherThoughtsCount: 2,
            otherTopDomainLabel: nil,
            now: now,
            calendar: calendar
        )
        XCTAssertFalse(snap.shouldShowCalibrationCard, "用户整体未活跃时不误报重心转移")
    }

    func test_停滞未满30天或非进行中目标_不触发() {
        let now = date(2026, 11, 29)
        let snap29 = GoalInertiaEvaluator.evaluatePure(
            isActive: true,
            lastProgressDate: date(2026, 10, 31),
            otherCompletedTasksCount: 10,
            otherThoughtsCount: 10,
            otherTopDomainLabel: nil,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(snap29.stagnantDays, 29)
        XCTAssertFalse(snap29.shouldShowCalibrationCard)

        let snapPaused = GoalInertiaEvaluator.evaluatePure(
            isActive: false,
            lastProgressDate: date(2026, 9, 1),
            otherCompletedTasksCount: 10,
            otherThoughtsCount: 10,
            otherTopDomainLabel: nil,
            now: now,
            calendar: calendar
        )
        XCTAssertFalse(snapPaused.shouldShowCalibrationCard)
    }

    // MARK: - GoalClosureRecordV1 编解码兼容 & 记忆长廊映射

    func test_GoalClosureRecordV1_向后兼容旧JSON且支持体面放下字段() throws {
        let legacyJSON = """
        {
          "goalID": "11111111-1111-1111-1111-111111111111",
          "title": "跑完半马",
          "isEarlyStop": false,
          "closedAt": "2026-11-20T12:00:00Z",
          "daysElapsed": 90,
          "recordCount": 24,
          "sparklinePoints": [10.0, 21.1],
          "narrative": "稳稳跑完了。"
          ,"savedToGallery": true
        }
        """
        let decodedLegacy = try GoalPlanPayloadCodec.makeDecoder().decode(GoalClosureRecordV1.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decodedLegacy.closureKind)
        XCTAssertNil(decodedLegacy.userReason)
        XCTAssertNil(decodedLegacy.pivotSummary)

        let pivot = GoalClosureRecordV1(
            goalID: UUID(),
            title: "卸下「CFA 二级」",
            isEarlyStop: true,
            closedAt: date(2026, 11, 29),
            daysElapsed: 321,
            recordCount: 7,
            startValueText: nil,
            endValueText: nil,
            deltaText: nil,
            sparklinePoints: [],
            narrative: "重心已经转向独立创作。",
            savedToGallery: true,
            closureKind: "gracefulPivot",
            userReason: "重心已经转向独立创作。",
            pivotSummary: "卸下「CFA 二级」"
        )
        let encoded = try GoalPlanPayloadCodec.makeEncoder().encode(pivot)
        let decodedPivot = try GoalPlanPayloadCodec.makeDecoder().decode(GoalClosureRecordV1.self, from: encoded)
        XCTAssertEqual(decodedPivot, pivot)

        let item = MemoryItem.from(closure: decodedPivot)
        XCTAssertEqual(item.type, .goalClosure)
        XCTAssertEqual(item.icon, "arrow.triangle.turn.up.right.diamond")
        XCTAssertTrue(item.subtitle?.contains("航向校准") == true)
        XCTAssertTrue(item.subtitle?.contains("321 天") == true)
        XCTAssertEqual(item.note, "重心已经转向独立创作。")
    }

    // MARK: - 有效记录日去重（<14 天护栏基础）

    func test_有效记录日统计_跨模块去重且排除零值与超窗行() {
        let now = date(2026, 11, 29, hour: 20)
        let datasets: [String: HoloCloudAnalysisSnapshotBuilder.Snapshot.Dataset] = [
            "finance.transactions": .init(fields: [], rows: [
                ["occurredAt": .text("2026-11-28T10:00:00+08:00")],
                ["occurredAt": .text("2026-11-28T19:00:00+08:00")], // 同日去重
                ["occurredAt": .text("2026-01-01T10:00:00+08:00")], // 超过 90 天窗口
            ]),
            "task.daily": .init(fields: [], rows: [
                ["occurredAt": .text("2026-11-27T00:00:00+08:00"), "value": .number(2)],
                ["occurredAt": .text("2026-11-26T00:00:00+08:00"), "value": .number(0)], // 0 值不算有效记录日
            ]),
            "thought.daily": .init(fields: [], rows: [
                ["occurredAt": .text("2026-11-28T00:00:00+08:00"), "value": .number(1)], // 与账单同日
                ["occurredAt": .text("2026-11-25T00:00:00+08:00"), "value": .number(3)],
            ]),
        ]

        let days = PriorityCalibrationSnapshotBuilder.countActiveRecordDays(
            datasets: datasets,
            now: now,
            windowDays: 90
        )
        XCTAssertEqual(days, 3, "应仅统计 11/28、11/27、11/25 三天")
    }
}
