//
//  HoloMatterTool.swift
//  Holo
//
//  进行中的事（HoloMatter）只读工具：
//  让全局 Agent 与云端深度分析能够看到用户当前正在推进的多步事项及未闭环项，
//  仅返回活跃事项摘要（不拉历史归档全文，控制 Token 成本）。
//

import Foundation

// MARK: - Value Types (tool-local)

nonisolated struct HoloMatterToolRecord: Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var typeLabel: String?
    var phase: String?
    var targetDate: Date?
    var updatedAt: Date
    var openLoopCount: Int
    var waitingLoopCount: Int
    var openLoopTitles: [String]
}

nonisolated struct HoloMatterToolSnapshot: Codable, Equatable, Sendable {
    var activeMatters: [HoloMatterToolRecord]
}

// MARK: - DataSource Protocol

protocol HoloMatterDataSource: Sendable {
    func activeSnapshot(limit: Int) async -> HoloMatterToolSnapshot
}

// MARK: - Tool

nonisolated struct HoloMatterTool: HoloDataTool {

    let descriptor = HoloToolDescriptor(
        name: "matter",
        description: "进行中的事查询（活跃事项列表 / 未闭环项与等待项进展），仅覆盖活跃推进中的事项",
        supportedQueries: ["active_summary", "open_loops"],
        supportedTimeRanges: ["recent", "30d", "90d"],
        outputMetrics: [
            "matter.active.count",
            "matter.open_loop.count",
            "matter.waiting_loop.count"
        ],
        sensitivityPolicy: "sensitive"
    )

    private let dataSource: HoloMatterDataSource

    init(dataSource: HoloMatterDataSource) {
        self.dataSource = dataSource
    }

    func validate(_ request: HoloToolRequest) -> HoloToolValidationResult {
        descriptor.supportedQueries.contains(request.query)
            ? .valid
            : .invalid(reason: "不支持的事项查询：\(request.query)")
    }

    func execute(_ request: HoloToolRequest) async throws -> HoloDataToolResult {
        let snapshot = await dataSource.activeSnapshot(limit: 30)
        guard !snapshot.activeMatters.isEmpty else {
            return HoloDataToolResult(
                toolRequestID: request.id,
                tool: request.tool,
                status: .empty,
                coverage: nil,
                metrics: [],
                events: [],
                warnings: [HoloToolWarning(code: "NO_ACTIVE_MATTER", message: "当前没有进行中的事项")],
                error: nil,
                sensitivity: .sensitive
            )
        }

        let totalOpenLoops = snapshot.activeMatters.reduce(0) { $0 + $1.openLoopCount }
        let totalWaitingLoops = snapshot.activeMatters.reduce(0) { $0 + $1.waitingLoopCount }
        let metrics: [HoloMetric] = [
            HoloMetric(metricKey: "matter.active.count", value: Double(snapshot.activeMatters.count), unit: "件", baselineValue: nil, comparison: nil),
            HoloMetric(metricKey: "matter.open_loop.count", value: Double(totalOpenLoops), unit: "条", baselineValue: nil, comparison: nil),
            HoloMetric(metricKey: "matter.waiting_loop.count", value: Double(totalWaitingLoops), unit: "条", baselineValue: nil, comparison: nil)
        ]

        let events: [HoloEvidenceEvent]
        switch request.query {
        case "open_loops":
            events = snapshot.activeMatters
                .filter { $0.openLoopCount > 0 || $0.waitingLoopCount > 0 }
                .prefix(10)
                .map { item in
                    let preview = item.openLoopTitles.prefix(3).joined(separator: "、")
                    let detail = preview.isEmpty ? "待推进 \(item.openLoopCount) 项" : preview
                    return HoloEvidenceEvent(
                        id: "matter-loops-\(item.id.uuidString)",
                        occurredAt: item.targetDate ?? item.updatedAt,
                        metricKey: "matter.open_loop.count",
                        metricValue: Double(item.openLoopCount),
                        excerpt: "\(item.title)：未闭环 \(item.openLoopCount) 项（\(detail)）"
                    )
                }
        default:
            events = snapshot.activeMatters.prefix(10).map { item in
                let phaseText = item.phase.map { "[\($0)] " } ?? ""
                return HoloEvidenceEvent(
                    id: "matter-\(item.id.uuidString)",
                    occurredAt: item.targetDate ?? item.updatedAt,
                    metricKey: "matter.active.count",
                    metricValue: Double(item.openLoopCount),
                    excerpt: "\(phaseText)\(item.title)（未闭环 \(item.openLoopCount) 项，等待 \(item.waitingLoopCount) 项）"
                )
            }
        }

        return HoloDataToolResult(
            toolRequestID: request.id,
            tool: request.tool,
            status: .success,
            coverage: nil,
            metrics: metrics,
            events: events,
            warnings: [],
            error: nil,
            sensitivity: .sensitive
        )
    }
}
