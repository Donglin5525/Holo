//
//  UserContextBuilderIntentContextTests.swift
//  HoloTests
//
//  P0 轻量意图上下文单测：验证 buildIntentContext 仅填充意图识别必需字段并跳过重型域查询。
//

import XCTest
@testable import Holo

@MainActor
final class UserContextBuilderIntentContextTests: XCTestCase {

    func testBuildIntentContextPopulatesRequiredMinimalFieldsAndSkipsHeavyDomains() async {
        let context = await UserContextBuilder.shared.buildIntentContext()

        XCTAssertFalse(context.todayDate.isEmpty, "意图上下文必须包含今日日期")
        XCTAssertFalse(context.transactions.todayExpense.isEmpty, "意图上下文必须包含今日支出摘要")
        XCTAssertFalse(context.transactions.todayIncome.isEmpty, "意图上下文必须包含今日收入摘要")
        XCTAssertFalse(context.accounts.defaultAccountName.isEmpty, "意图上下文必须包含默认账户")

        // 重型字段必须跳过
        XCTAssertNil(context.profileContext)
        XCTAssertNil(context.profileSnapshot)
        XCTAssertNil(context.recentTrend)
        XCTAssertNil(context.goalContext)
        XCTAssertNil(context.dataCoverage)
        XCTAssertNil(context.memorySummary)
        XCTAssertNil(context.matterSnapshot)
        XCTAssertEqual(context.habits.totalActive, 0)
        XCTAssertTrue(context.habits.recentCheckIns.isEmpty)
        XCTAssertTrue(context.tasks.recentTasks.isEmpty)
        XCTAssertTrue(context.tasks.activeTaskSummaries.isEmpty)
        XCTAssertEqual(context.thoughts.totalThoughts, 0)
    }

    func testIntentRecognitionMessageBuilderWorksWithLightweightIntentContext() async {
        var context = await UserContextBuilder.shared.buildIntentContext()
        context.recentLinkedTask = RecentLinkedTaskSummary(
            taskId: UUID(),
            title: "周末采购",
            itemTitles: ["牛奶", "鸡蛋"]
        )

        let prompt = AIUserContextMessageBuilder.build(
            from: context,
            purpose: .intentRecognition
        )

        XCTAssertTrue(prompt.contains("日期：\(context.todayDate)"))
        XCTAssertTrue(prompt.contains("今日支出：\(context.transactions.todayExpense)"))
        XCTAssertTrue(prompt.contains("默认账户：\(context.accounts.defaultAccountName)"))
        XCTAssertTrue(prompt.contains("周末采购"))
        XCTAssertFalse(prompt.contains("--- 近期趋势 ---"))
        XCTAssertFalse(prompt.contains("--- 表达强度 ---"))
    }
}
