//
//  HoloAgentExecutionTrace.swift
//  Holo
//
//  Agent 执行步骤外显与真实阅读数据清单（2026-12-12 方案 A：纸本编目脉络）。
//  - 运行态与失败态存入 ChatMessage.extractedDataJSON["agentExecutionTrace"]（零 CoreData Schema 变更）；
//  - 完成态同步落入 HoloRenderedAgentResult.executionTrace，确保历史对话随时可展开回看。
//

import Foundation

/// 本次分析/查询实际读取到的单类数据（来自本机快照打包的真实统计，不编造）。
nonisolated struct HoloAgentReadDataSource: Codable, Equatable, Sendable, Identifiable {
    let key: String
    let displayName: String
    /// 如 "142 笔 · 11/12–12/12"、"86 次 · 6 个习惯"、"28 天日聚合"、"暂无记录"
    let metaText: String
    /// 数据条数（用于汇总统计有效数据源个数）
    var count: Int = 0
    /// 是否为空/未授权/未填写（UI 淡灰诚实展示）
    var isMissing: Bool = false

    var id: String { key }
}

/// 执行轨迹中的单个步骤。
nonisolated struct HoloAgentTraceStep: Codable, Equatable, Sendable, Identifiable {
    enum TraceStepState: String, Codable, Equatable, Sendable {
        case pending
        case active
        case done
        case failed
    }

    let id: String
    var title: String
    var state: TraceStepState
    var startedAt: Date? = nil
    var finishedAt: Date? = nil
    /// 步骤下的简短说明（仅当前进行中或完成后有真实计数/修正摘要时显示）
    var detail: String? = nil

    /// 格式化单步耗时（如 "2.1s" / "1m 12s"）
    func durationText(asOf now: Date = Date()) -> String? {
        switch state {
        case .pending:
            return nil
        case .active:
            return String(localized: "进行中…")
        case .done, .failed:
            guard let startedAt else { return nil }
            let end = finishedAt ?? now
            let seconds = max(0, end.timeIntervalSince(startedAt))
            if seconds < 0.1 { return nil }
            if seconds < 60 {
                return String(format: "%.1fs", seconds)
            }
            let mins = Int(seconds) / 60
            let secs = Int(seconds) % 60
            return "\(mins)m \(secs)s"
        }
    }
}

/// Agent 完整执行轨迹（支持深度分析、周期回放、个人情境规划、本地快查）。
nonisolated struct HoloAgentExecutionTrace: Codable, Equatable, Sendable {
    enum TraceKind: String, Codable, Equatable, Sendable {
        case deepAnalysis
        case periodReplay
        case contextPlan
        case quickQuery
    }

    enum TraceOutcome: String, Codable, Equatable, Sendable {
        case running
        case completed
        case failed
        case cancelled
    }

    static let extractedDataKey = "agentExecutionTrace"

    var kind: TraceKind
    var outcome: TraceOutcome
    var startedAt: Date
    var finishedAt: Date? = nil
    /// 运行中的顶部实时标题（如「正在深度分析与归纳结论」）
    var activeHeadline: String
    /// 本次分析/查询实际读取的数据清单
    var dataSources: [HoloAgentReadDataSource] = []
    /// 有序步骤列表
    var steps: [HoloAgentTraceStep] = []
    /// 中断/失败时的底部补充提示（如「云端临时波动，本次数据已自动清理，未产生留存。」）
    var failureNote: String? = nil
    /// 是否包含个人档案或已确认记忆
    var includesMemory: Bool = false

    /// 有效读取的数据源类别数量（排除缺失/未授权项）
    var activeDataSourceCount: Int {
        dataSources.filter { !$0.isMissing }.count
    }

    /// 失败或中断时停在第几步（1-based）
    var failedStepNumber: Int? {
        if let idx = steps.firstIndex(where: { $0.state == .failed }) {
            return idx + 1
        }
        if outcome == .failed || outcome == .cancelled,
           let idx = steps.firstIndex(where: { $0.state == .active }) {
            return idx + 1
        }
        return nil
    }

    /// 已完成步骤数
    var completedStepCount: Int {
        steps.filter { $0.state == .done }.count
    }

    /// 折叠成单行时的安静摘要文案（严格贴合方案 A 原型）
    func collapsedSummaryText(asOf now: Date = Date()) -> String {
        let totalSeconds = max(0, (finishedAt ?? now).timeIntervalSince(startedAt))
        let durationLabel: String
        if totalSeconds < 10 {
            durationLabel = String(format: "%.1f秒", max(0.1, totalSeconds))
        } else if totalSeconds < 60 {
            durationLabel = "\(Int(totalSeconds.rounded()))秒"
        } else {
            let mins = Int(totalSeconds) / 60
            let secs = Int(totalSeconds) % 60
            durationLabel = secs > 0 ? "\(mins)分\(secs)秒" : "\(mins)分钟"
        }

        if kind == .quickQuery {
            if let first = dataSources.first(where: { !$0.isMissing }) {
                return String(localized: "已查阅 \(first.displayName)（\(first.metaText)）· \(durationLabel)")
            }
            return String(localized: "已查阅本机记录 · \(durationLabel)")
        }

        let stepCount = max(completedStepCount, steps.count)
        let sourceCount = activeDataSourceCount
        if sourceCount > 0 && includesMemory {
            return String(localized: "已完成 \(stepCount) 步 · 查阅 \(sourceCount) 类数据与记忆 · \(durationLabel)")
        } else if sourceCount > 0 {
            return String(localized: "已完成 \(stepCount) 步 · 查阅 \(sourceCount) 类数据 · \(durationLabel)")
        } else {
            return String(localized: "已完成 \(stepCount) 步 · \(durationLabel)")
        }
    }

    /// 实时运行态已用时间文案（如「已用 24 秒」）
    func elapsedText(asOf now: Date = Date()) -> String {
        let seconds = max(0, Int((finishedAt ?? now).timeIntervalSince(startedAt)))
        if seconds < 60 {
            return String(localized: "已用 \(seconds) 秒")
        }
        let mins = seconds / 60
        let secs = seconds % 60
        return String(localized: "已用 \(mins) 分 \(secs) 秒")
    }

    // MARK: - JSON 编解码

    func encodedJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from json: String?) -> HoloAgentExecutionTrace? {
        guard let json, !json.isEmpty, let data = json.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode(HoloAgentExecutionTrace.self, from: data)
    }

    // MARK: - 深度分析标准 6 步骨架与服务端轨迹合并

    static func initialDeepAnalysis(
        startedAt: Date = Date(),
        windowLabel: String? = nil,
        dataSources: [HoloAgentReadDataSource] = [],
        includesMemory: Bool = false
    ) -> HoloAgentExecutionTrace {
        let syncTitle = windowLabel.map { String(localized: "同步\($0)数据") } ?? String(localized: "同步本机分析数据")
        return HoloAgentExecutionTrace(
            kind: .deepAnalysis,
            outcome: .running,
            startedAt: startedAt,
            activeHeadline: String(localized: "正在理解问题并确定数据范围"),
            dataSources: dataSources,
            steps: [
                HoloAgentTraceStep(id: "plan_scope", title: String(localized: "理解问题并确定数据范围"), state: .active, startedAt: startedAt),
                HoloAgentTraceStep(id: "sync_data", title: syncTitle, state: .pending),
                HoloAgentTraceStep(id: "read_memory", title: String(localized: "读取个人档案与记忆"), state: .pending),
                HoloAgentTraceStep(id: "compute_facts", title: String(localized: "计算指标与同变关系"), state: .pending),
                HoloAgentTraceStep(id: "deep_analysis", title: String(localized: "深度分析与撰写结论"), state: .pending),
                HoloAgentTraceStep(id: "verify_facts", title: String(localized: "核对数字与事实一致性"), state: .pending),
                HoloAgentTraceStep(id: "finalize_report", title: String(localized: "生成报告并同步回本机"), state: .pending),
            ],
            includesMemory: includesMemory
        )
    }

    /// 标记第 0 步（理解问题与定域）完成，并按范围动态调整后续步骤文案。
    mutating func markScopePlanned(
        at now: Date = Date(),
        detail: String?,
        singleDomainLabel: String? = nil
    ) {
        if let idx = steps.firstIndex(where: { $0.id == "plan_scope" }) {
            steps[idx].state = .done
            steps[idx].finishedAt = now
            if let detail, !detail.isEmpty {
                steps[idx].detail = detail
            }
        }
        if let syncIdx = steps.firstIndex(where: { $0.id == "sync_data" }),
           steps[syncIdx].state == .pending {
            steps[syncIdx].state = .active
            steps[syncIdx].startedAt = now
        }
        if let singleDomainLabel, !singleDomainLabel.isEmpty,
           let computeIdx = steps.firstIndex(where: { $0.id == "compute_facts" }) {
            steps[computeIdx].title = String(localized: "计算\(singleDomainLabel)指标")
        }
        activeHeadline = String(localized: "正在按需整理并加密上传数据")
    }

    /// 标记第 1 步（本机同步与加密上传）完成，等待云端接管。
    mutating func markSyncUploaded(
        at now: Date = Date(),
        dataSources: [HoloAgentReadDataSource],
        includesMemory: Bool
    ) {
        self.dataSources = dataSources
        self.includesMemory = includesMemory
        if let planIdx = steps.firstIndex(where: { $0.id == "plan_scope" }),
           steps[planIdx].state != .done {
            steps[planIdx].state = .done
            steps[planIdx].finishedAt = steps[planIdx].finishedAt ?? now
        }
        if let idx = steps.firstIndex(where: { $0.id == "sync_data" }) {
            steps[idx].state = .done
            steps[idx].finishedAt = now
        }
        if let nextIdx = steps.firstIndex(where: { $0.id == "read_memory" }),
           steps[nextIdx].state == .pending {
            steps[nextIdx].state = .active
            steps[nextIdx].startedAt = now
        }
        activeHeadline = String(localized: "云端正在读取你的数据与记忆")
    }

    /// 服务端下发的步骤项（与 HoloCloudAnalysisClient.StatusResponse.StageTraceItem 同构）。
    struct CloudStepUpdate: Sendable, Equatable {
        let id: String
        let status: String
        let startedAtMs: Double?
        let finishedAtMs: Double?
        let detail: String?
    }

    /// 用服务端真实 `stageTrace` 刷新云端各步状态、真实起止时间与计数说明。
    /// 若服务端未返回 `stageTrace`（旧后端兼容），保留本机同步完成态并推进到深度分析进行中。
    mutating func applyCloudStageTrace(_ cloudSteps: [CloudStepUpdate]?, asOf now: Date = Date()) {
        // 确保前置本机步骤已完成
        for localID in ["plan_scope", "sync_data"] {
            if let idx = steps.firstIndex(where: { $0.id == localID }), steps[idx].state != .done {
                steps[idx].state = .done
                steps[idx].finishedAt = steps[idx].finishedAt ?? now
            }
        }

        guard let cloudSteps, !cloudSteps.isEmpty else {
            // 兼容未发版的旧后端：优雅展示深度分析进行中，不卡在第一步
            if let idx = steps.firstIndex(where: { $0.id == "deep_analysis" }), steps[idx].state == .pending {
                for i in 1..<idx {
                    if steps[i].state == .pending || steps[i].state == .active {
                        steps[i].state = .done
                        steps[i].finishedAt = steps[i].finishedAt ?? now
                    }
                }
                steps[idx].state = .active
                steps[idx].startedAt = steps[idx].startedAt ?? now
                activeHeadline = String(localized: "正在云端深度分析中")
            }
            return
        }

        let byID = Dictionary(cloudSteps.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var latestActiveTitle: String? = nil

        for idx in steps.indices {
            let stepID = steps[idx].id
            guard let remote = byID[stepID] else { continue }
            switch remote.status {
            case "done":
                steps[idx].state = .done
            case "failed":
                steps[idx].state = .failed
            default:
                steps[idx].state = .active
                latestActiveTitle = Self.activeHeadline(for: stepID)
            }
            if let s = remote.startedAtMs {
                steps[idx].startedAt = Date(timeIntervalSince1970: s / 1000)
            }
            if let f = remote.finishedAtMs {
                steps[idx].finishedAt = Date(timeIntervalSince1970: f / 1000)
            }
            if let d = remote.detail, !d.isEmpty {
                steps[idx].detail = d
            }
        }

        if let latestActiveTitle {
            activeHeadline = latestActiveTitle
        }
    }

    mutating func markCompleted(at now: Date = Date()) {
        outcome = .completed
        finishedAt = now
        for idx in steps.indices {
            if steps[idx].state != .done {
                steps[idx].state = .done
                steps[idx].startedAt = steps[idx].startedAt ?? now
                steps[idx].finishedAt = steps[idx].finishedAt ?? now
            }
        }
        activeHeadline = String(localized: "分析已完成")
    }

    mutating func markFailed(reason: String?, at now: Date = Date()) {
        outcome = .failed
        finishedAt = now
        failureNote = reason
        if !steps.contains(where: { $0.state == .failed }) {
            if let activeIdx = steps.firstIndex(where: { $0.state == .active }) {
                steps[activeIdx].state = .failed
                steps[activeIdx].finishedAt = now
                if let reason, !reason.isEmpty {
                    steps[activeIdx].detail = reason
                }
            } else if let pendingIdx = steps.firstIndex(where: { $0.state == .pending }) {
                steps[pendingIdx].state = .failed
                steps[pendingIdx].startedAt = now
                steps[pendingIdx].finishedAt = now
                if let reason, !reason.isEmpty {
                    steps[pendingIdx].detail = reason
                }
            }
        }
        activeHeadline = String(localized: "分析已中断")
    }

    mutating func markCancelled(at now: Date = Date()) {
        outcome = .cancelled
        finishedAt = now
        activeHeadline = String(localized: "已停止本次分析")
    }

    private static func activeHeadline(for stepID: String) -> String {
        switch stepID {
        case "plan_scope": return String(localized: "正在理解问题并确定数据范围")
        case "sync_data": return String(localized: "正在整理并加密上传数据")
        case "read_memory": return String(localized: "正在读取你的个人档案与记忆")
        case "compute_facts": return String(localized: "正在进行数据统计与指标计算")
        case "deep_analysis": return String(localized: "正在深度分析与归纳结论")
        case "verify_facts": return String(localized: "正在逐句核对数字与事实")
        case "finalize_report": return String(localized: "正在生成报告并同步回本机")
        default: return String(localized: "正在云端深度分析中")
        }
    }
}
