//
//  HoloCloudAnalysisStageTraceContractTests.swift
//  HoloTests
//
//  跨端契约测试：GET /v1/ai/agent/cloud/:id 响应中的 stageTrace 字段与
//  HoloAgentExecutionTrace 步骤合并、数据清单汇总、失败定位、折叠摘要逻辑。
//
//  变更义务（跨端接口契约规范 §二）：
//  - 响应形状真源在 HoloBackend/src/app.js（GET /v1/ai/agent/cloud/:id，行 2390-2425）
//    与 HoloBackend/src/agent/cloudAnalysisTaskStore.js（recordStageStep）。
//  - 改任一端必须同步另一端与本文件；禁止为让测试变绿而单方面修改字面量迁就 iOS 模型。
//

import Foundation
import XCTest
@testable import Holo

final class HoloCloudAnalysisStageTraceContractTests: XCTestCase {

    // 真源：HoloBackend/src/app.js GET /v1/ai/agent/cloud/:id (L2399-L2424)
    func testDecodeRunningStatusWithStageTraceFromBackendContract() throws {
        let backendJSON = """
        {
          "status": "running",
          "stage": "deep_analysis",
          "stageRevision": 4,
          "stageUpdatedAt": 1765520024000,
          "stageTrace": [
            {
              "id": "compute_facts",
              "status": "done",
              "startedAt": 1765520002000,
              "finishedAt": 1765520006300,
              "detail": "已整理 11 条事实指标"
            },
            {
              "id": "read_memory",
              "status": "done",
              "startedAt": 1765520006300,
              "finishedAt": 1765520006900,
              "detail": "参考了个人档案及 3 条已确认理解"
            },
            {
              "id": "deep_analysis",
              "status": "running",
              "startedAt": 1765520007000,
              "finishedAt": null,
              "detail": null
            }
          ]
        }
        """

        let response = try JSONDecoder().decode(
            HoloCloudAnalysisClient.StatusResponse.self,
            from: Data(backendJSON.utf8)
        )

        XCTAssertEqual(response.status, "running")
        XCTAssertEqual(response.stage, "deep_analysis")
        XCTAssertEqual(response.stageRevision, 4)
        XCTAssertEqual(response.stageTrace?.count, 3)
        XCTAssertEqual(response.stageTrace?[0].id, "compute_facts")
        XCTAssertEqual(response.stageTrace?[0].status, "done")
        XCTAssertEqual(response.stageTrace?[0].detail, "已整理 11 条事实指标")
        XCTAssertEqual(response.stageTrace?[2].id, "deep_analysis")
        XCTAssertNil(response.stageTrace?[2].finishedAt)
    }

    // 兼容未发版的旧后端：响应不含 stageTrace 字段时应正常解码为 nil
    func testDecodeLegacyStatusWithoutStageTrace() throws {
        let legacyJSON = """
        {
          "status": "running"
        }
        """

        let response = try JSONDecoder().decode(
            HoloCloudAnalysisClient.StatusResponse.self,
            from: Data(legacyJSON.utf8)
        )

        XCTAssertEqual(response.status, "running")
        XCTAssertNil(response.stageTrace)
    }

    func testExecutionTraceAppliesCloudStagesAndProducesCollapsedSummary() {
        let start = Date(timeIntervalSince1970: 1_765_520_000)
        var trace = HoloAgentExecutionTrace.initialDeepAnalysis(startedAt: start, windowLabel: "近 30 天")
        let sources = [
            HoloAgentReadDataSource(key: "finance.transactions", displayName: "消费与收支", metaText: "142 笔 · 11/12–12/12", count: 142, isMissing: false),
            HoloAgentReadDataSource(key: "habit.daily", displayName: "习惯打卡", metaText: "86 条 · 11/12–12/12", count: 86, isMissing: false),
            HoloAgentReadDataSource(key: "health.daily", displayName: "健康与睡眠摘要", metaText: "暂无记录", count: 0, isMissing: true),
        ]
        trace.markSyncUploaded(at: start.addingTimeInterval(2), dataSources: sources, includesMemory: true)

        trace.applyCloudStageTrace([
            .init(id: "read_memory", status: "done", startedAtMs: 1_765_520_002_000, finishedAtMs: 1_765_520_002_600, detail: "已加载个人档案"),
            .init(id: "compute_facts", status: "done", startedAtMs: 1_765_520_002_600, finishedAtMs: 1_765_520_007_000, detail: "已整理 11 条事实指标"),
            .init(id: "deep_analysis", status: "running", startedAtMs: 1_765_520_007_000, finishedAtMs: nil, detail: nil),
        ], asOf: start.addingTimeInterval(15))

        XCTAssertEqual(trace.activeHeadline, "正在深度分析与归纳结论")
        XCTAssertEqual(trace.steps.first(where: { $0.id == "sync_data" })?.state, .done)
        XCTAssertEqual(trace.steps.first(where: { $0.id == "read_memory" })?.detail, "已加载个人档案")
        XCTAssertEqual(trace.steps.first(where: { $0.id == "deep_analysis" })?.state, .active)
        XCTAssertEqual(trace.activeDataSourceCount, 2)

        trace.markCompleted(at: start.addingTimeInterval(38))
        XCTAssertEqual(trace.outcome, .completed)
        XCTAssertTrue(trace.steps.allSatisfy { $0.state == .done })
        XCTAssertEqual(trace.collapsedSummaryText(asOf: start.addingTimeInterval(38)), "已完成 7 步 · 查阅 2 类数据与记忆 · 38秒")
    }

    func testExecutionTraceMarksFailedStepNumberAccurately() {
        let start = Date(timeIntervalSince1970: 1_765_520_000)
        var trace = HoloAgentExecutionTrace.initialDeepAnalysis(startedAt: start)
        trace.markSyncUploaded(at: start.addingTimeInterval(1), dataSources: [], includesMemory: false)
        trace.applyCloudStageTrace([
            .init(id: "read_memory", status: "done", startedAtMs: 1_765_520_001_000, finishedAtMs: 1_765_520_001_500, detail: nil),
            .init(id: "compute_facts", status: "failed", startedAtMs: 1_765_520_001_500, finishedAtMs: 1_765_520_005_000, detail: "连接超时"),
        ], asOf: start.addingTimeInterval(5))
        trace.markFailed(reason: "连接超时", at: start.addingTimeInterval(5))

        XCTAssertEqual(trace.outcome, .failed)
        XCTAssertEqual(trace.failedStepNumber, 4)
    }

    func testSnapshotSummaryExtractsRealCountsAndMarksMissingCoreDomains() throws {
        let snapshotJSON = """
        {
          "version": 1,
          "generatedAt": "2026-12-12T14:00:00+08:00",
          "historyDays": 30,
          "profileBrief": "产品经理",
          "datasets": {
            "finance.transactions": {
              "coveredFrom": "2026-11-12T08:00:00+08:00",
              "rows": [{ "amount": 38 }, { "amount": 22 }]
            },
            "habit.daily": {
              "rows": []
            }
          }
        }
        """
        let now = ISO8601DateFormatter().date(from: "2026-12-12T14:00:00+08:00") ?? Date()
        let summary = HoloCloudAnalysisSnapshotBuilder.summarizeEncodedSnapshot(
            Data(snapshotJSON.utf8),
            fallbackHistoryDays: 30,
            now: now
        )

        XCTAssertTrue(summary.includesMemory)
        XCTAssertEqual(summary.windowLabel, "近 30 天")
        let finance = summary.sources.first(where: { $0.key == "finance.transactions" })
        XCTAssertEqual(finance?.count, 2)
        XCTAssertEqual(finance?.isMissing, false)
        XCTAssertEqual(finance?.metaText, "2 笔 · 11/12–12/12")

        let habit = summary.sources.first(where: { $0.key == "habit.daily" })
        XCTAssertEqual(habit?.isMissing, true)
        XCTAssertEqual(habit?.metaText, "暂无记录")
    }

    // 真源：HoloBackend/src/app.js POST /v1/ai/agent/cloud/start (L2346-L2417)
    func testDecodeStartResponseWithDomainScopeFromBackendContract() throws {
        let backendJSON = """
        {
          "taskId": "task-finance-001",
          "status": "uploading",
          "expiresAt": 1766120000000,
          "domainScope": {
            "mode": "single",
            "domains": ["finance"],
            "includeCrossDomain": false,
            "source": "llm",
            "reason": "仅询问消费结构与大额小额分布"
          }
        }
        """

        let response = try JSONDecoder().decode(
            HoloCloudAnalysisClient.StartResponse.self,
            from: Data(backendJSON.utf8)
        )

        XCTAssertEqual(response.taskId, "task-finance-001")
        XCTAssertEqual(response.status, "uploading")
        XCTAssertEqual(response.domainScope?.mode, "single")
        XCTAssertEqual(response.domainScope?.domains, ["finance"])
        XCTAssertEqual(response.domainScope?.includeCrossDomain, false)
        XCTAssertEqual(response.domainScope?.source, "llm")
    }

    // 兼容未发版的旧后端：start 响应不含 domainScope 时应正常解码为 nil
    func testDecodeLegacyStartResponseWithoutDomainScope() throws {
        let legacyJSON = """
        {
          "taskId": "task-legacy-001",
          "status": "uploading",
          "expiresAt": 1766120000000
        }
        """

        let response = try JSONDecoder().decode(
            HoloCloudAnalysisClient.StartResponse.self,
            from: Data(legacyJSON.utf8)
        )

        XCTAssertEqual(response.taskId, "task-legacy-001")
        XCTAssertNil(response.domainScope)
    }

    func testSingleDomainFinanceSnapshotHidesUnselectedDomainsAndFiltersDatasets() throws {
        let financeOnlyScope = HoloCloudAnalysisClient.StartResponse.DomainScope(
            mode: "single",
            domains: ["finance"],
            includeCrossDomain: false,
            source: "llm",
            reason: "聚焦消费与收支分析"
        )

        XCTAssertTrue(HoloCloudAnalysisSnapshotBuilder.datasetAllowed("finance.transactions", for: financeOnlyScope))
        XCTAssertTrue(HoloCloudAnalysisSnapshotBuilder.datasetAllowed("project.items", for: financeOnlyScope))
        XCTAssertFalse(HoloCloudAnalysisSnapshotBuilder.datasetAllowed("habit.daily", for: financeOnlyScope))
        XCTAssertFalse(HoloCloudAnalysisSnapshotBuilder.datasetAllowed("health.sleep", for: financeOnlyScope))
        XCTAssertFalse(HoloCloudAnalysisSnapshotBuilder.datasetAllowed("task.daily", for: financeOnlyScope))
        XCTAssertFalse(HoloCloudAnalysisSnapshotBuilder.datasetAllowed("thought.entries", for: financeOnlyScope))

        let snapshotJSON = """
        {
          "version": 1,
          "generatedAt": "2026-12-18T10:00:00+08:00",
          "historyDays": 180,
          "profileBrief": "请称呼我为东林",
          "answerTask": {
            "scenarioID": "finance",
            "userQuestion": "最近钱花哪了？",
            "questionKind": "diagnosis",
            "requestedDomains": ["finance"],
            "includeCrossDomain": false
          },
          "datasets": {
            "finance.transactions": {
              "coveredFrom": "2026-11-18T08:00:00+08:00",
              "rows": [{ "amount": 58 }, { "amount": 120 }]
            }
          }
        }
        """
        let now = ISO8601DateFormatter().date(from: "2026-12-18T10:00:00+08:00") ?? Date()
        let summary = HoloCloudAnalysisSnapshotBuilder.summarizeEncodedSnapshot(
            Data(snapshotJSON.utf8),
            fallbackHistoryDays: 180,
            now: now,
            domainScope: financeOnlyScope
        )

        XCTAssertTrue(summary.includesMemory, "个人档案必须无条件保留")
        XCTAssertEqual(summary.sources.count, 1, "单域财务应只展示消费与收支，隐藏未选中的习惯/健康等领域")
        XCTAssertEqual(summary.sources.first?.key, "finance.transactions")
        XCTAssertEqual(summary.sources.first?.count, 2)
    }
}
