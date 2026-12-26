//
//  CategoryInductionScheduler.swift
//  Holo
//
//  分类规律归纳的调度（2026-12-22 P2-08）。
//  归纳学习是记账时顺手触发的后台请求。此前每达到阈值就直接发一次，没有在途合并、
//  失败退避和前后台判断：连续记两笔会发两次相同请求，失败后下一次记账立刻再发，
//  App 一切后台请求就被系统中断（线上 18 次里 13 次是这样中断的）。
//  这里统一决定「这次要不要发、什么时候发、发完记什么」，网络与保存由调用方注入。
//

import Foundation
import os
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
final class CategoryInductionScheduler {

    /// 一次归纳的对象：某个交易类型下的一级 / 二级分类
    struct Target: Hashable {
        let targetPrimary: String
        let targetSub: String
        let transactionType: TransactionType
    }

    enum Outcome: Equatable {
        /// 归纳出了规则并已保存
        case ruleSaved
        /// 模型给出了结论但置信度不够或无法解析：样本版本没变之前不再重发
        case noRule
    }

    struct Statistics: Equatable {
        /// 调用方发起的触发次数
        var triggered = 0
        /// 真正发出去的网络请求次数
        var started = 0
        /// 同一分类已有请求在途而合并掉的次数
        var mergedInFlight = 0
        /// 同一样本版本近期失败过、仍在退避期内而按住的次数
        var suppressedByBackoff = 0
        /// App 不在前台、推迟到回前台再发的次数
        var deferredToForeground = 0
        /// 被取消的请求次数（分类被删、账号切换、App 退出）
        var cancelled = 0
        var ruleSaved = 0
        var noRule = 0
        var failed = 0
        /// 规则算出来了但分类已被改名 / 删除，丢弃不保存
        var discardedStaleTarget = 0
        /// 等待新样本而没发的次数（样本版本没变）
        var awaitingNewSamples = 0
    }

    struct Dependencies {
        var now: () -> Date = Date.init
        /// App 是否在前台。后台发请求会被系统中断，归纳推迟到回前台
        var isApplicationActive: () -> Bool
        /// 目标分类此刻是否仍然存在且名字没变（防止把规则存到已被改名 / 删除的分类上）
        var isTargetValid: (Target) -> Bool
        /// 真正执行一次归纳（组 prompt、调模型、解析）。返回是否得到规则
        var perform: ([InductionSampleRef], Target) async throws -> Outcome
    }

    /// 传给执行闭包的样本快照：只含归纳需要的字段
    struct InductionSampleRef: Equatable {
        let candidate: String
        let targetSub: String
    }

    private struct Attempt {
        let fingerprint: String
        let lastAt: Date
        let consecutiveFailures: Int
        /// 这次样本版本已有结论（保存了规则，或判定归纳不出），等新样本
        let resolved: Bool
    }

    /// 失败后的等待时间：1 分钟、5 分钟、30 分钟，之后保持 2 小时
    static let backoffSchedule: [TimeInterval] = [60, 300, 1800, 7200]

    private let dependencies: Dependencies
    private let logger = Logger(subsystem: "com.holo.app", category: "CategoryInductionScheduler")

    private var inFlight: Set<Target> = []
    private var inFlightFingerprint: [Target: String] = [:]
    /// 在途期间又来了新样本：发完这一轮再按新样本补发一次
    private var rerunWithFingerprint: [Target: String] = [:]
    private var attempts: [Target: Attempt] = [:]
    private var deferred: [Target: (fingerprint: String, samples: [InductionSampleRef])] = [:]
    private var tasks: [Target: Task<Void, Never>] = [:]
    /// 尚未结束的请求（含被取消后仍在收尾的），drain 时逐个等完
    private var liveTasks: [UUID: Task<Void, Never>] = [:]
    private(set) var statistics = Statistics()
    private var activeObserver: NSObjectProtocol?

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
        let becameActive: Notification.Name
        #if canImport(UIKit)
        becameActive = UIApplication.didBecomeActiveNotification
        #elseif canImport(AppKit)
        becameActive = NSApplication.didBecomeActiveNotification
        #else
        becameActive = Notification.Name("CategoryInductionScheduler.didBecomeActive")
        #endif
        activeObserver = NotificationCenter.default.addObserver(forName: becameActive, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applicationDidBecomeActive() }
        }
    }

    deinit {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    static func fingerprint(_ samples: [InductionSampleRef]) -> String {
        // 只看样本内容，不看先后顺序：同一批样本换个记账顺序仍是同一个样本版本
        samples.map { "\($0.candidate)→\($0.targetSub)" }.sorted().joined(separator: "\u{1F}")
    }

    static func backoff(afterFailures count: Int) -> TimeInterval {
        backoffSchedule[min(max(count - 1, 0), backoffSchedule.count - 1)]
    }

    /// 调用方在样本达到阈值后调用。返回 true 表示这次触发安排了归纳（立刻发出或推迟到回前台）。
    @discardableResult
    func trigger(_ target: Target, samples: [InductionSampleRef]) -> Bool {
        statistics.triggered += 1
        let fingerprint = Self.fingerprint(samples)

        if inFlight.contains(target) {
            // 同一分类已有请求在途：合并。样本变多了就记下来，发完再补一轮
            statistics.mergedInFlight += 1
            if inFlightFingerprint[target] != fingerprint {
                rerunWithFingerprint[target] = fingerprint
                rerunSamples[target] = samples
            }
            return false
        }
        if let attempt = attempts[target], attempt.fingerprint == fingerprint {
            if attempt.resolved {
                statistics.awaitingNewSamples += 1
                return false
            }
            let wait = Self.backoff(afterFailures: attempt.consecutiveFailures)
            if dependencies.now().timeIntervalSince(attempt.lastAt) < wait {
                statistics.suppressedByBackoff += 1
                return false
            }
        }
        // 分类已被改名或删除：没有可以挂规则的目标，不发请求
        guard dependencies.isTargetValid(target) else {
            statistics.discardedStaleTarget += 1
            return false
        }
        guard dependencies.isApplicationActive() else {
            deferred[target] = (fingerprint, samples)
            statistics.deferredToForeground += 1
            // 分类名是用户自建内容：日志里脱敏
            logger.info("归纳推迟到回前台：\(target.targetPrimary, privacy: .private)/\(target.targetSub, privacy: .private)")
            return false
        }
        start(target, fingerprint: fingerprint, samples: samples)
        return true
    }

    func applicationDidBecomeActive() {
        guard !deferred.isEmpty else { return }
        let pending = deferred
        deferred = [:]
        for (target, entry) in pending {
            trigger(target, samples: entry.samples)
        }
    }

    /// 分类被删除 / 改名、切换账号、用户清空学习数据时调用：取消在途请求并忘掉重试记忆
    func cancel(_ target: Target? = nil) {
        let targets = target.map { [$0] } ?? Array(tasks.keys)
        for item in targets {
            tasks[item]?.cancel()
            tasks[item] = nil
            inFlight.remove(item)
            inFlightFingerprint[item] = nil
            rerunWithFingerprint[item] = nil
            rerunSamples[item] = nil
            attempts[item] = nil
            deferred[item] = nil
        }
        if target == nil {
            deferred = [:]
            attempts = [:]
        }
    }

    /// 等所有在途与推迟的归纳结束（测试与 App 退出前收尾用）
    func drain() async {
        while let (id, task) = liveTasks.first {
            _ = await task.value
            liveTasks[id] = nil
        }
        if !deferred.isEmpty && dependencies.isApplicationActive() {
            applicationDidBecomeActive()
            await drain()
        }
    }

    private func start(_ target: Target, fingerprint: String, samples: [InductionSampleRef]) {
        inFlight.insert(target)
        inFlightFingerprint[target] = fingerprint
        deferred[target] = nil
        statistics.started += 1
        let runID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.run(target, fingerprint: fingerprint, samples: samples)
            self.liveTasks[runID] = nil
        }
        tasks[target] = task
        liveTasks[runID] = task
    }

    private func run(_ target: Target, fingerprint: String, samples: [InductionSampleRef]) async {
        defer {
            inFlight.remove(target)
            inFlightFingerprint[target] = nil
            tasks[target] = nil
        }
        do {
            let outcome = try await dependencies.perform(samples, target)
            // 请求期间被取消（分类删除、账号切换）：结果一律作废，不计成功也不记退避
            if Task.isCancelled {
                statistics.cancelled += 1
                return
            }
            switch outcome {
            case .ruleSaved:
                statistics.ruleSaved += 1
            case .noRule:
                statistics.noRule += 1
            }
            attempts[target] = Attempt(fingerprint: fingerprint, lastAt: dependencies.now(), consecutiveFailures: 0, resolved: true)
        } catch is CancellationError {
            // 被取消不算失败：不记退避，下次满足条件照常发
            statistics.cancelled += 1
        } catch {
            statistics.failed += 1
            let previous = attempts[target]?.consecutiveFailures ?? 0
            attempts[target] = Attempt(fingerprint: fingerprint, lastAt: dependencies.now(), consecutiveFailures: previous + 1, resolved: false)
            logger.warning("归纳学习失败（第 \(previous + 1) 次）：\(error.localizedDescription, privacy: .public)")
        }
        // 在途期间来了新样本：按新样本再发一轮
        if let newer = rerunWithFingerprint.removeValue(forKey: target), newer != fingerprint,
           let refreshed = rerunSamples.removeValue(forKey: target), dependencies.isApplicationActive() {
            start(target, fingerprint: newer, samples: refreshed)
        }
    }

    /// 在途期间到达的新样本，供补发那一轮使用
    private var rerunSamples: [Target: [InductionSampleRef]] = [:]
}
