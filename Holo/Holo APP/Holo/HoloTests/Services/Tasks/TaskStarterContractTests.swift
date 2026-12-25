//
//  TaskStarterContractTests.swift
//  HoloTests
//
//  跨端接口契约测试 + 积灰筛选与隐私缓存单测（2026-12-13 个人小事与破拖延助理）
//  变更义务：真源位于 HoloBackend/src/prompts/defaultPrompts.json（task_starter）
//  与 HoloBackend/tests/task-starter-purpose.test.js。改任一端必须同步另一端与本文件；
//  禁止为了让测试变绿而单方面修改字面量迁就 iOS 模型。
//

import XCTest
@testable import Holo

final class TaskStarterContractTests: XCTestCase {

    // MARK: - 跨端 JSON 契约解码（字面量来自 HoloBackend task_starter 契约真源）

    func testDecodeDraftResponseFromBackendContract() throws {
        // 真源：HoloBackend/tests/task-starter-purpose.test.js L26-L35
        let backendJSON = """
        {
          "kind": "draft",
          "headline": "这次沟通可以按这三点聊",
          "bulletPoints": ["先肯定本季度核心项目交付稳定", "沟通需求变更同步节奏"],
          "draftLabel": "可直接复制发飞书的开场白",
          "draftText": "小陈，这周找个 20 分钟聊聊这季度复盘和下季度分工，你看今天下午或明天上午什么时间方便？",
          "microStep": null,
          "estimatedMinutes": null,
          "missingReason": null
        }
        """

        let parsed = try TaskStarterResponseParser.parse(backendJSON)
        XCTAssertEqual(parsed.kind, .draft)
        XCTAssertEqual(parsed.headline, "这次沟通可以按这三点聊")
        XCTAssertEqual(parsed.bulletPoints.count, 2)
        XCTAssertEqual(parsed.draftLabel, "可直接复制发飞书的开场白")
        XCTAssertNotNil(parsed.draftText)
        XCTAssertNil(parsed.microStep)
        XCTAssertNil(parsed.missingReason)
    }

    func testDecodeMicroStepResponseWithCodeFence() throws {
        let backendJSON = """
        ```json
        {
          "kind": "micro_step",
          "headline": "别想一次做完整个房间",
          "bulletPoints": [],
          "draftLabel": null,
          "draftText": null,
          "microStep": "拿一个纸箱，只把地上和书桌上的杂物全放进去，不用分类，放完就收工。",
          "estimatedMinutes": 5,
          "missingReason": null
        }
        ```
        """

        let parsed = try TaskStarterResponseParser.parse(backendJSON)
        XCTAssertEqual(parsed.kind, .microStep)
        XCTAssertEqual(parsed.normalizedMinutes, 5)
        XCTAssertEqual(parsed.microStep, "拿一个纸箱，只把地上和书桌上的杂物全放进去，不用分类，放完就收工。")
        XCTAssertTrue(parsed.bulletPoints.isEmpty)
    }

    func testDecodeNeedContextResponse() throws {
        let backendJSON = """
        {
          "kind": "need_context",
          "headline": "还不清楚要改哪份文档",
          "bulletPoints": [],
          "draftLabel": null,
          "draftText": null,
          "microStep": null,
          "estimatedMinutes": null,
          "missingReason": "没有找到关联的想法，挑一条相关想法或说一句背景就能起头。"
        }
        """

        let parsed = try TaskStarterResponseParser.parse(backendJSON)
        XCTAssertEqual(parsed.kind, .needContext)
        XCTAssertEqual(parsed.missingReason, "没有找到关联的想法，挑一条相关想法或说一句背景就能起头。")
    }

    func testRejectMalformedOrEmptyDraft() {
        let emptyDraft = """
        {
          "kind": "draft",
          "headline": "标题",
          "bulletPoints": [],
          "draftLabel": null,
          "draftText": null,
          "microStep": null,
          "estimatedMinutes": null,
          "missingReason": null
        }
        """
        XCTAssertThrowsError(try TaskStarterResponseParser.parse(emptyDraft))
        XCTAssertThrowsError(try TaskStarterResponseParser.parse("not json at all"))
    }

    // MARK: - 隐私缓存失效与积灰静默

    func testCacheInvalidatesWhenSourceThoughtChangesOrDeleted() throws {
        let suiteName = "com.holo.tests.taskStarter.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TaskStarterStore(defaults: defaults, namespaceProvider: { "unit-test" })
        let taskID = UUID()
        let thoughtID = UUID()
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)

        let fp1 = TaskStarterStore.fingerprint(
            title: "找小陈谈绩效",
            notes: "",
            sourceThoughtID: thoughtID,
            sourceThoughtUpdatedAt: t1,
            sourceThoughtText: "原文 A",
            extraContext: nil
        )
        let response = TaskStarterResponse(
            kind: .draft,
            headline: "三点沟通",
            bulletPoints: ["要点 1"],
            draftLabel: "开场白",
            draftText: "聊聊复盘",
            microStep: nil,
            estimatedMinutes: nil,
            missingReason: nil
        )
        store.saveCachedResponse(response, for: taskID, fingerprint: fp1, sourceThoughtID: thoughtID)
        XCTAssertEqual(store.cachedResponse(for: taskID, expectedFingerprint: fp1), response)

        // 源想法被修改后指纹变化，旧缓存必须立即失效并清除
        let fp2 = TaskStarterStore.fingerprint(
            title: "找小陈谈绩效",
            notes: "",
            sourceThoughtID: thoughtID,
            sourceThoughtUpdatedAt: t1.addingTimeInterval(60),
            sourceThoughtText: "原文已修改",
            extraContext: nil
        )
        XCTAssertNil(store.cachedResponse(for: taskID, expectedFingerprint: fp2))
        XCTAssertNil(store.cachedResponse(for: taskID, expectedFingerprint: fp1))

        // 重新写入后按 thoughtID 批量清理
        store.saveCachedResponse(response, for: taskID, fingerprint: fp2, sourceThoughtID: thoughtID)
        store.invalidateCachesReferencingThought(thoughtID)
        XCTAssertNil(store.cachedResponse(for: taskID, expectedFingerprint: fp2))
    }

    func testSnoozeAndUnsnooze() throws {
        let suiteName = "com.holo.tests.taskStarter.snooze.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TaskStarterStore(defaults: defaults, namespaceProvider: { "unit-test" })
        let taskID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        store.snooze(taskID: taskID, days: 3, now: now)
        XCTAssertTrue(store.activeSnoozedTaskIDs(now: now.addingTimeInterval(3600)).contains(taskID))
        // 超过 3 天自动失效
        XCTAssertFalse(store.activeSnoozedTaskIDs(now: now.addingTimeInterval(4 * 86400)).contains(taskID))

        store.snooze(taskID: taskID, days: 3, now: now)
        store.unsnooze(taskID: taskID)
        XCTAssertFalse(store.activeSnoozedTaskIDs(now: now.addingTimeInterval(3600)).contains(taskID))
    }

    // MARK: - 积灰任务筛选器

    func testStaleTaskPickerFiltersAndCapsAtTwo() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let daysAgo: (Int) -> Date = { now.addingTimeInterval(TimeInterval(-$0 * 86400)) }

        let recentID = UUID()
        let doneID = UUID()
        let repeatingID = UUID()
        let snoozedID = UUID()
        let thoughtTaskID = UUID()
        let oldRoomID = UUID()
        let thirdStaleID = UUID()

        let inputs: [StaleTaskPicker.TaskInput] = [
            .init(id: recentID, title: "刚建的任务", isCompleted: false, isArchived: false, isDeleted: false, isRepeating: false, lastTouchedAt: daysAgo(1), hasSourceThought: false),
            .init(id: doneID, title: "已完成任务", isCompleted: true, isArchived: false, isDeleted: false, isRepeating: false, lastTouchedAt: daysAgo(10), hasSourceThought: false),
            .init(id: repeatingID, title: "每日重复任务", isCompleted: false, isArchived: false, isDeleted: false, isRepeating: true, lastTouchedAt: daysAgo(10), hasSourceThought: false),
            .init(id: snoozedID, title: "已延后任务", isCompleted: false, isArchived: false, isDeleted: false, isRepeating: false, lastTouchedAt: daysAgo(15), hasSourceThought: false),
            .init(id: thoughtTaskID, title: "找小陈谈绩效", isCompleted: false, isArchived: false, isDeleted: false, isRepeating: false, lastTouchedAt: daysAgo(4), hasSourceThought: true),
            .init(id: oldRoomID, title: "收拾小房间", isCompleted: false, isArchived: false, isDeleted: false, isRepeating: false, lastTouchedAt: daysAgo(58), hasSourceThought: false),
            .init(id: thirdStaleID, title: "另一条旧任务", isCompleted: false, isArchived: false, isDeleted: false, isRepeating: false, lastTouchedAt: daysAgo(12), hasSourceThought: false),
        ]

        let picked = StaleTaskPicker.pick(
            from: inputs,
            now: now,
            snoozedTaskIDs: [snoozedID],
            maxCount: 2
        )

        XCTAssertEqual(picked.count, 2)
        // 带来源想法的优先排第 1，其次按积灰天数更久（58 天 > 12 天）
        XCTAssertEqual(picked[0].taskID, thoughtTaskID)
        XCTAssertEqual(picked[1].taskID, oldRoomID)
        XCTAssertEqual(picked[1].staleDays, 58)
    }
}
