//
//  HarnessTelemetry.swift
//  Holo
//
//  HoloAI Harness 2.0（P2）隐私友好本地可观测与回归度量底座（iOS / macOS 共享，纯 Swift）。
//  红线：
//  1. 绝不记录任何用户原话、回复正文、金额、分类名或个人实体，仅保留脱敏计数、耗时与策略枚举；
//  2. 不在 App 界面增加任何调试入口，仅供自动化测试与离线回归评估模型/策略变更效果。
//

import Foundation

nonisolated enum HarnessToolSlimmingPolicy: String, Equatable, Sendable {
    /// 默认关闭：每轮传递完整工具清单（与历史行为 100% 一致）
    case disabled
    /// 追问预取已命中且用户无明确写意图时，收口轮改传只读工具清单
    case readOnlyAfterPrefetch
    /// 用户无明确写意图时，所有只读轮次仅传只读工具清单（D5 实验档）
    case readOnlyWhenNoWriteIntent
}

nonisolated final class HarnessTelemetryCollector: @unchecked Sendable {
    static let shared = HarnessTelemetryCollector()

    struct TurnMetric: Equatable, Sendable {
        let timestamp: Date
        let durationMs: Int
        let roundsUsed: Int
        let toolSchemaCharsSent: Int
        let toolSchemaCharsSaved: Int
        let prefetchHit: Bool
        let intercepts: [ChatAgentIntercept]
        let slimmingPolicy: HarnessToolSlimmingPolicy
    }

    struct Summary: Equatable, Sendable {
        let sampleCount: Int
        let p50DurationMs: Int
        let p95DurationMs: Int
        let avgRoundsUsed: Double
        let prefetchHitCount: Int
        let totalToolSchemaCharsSaved: Int
        let interceptCounts: [ChatAgentIntercept: Int]
    }

    private let lock = NSLock()
    private let capacity: Int
    private var buffer: [TurnMetric] = []

    init(capacity: Int = 200) {
        self.capacity = max(1, capacity)
    }

    func record(_ metric: TurnMetric) {
        lock.lock()
        buffer.append(metric)
        if buffer.count > capacity {
            buffer.removeFirst(buffer.count - capacity)
        }
        lock.unlock()
    }

    func reset() {
        lock.lock()
        buffer.removeAll()
        lock.unlock()
    }

    func summary() -> Summary {
        lock.lock()
        let snapshot = buffer
        lock.unlock()

        guard !snapshot.isEmpty else {
            return Summary(
                sampleCount: 0,
                p50DurationMs: 0,
                p95DurationMs: 0,
                avgRoundsUsed: 0,
                prefetchHitCount: 0,
                totalToolSchemaCharsSaved: 0,
                interceptCounts: [:]
            )
        }

        let sortedDurations = snapshot.map(\.durationMs).sorted()
        let p50 = sortedDurations[Int(Double(sortedDurations.count - 1) * 0.5)]
        let p95 = sortedDurations[Int(Double(sortedDurations.count - 1) * 0.95)]
        let avgRounds = Double(snapshot.reduce(0) { $0 + $1.roundsUsed }) / Double(snapshot.count)
        let prefetchHits = snapshot.filter(\.prefetchHit).count
        let savedChars = snapshot.reduce(0) { $0 + $1.toolSchemaCharsSaved }
        var counts: [ChatAgentIntercept: Int] = [:]
        for m in snapshot {
            for kind in m.intercepts {
                counts[kind, default: 0] += 1
            }
        }

        return Summary(
            sampleCount: snapshot.count,
            p50DurationMs: p50,
            p95DurationMs: p95,
            avgRoundsUsed: (avgRounds * 100).rounded() / 100,
            prefetchHitCount: prefetchHits,
            totalToolSchemaCharsSaved: savedChars,
            interceptCounts: counts
        )
    }
}
