//
//  ChatAgentFinancePerfBridge.swift
//  HoloTests
//
//  性能基准的版本桥接层（修复后版本）。
//  修复前后的运行时 / 分发器接口有差异（追问条件继承、事实包事件、出口核验），
//  基准测试主体只调用这一层；在修复前的代码树上运行时换成同名文件的基线版本，
//  保证两个版本的测试代码是同一份。
//

import CoreData
import Foundation
import XCTest
@testable import Holo

nonisolated struct PerfTurnOutcome {
    var text: String
    var wallMilliseconds: Double
    /// 从开问到第一张卡片就绪
    var firstCardMilliseconds: Double?
    var droppedSentences: Int
    /// 本轮确认的查询范围（JSON，供追问继承条件）
    var scopeJSON: String?
    /// 本轮真实产生的事实包（ChatAgentFinanceFactRecord），供出口核验计时
    var factRecordBox: Any?
}

/// 事件回调在任意线程触发，用锁保护
private final class PerfEventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var firstCard: ContinuousClock.Instant?
    private var dropped = 0
    private var scope: ChatAgentFinanceQueryScope?
    private var factRecord: ChatAgentFinanceFactRecord?

    func record(_ event: ChatAgentTurnEvent, at instant: ContinuousClock.Instant) {
        lock.lock(); defer { lock.unlock() }
        switch event {
        case .paperCard:
            if firstCard == nil { firstCard = instant }
        case .financeFacts(let record):
            factRecord = record
            scope = record.scope
        case .financeAnswerDropped(let sentences):
            dropped += sentences.count
        default:
            break
        }
    }

    var snapshot: (firstCard: ContinuousClock.Instant?, dropped: Int, scope: ChatAgentFinanceQueryScope?, factRecord: ChatAgentFinanceFactRecord?) {
        lock.lock(); defer { lock.unlock() }
        return (firstCard, dropped, scope, factRecord)
    }
}

@MainActor
enum ChatAgentFinancePerfBridge {

    /// 修复后：注入「主线程参考数据 + 后台流水读取」两个上下文，与正式环境的读取路径一致
    static func makeProvider(
        context: NSManagedObjectContext,
        backgroundContext: NSManagedObjectContext
    ) -> LiveChatAgentLifeDataProvider {
        LiveChatAgentLifeDataProvider(financeContext: context, backgroundFinanceContext: backgroundContext)
    }

    static func makeDispatcher(
        provider: any ChatAgentLifeDataProviding,
        now: @escaping @Sendable () -> Date,
        userInput: String,
        scopeJSON: String?
    ) -> ChatAgentLocalToolDispatcher {
        ChatAgentLocalToolDispatcher(
            dataProvider: provider,
            nowProvider: now,
            currentUserInput: userInput,
            initialFinanceScope: decodeScope(scopeJSON)
        )
    }

    static func runTurn(
        runtime: ChatAgentRuntime,
        history: [ChatAgentMessageDTO],
        userInput: String,
        scopeJSON: String?
    ) async -> PerfTurnOutcome {
        let start = ContinuousClock.now
        let box = PerfEventBox()
        let text = (try? await runtime.runTurn(
            historyMessages: history,
            userInput: userInput,
            previousFinanceScope: decodeScope(scopeJSON)
        ) { event in
            box.record(event, at: ContinuousClock.now)
        }) ?? ""
        let end = ContinuousClock.now
        let state = box.snapshot
        let encodedScope = state.scope.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        return PerfTurnOutcome(
            text: text,
            wallMilliseconds: PerfClock.milliseconds(from: start, to: end),
            firstCardMilliseconds: state.firstCard.map { PerfClock.milliseconds(from: start, to: $0) },
            droppedSentences: state.dropped,
            scopeJSON: encodedScope,
            factRecordBox: state.factRecord
        )
    }

    /// 出口核验的单次耗时：用本轮真实产生的事实包，对同一段正文核验 50 次取平均
    static func guardMilliseconds(factRecordBox: Any, modelText: String) -> Double? {
        guard let record = factRecordBox as? ChatAgentFinanceFactRecord else { return nil }
        let iterations = 50
        let start = ContinuousClock.now
        for _ in 0..<iterations {
            _ = ChatAgentFinanceAnswerGuard.resolve(modelText: modelText, facts: [record], userInput: "")
        }
        return PerfClock.milliseconds(from: start, to: ContinuousClock.now) / Double(iterations)
    }

    private static func decodeScope(_ json: String?) -> ChatAgentFinanceQueryScope? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ChatAgentFinanceQueryScope.self, from: data)
    }
}
