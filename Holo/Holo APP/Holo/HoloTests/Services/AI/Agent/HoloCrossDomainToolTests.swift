import Foundation
@testable import Holo

struct MockCrossDomainDataSource: HoloCrossDomainDataSource {
    var values: [String: [HoloQueryRow]]
    func rows(source: String, timeRange: HoloAgentTimeRange?) async -> [HoloQueryRow] { values[source] ?? [] }
}

struct MockDynamicRowDataSource: HoloDynamicRowDataSource {
    var values: [String: [HoloQueryRow]]
    func rows(source: String, timeRange: HoloAgentTimeRange?) async -> [HoloQueryRow] { values[source] ?? [] }
}

struct MockDecoratedTool: HoloDataTool {
    let descriptor = HoloToolDescriptor(name: "thought", description: "mock", supportedQueries: ["fixed"], supportedTimeRanges: [], outputMetrics: [], sensitivityPolicy: "sensitive")
    func validate(_ request: HoloToolRequest) -> HoloToolValidationResult { request.query == "fixed" ? .valid : .invalid(reason: "unsupported") }
    func execute(_ request: HoloToolRequest) async throws -> HoloDataToolResult {
        HoloDataToolResult(toolRequestID: request.id, tool: request.tool, status: .success, coverage: nil, metrics: [], events: [], warnings: [], error: nil)
    }
}

struct HoloCrossDomainToolTests {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fatalError(message) }
    }

    static func main() async throws {
        HoloAgentDynamicQueryFlags.enabled = true
        try await test健康与财务按日对齐后计算相关系数()
        try await test健康与习惯只表达分组差异不表达因果()
        try await test任务与习惯支持受控关联()
        try await test目标与任务支持受控关联()
        test非法字段和未授权组合会被拒绝()
        try await test装饰器为原工具增加动态计算且保留固定查询()
        try await test对齐天数不足返回明确空结果()
        try await test财务同日多笔支出应求和且默认排除收入()
        print("HoloCrossDomainToolTests passed")
    }

    static func test装饰器为原工具增加动态计算且保留固定查询() async throws {
        let rows = (1...3).map { row("thought-\($0)", day: $0, value: Double($0)) }
        let tool = HoloDynamicToolDecorator(
            base: MockDecoratedTool(), catalog: HoloAgentDynamicCatalogs.thought,
            dataSource: MockDynamicRowDataSource(values: ["thought.daily": rows])
        )
        let plan = HoloDynamicQueryPlan(
            source: "thought.daily",
            aggregations: [HoloDynamicAggregation(id: "thought_sum", operation: .sum, field: "value", unit: "条")]
        )
        let dynamicRequest = HoloToolRequest(id: "dynamic-1", tool: "thought", query: "dynamic_query", timeRange: nil, baseline: nil, requiredMetrics: [], parameters: [:], dynamicPlan: plan)
        let result = try await tool.execute(dynamicRequest)
        expect(result.metrics.first?.value == 6, "装饰器应使用统一引擎确定性计算")
        expect(tool.descriptor.dynamicCatalog?.schema(named: "thought.daily") != nil, "装饰器必须向模型暴露字段目录")
        let fixed = HoloToolRequest(id: "fixed-1", tool: "thought", query: "fixed", timeRange: nil, baseline: nil, requiredMetrics: [], parameters: [:])
        expect(tool.validate(fixed) == .valid, "固定 query 必须继续兼容")
    }

    static func row(_ id: String, day: Int, value: Double, textField: (String, String)? = nil) -> HoloQueryRow {
        let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 7, day: day))!
        var fields: [String: HoloQueryValue] = ["value": .number(value), "amount": .number(value), "date": .date(date)]
        if let textField { fields[textField.0] = .text(textField.1) }
        return HoloQueryRow(id: id, occurredAt: date, fields: fields, excerpt: id)
    }

    static func request(_ plan: HoloCrossDomainQueryPlan) -> HoloToolRequest {
        HoloToolRequest(id: "cross-1", tool: "cross_domain", query: "aligned_analysis", timeRange: nil, baseline: nil, requiredMetrics: [], parameters: [:], crossDomainPlan: plan)
    }

    static func test健康与财务按日对齐后计算相关系数() async throws {
        let health = (1...7).map { row("h\($0)", day: $0, value: Double($0)) }
        let finance = (1...7).map { row("f\($0)", day: $0, value: Double($0 * 10)) }
        let tool = HoloCrossDomainTool(dataSource: MockCrossDomainDataSource(values: ["health.sleep": health, "finance.transactions": finance]))
        let plan = HoloCrossDomainQueryPlan(leftSource: "health.sleep", leftField: "value", rightSource: "finance.transactions", rightField: "amount", operation: .correlation)
        let result = try await tool.execute(request(plan))
        expect(result.status == .success, "健康×财务应成功")
        expect(result.metrics.first?.value == 1, "完全同向数据相关系数应为 1")
        expect(result.events.first?.excerpt.contains("不表示因果") == true, "跨域结果必须带非因果边界")
        expect(result.metrics.first?.sourceRecordIDs?.count == 14, "应保存两侧来源 ID")
    }

    static func test健康与习惯只表达分组差异不表达因果() async throws {
        let health = (1...6).map { row("h\($0)", day: $0, value: Double($0)) }
        let habits = (1...6).map { row("a\($0)", day: $0, value: $0 >= 4 ? 1 : 0, textField: ("habit", "跑步")) }
        let tool = HoloCrossDomainTool(dataSource: MockCrossDomainDataSource(values: ["health.sleep": health, "habit.daily": habits]))
        let plan = HoloCrossDomainQueryPlan(leftSource: "health.sleep", leftField: "value", rightSource: "habit.daily", rightField: "value", operation: .groupComparison, minimumAlignedDays: 5)
        let result = try await tool.execute(request(plan))
        expect(result.status == .success, "健康×习惯分组应成功")
        expect(result.events.first?.excerpt.contains("分组差异") == true, "应表述为分组差异")
        expect(result.events.first?.excerpt.contains("不表示因果") == true, "不得表述因果")
    }

    static func test任务与习惯支持受控关联() async throws {
        let tasks = (1...7).map { row("t\($0)", day: $0, value: Double($0)) }
        let habits = (1...7).map { row("a\($0)", day: $0, value: Double($0 * 2)) }
        let tool = HoloCrossDomainTool(dataSource: MockCrossDomainDataSource(values: ["task.daily": tasks, "habit.daily": habits]))
        let plan = HoloCrossDomainQueryPlan(leftSource: "task.daily", leftField: "value", rightSource: "habit.daily", rightField: "value", operation: .correlation)
        let result = try await tool.execute(request(plan))
        expect(result.status == .success, "任务×习惯应成功")
        expect(result.metrics.first?.value == 1, "完全同向数据应得到确定相关系数")
    }

    static func test目标与任务支持受控关联() async throws {
        let goals = (1...7).map { row("g\($0)", day: $0, value: Double($0 * 10)) }
        let tasks = (1...7).map { row("t\($0)", day: $0, value: Double($0)) }
        let tool = HoloCrossDomainTool(dataSource: MockCrossDomainDataSource(values: ["goal.progress.daily": goals, "task.daily": tasks]))
        let plan = HoloCrossDomainQueryPlan(leftSource: "goal.progress.daily", leftField: "value", rightSource: "task.daily", rightField: "value", operation: .groupComparison)
        let result = try await tool.execute(request(plan))
        expect(result.status == .success, "目标×任务应成功")
        expect(result.events.first?.excerpt.contains("不表示因果") == true, "目标×任务也必须保持非因果边界")
    }

    static func test非法字段和未授权组合会被拒绝() {
        let tool = HoloCrossDomainTool(dataSource: MockCrossDomainDataSource(values: [:]))
        let invalidField = request(HoloCrossDomainQueryPlan(leftSource: "task.daily", leftField: "title", rightSource: "habit.daily", rightField: "value", operation: .correlation))
        guard case .invalid = tool.validate(invalidField) else {
            #if HOLO_XCTEST_BRIDGE
            XCTFail("未注册字段必须拒绝")
            return
            #else
            fatalError("未注册字段必须拒绝")
            #endif
        }
        let invalidPair = request(HoloCrossDomainQueryPlan(leftSource: "finance.transactions", leftField: "amount", rightSource: "task.daily", rightField: "value", operation: .correlation))
        guard case .invalid = tool.validate(invalidPair) else {
            #if HOLO_XCTEST_BRIDGE
            XCTFail("未授权跨域组合必须拒绝")
            return
            #else
            fatalError("未授权跨域组合必须拒绝")
            #endif
        }
    }

    static func test对齐天数不足返回明确空结果() async throws {
        let tool = HoloCrossDomainTool(dataSource: MockCrossDomainDataSource(values: [
            "health.sleep": [row("h1", day: 1, value: 6)],
            "finance.transactions": [row("f1", day: 1, value: 10)]
        ]))
        let plan = HoloCrossDomainQueryPlan(leftSource: "health.sleep", leftField: "value", rightSource: "finance.transactions", rightField: "amount", operation: .correlation)
        let result = try await tool.execute(request(plan))
        expect(result.status == .empty, "对齐不足应为空结果")
        expect(result.warnings.first?.code == "INSUFFICIENT_ALIGNED_DAYS", "应返回明确原因")
    }

    static func test财务同日多笔支出应求和且默认排除收入() async throws {
        expect(
            HoloCrossDomainTool.financeSchema.fields.contains(where: { $0.name == "type" }),
            "financeSchema 必须暴露 type 字段"
        )
        // 每天 2 笔支出：第 d 天分别为 d*10 与 d*20，日合计应为 d*30；同时混入一笔 10000 元工资收入（应被默认排除）
        let health = (1...6).map { row("h\($0)", day: $0, value: Double($0)) }
        var finance: [HoloQueryRow] = []
        for day in 1...6 {
            finance.append(row("f-\(day)-a", day: day, value: Double(day * 10), textField: ("type", "expense")))
            finance.append(row("f-\(day)-b", day: day, value: Double(day * 20), textField: ("type", "expense")))
        }
        finance.append(row("salary-1", day: 1, value: 10_000, textField: ("type", "income")))
        let tool = HoloCrossDomainTool(dataSource: MockCrossDomainDataSource(values: [
            "health.sleep": health,
            "finance.transactions": finance
        ]))
        let plan = HoloCrossDomainQueryPlan(
            leftSource: "health.sleep", leftField: "value",
            rightSource: "finance.transactions", rightField: "amount",
            operation: .conditionalAverage, threshold: 4, minimumAlignedDays: 5
        )
        let result = try await tool.execute(request(plan))
        expect(result.status == .success, "同日多笔支出对齐应成功")
        // conditionalAverage 取 left < 4（day 1,2,3），日支出和为 30, 60, 90，均值 = 60（若误取日均会变成 30，若混入工资会暴涨到 3393）
        let value = result.metrics.first?.value ?? 0
        expect(abs(value - 60) < 0.01, "同日多笔支出必须求和（期望 60，实际 \(value)），且不得混入工资收入")
    }
}

#if !HOLO_XCTEST_BRIDGE
@main
private struct HoloStandaloneLauncher {
    static func main() async throws {
        await try HoloCrossDomainToolTests.main()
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
