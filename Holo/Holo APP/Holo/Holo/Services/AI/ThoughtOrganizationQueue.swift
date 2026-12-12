//
//  ThoughtOrganizationQueue.swift
//  Holo
//
//  想法 AI 整理串行队列
//  最多 1 个并发请求，支持重试、超时恢复、前后台切换、批量进度、配额耗尽暂停、断网挂起
//

import Foundation
import Combine
import Network
import os.log

@MainActor
final class ThoughtOrganizationQueue: ObservableObject {

    // MARK: - Singleton

    static let shared = ThoughtOrganizationQueue(service: ThoughtOrganizationService())

    // MARK: - Properties

    private let logger = Logger(subsystem: "com.holo.app", category: "ThoughtOrgQueue")
    let service: ThoughtOrganizationService

    /// 状态写入口（默认主上下文；测试注入内存仓储）
    private let repository: ThoughtRepository
    /// 单条整理执行口（默认转发 service；测试注入桩观察调用）。
    /// @MainActor：真实与桩实现都写 viewContext，必须在主线程执行。
    private let organize: @MainActor (UUID) async throws -> Void

    /// 内存中的待处理队列（thoughtId + 重试次数）
    private var pendingItems: [QueueItem] = []
    /// 当前是否正在处理
    private var isProcessing = false
    /// 当前处理的 item
    private var currentItem: QueueItem?

    /// 最大重试次数（测试可缩短）。
    /// V2 方案 §6.3：自动网络重试每个正文版本最多额外 1 次（APIClient 层另有瞬时错误重试），
    /// 30 秒起退避；更持久的失败交给前后台恢复沿与启动 rebuild。
    private let maxRetryCount: Int
    /// 重试间隔（秒）：V2 方案 §6.3 改为 30s 单档（此前 5/30/120×3 是 V1 口径）
    private let retryIntervals: [TimeInterval]
    /// 条目间隔（秒）：4s = 15/分钟，留 25% 余量避开后端 20/分钟限额
    private let itemInterval: TimeInterval

    // MARK: - 网络状态（断网挂起 / 恢复续做）

    /// 当前断网：processNext 短路不发起请求，条目留在队列；
    /// 网络恢复沿自动重拾 pending 续做。App 重启后由启动 rebuild 兜底。
    @Published private(set) var isOffline: Bool = false
    private let networkMonitor = NWPathMonitor()
    private let networkMonitorQueue = DispatchQueue(label: "com.holo.app.thought-org.network")
    private var isObservingNetwork = false

    // MARK: - 批量进度（供 UI 观察）

    /// 批量模式总量（enqueueBatch 时设置，非批量为 nil）
    @Published private(set) var batchTotal: Int?
    /// 批量模式已完成数（成功 + 跳过 + 终态 failed；重试中不计）
    @Published private(set) var batchCompleted: Int = 0
    /// 当日配额耗尽标记：撞 rateLimited 后置 true，processNext 短路不再取下一条
    /// 记录触发日期，跨天自动复位（App 常驻不重启也能在次日续做，兑现「明天自动续做」承诺）
    @Published private(set) var dailyLimitHit: Bool = false
    private var dailyLimitHitAt: Date?

    // MARK: - Init

    init(
        service: ThoughtOrganizationService,
        repository: ThoughtRepository? = nil,
        retryIntervals: [TimeInterval] = [30],
        maxRetryCount: Int = 1,
        itemInterval: TimeInterval = 4,
        organize: (@MainActor (UUID) async throws -> Void)? = nil
    ) {
        self.service = service
        self.repository = repository ?? ThoughtRepository()
        self.retryIntervals = retryIntervals
        self.maxRetryCount = maxRetryCount
        self.itemInterval = itemInterval
        self.organize = organize ?? { try await service.organizeThought(thoughtId: $0) }
    }

    // MARK: - Queue Operations

    /// 将单条想法加入队列（增量整理用，保存想法时触发）
    /// - Parameter thoughtId: 想法 UUID
    func enqueue(thoughtId: UUID) {
        guard ThoughtAIClassificationPolicy.isEnabled() else {
            logger.info("自动分类已关闭，跳过新想法入队：\(thoughtId)")
            return
        }
        // 批量进行中时，新想法也计入批量总量（保证进度准确）；
        // 先去重再递增，重复入队不计入，否则进度虚增导致批量 banner 永不消失
        guard appendIfNotQueued(thoughtId) else { return }
        if let total = batchTotal {
            self.batchTotal = total + 1
        }
        processNext()
    }

    /// 批量入队（「自动整理」入口用）
    /// 设置批量进度追踪，串行处理全部
    /// - Parameter thoughtIds: 待整理想法 ID 列表
    func enqueueBatch(thoughtIds: [UUID]) {
        guard !thoughtIds.isEmpty else { return }

        // 用户主动触发，重置配额暂停标记
        self.dailyLimitHit = false
        self.dailyLimitHitAt = nil

        let isFreshBatch = batchTotal == nil || (pendingItems.isEmpty && currentItem == nil && !isProcessing)
        if isFreshBatch {
            self.batchTotal = thoughtIds.count
            self.batchCompleted = 0
        } else {
            self.batchTotal = (batchTotal ?? 0) + thoughtIds.count
        }

        for thoughtId in thoughtIds {
            appendIfNotQueued(thoughtId)
        }
        logger.info("批量入队：\(thoughtIds.count) 条，总量：\(self.batchTotal ?? 0)")

        processNext()
    }

    /// 用户主动重新整理单条想法（FR-05′）
    /// 与 enqueueBatch 不同：不受自动整理开关限制，但**不**重置 dailyLimitHit——
    /// 若当日配额已耗尽，静默接受本次入队但 processNext 短路，避免连点重试反复解锁撞 429
    /// - Parameter thoughtId: 想法 UUID
    func enqueueManual(thoughtId: UUID) {
        guard appendIfNotQueued(thoughtId) else { return }
        logger.info("手动重新整理入队：\(thoughtId)")
        processNext()
    }

    /// 去重追加（enqueue/enqueueBatch 共用）
    @discardableResult
    private func appendIfNotQueued(_ thoughtId: UUID) -> Bool {
        let alreadyQueued = pendingItems.contains { $0.thoughtId == thoughtId }
        let isCurrent = currentItem?.thoughtId == thoughtId
        guard !alreadyQueued && !isCurrent else { return false }

        pendingItems.append(QueueItem(thoughtId: thoughtId, retryCount: 0))
        return true
    }

    /// App 启动时重建队列（从 Core Data 恢复 pending 想法）
    /// - Parameter coldStart: 冷启动（HoloApp 启动链）传 true：processing 一律恢复，新进程无存活请求
    func rebuildFromDatabase(coldStart: Bool = false) {
        // 先恢复 processing 超时
        repository.recoverStaleProcessingThoughts(coldStart: coldStart)

        // 自动分类关闭时不重拾后台 pending（避免关了自动整理还在自动跑）；
        // 但内存队列里用户手动入队、断网挂起的条目必须继续消费——否则网络恢复沿
        // 手动整理会永远停在挂起态（2026-10-07 收口修复：V3 收口后 V2 策略恒关，
        // 原 guard 提前 return 连 processNext 一起跳过，冻结了手动队列）。
        if ThoughtAIClassificationPolicy.isEnabled() {
            do {
                let pendingIds = try repository.fetchPendingThoughtIds()
                for id in pendingIds {
                    let alreadyQueued = pendingItems.contains { $0.thoughtId == id }
                    if !alreadyQueued {
                        pendingItems.append(QueueItem(thoughtId: id, retryCount: 0))
                    }
                }
                if !pendingIds.isEmpty {
                    logger.info("重建队列：\(pendingIds.count) 条 pending 想法")
                }
            } catch {
                logger.error("重建队列失败：\(error.localizedDescription)")
            }
        } else {
            logger.info("自动分类已关闭，跳过 pending 队列恢复（内存队列照常消费）")
        }

        processNext()
    }

    // MARK: - 网络挂起 / 恢复

    /// 启动网络监听（App 启动时调用一次，幂等）
    func startObservingNetwork() {
        guard !isObservingNetwork else { return }
        isObservingNetwork = true
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.handleNetworkPathChange(satisfied: satisfied)
            }
        }
        networkMonitor.start(queue: networkMonitorQueue)
    }

    /// 网络状态沿处理：断网挂起队列；断→通沿重拾 pending 续做。
    /// internal 供单测直接驱动（不依赖真实 NWPathMonitor 时序）。
    func handleNetworkPathChange(satisfied: Bool) {
        let wasOffline = isOffline
        isOffline = !satisfied

        if satisfied && wasOffline {
            logger.info("网络恢复，重拾 pending 想法续做")
            rebuildFromDatabase()
        }
    }

    /// App 回前台：网络监听回调可能滞后于前台切换，直接读 currentPath 修正并续做。
    /// 覆盖「飞行落地后杀 App 重开」「后台驻留时断网回退」两种时序。
    func appWillEnterForeground() {
        startObservingNetwork()
        guard networkMonitor.currentPath.status == .satisfied else { return }
        rebuildFromDatabase()
    }

    // MARK: - Processing

    /// 处理队列中的下一个 item
    private func processNext() {
        guard !isProcessing else { return }

        // 配额耗尽暂停：不再取下一条。跨天后自动解锁（配额按日重置），
        // 兑现列表 banner「剩余条目明天自动续做」的承诺——不再只依赖 App 重启。
        resetDailyLimitIfNewDay()
        guard !dailyLimitHit else { return }

        // 断网挂起：不发起注定失败的请求，条目留在队列等网络恢复沿续做
        guard !isOffline else { return }

        // 谷时段门控（2026-10-09 降本）：高峰期不消费队列，条目留 pending 跨天续做，
        // 谷窗的下一次触发（回前台/启动 rebuild/失败重试自唤）沿既有链路恢复。
        guard HoloAIWindowPolicy.isValleyWindow() else { return }

        guard let item = pendingItems.first else {
            // 队列清空：批量模式若已完成全部，进度会在 onItemDone 里清空
            return
        }

        pendingItems.removeFirst()
        currentItem = item
        isProcessing = true

        let thoughtId = item.thoughtId
        let retryCount = item.retryCount
        let maxRetries = maxRetryCount
        let intervals = retryIntervals
        let interval = itemInterval

        logger.info("开始处理：\(thoughtId)，重试次数：\(retryCount)")

        Task { [weak self] in
            guard let self = self else { return }

            do {
                try await self.organize(thoughtId)
                self.logger.info("处理成功：\(thoughtId)")
                self.onItemDone(isTerminal: true)
            } catch let error as APIError {
                if case .rateLimited = error {
                    // 配额耗尽：当前条回退 pending（次日 rebuild 续做），当日整体暂停
                    self.logger.warning("配额耗尽，\(thoughtId) 回退 pending，当日暂停")
                    self.handleRateLimited(thoughtId: thoughtId)
                    self.onItemDone(isTerminal: false)
                } else {
                    // 其他 API 错误（网络/超时/serverError），可重试
                    self.handleFailure(
                        thoughtId: thoughtId, error: error,
                        retryCount: retryCount, maxRetries: maxRetries, intervals: intervals
                    )
                }
            } catch {
                // 其他错误，可重试
                self.handleFailure(
                    thoughtId: thoughtId, error: error,
                    retryCount: retryCount, maxRetries: maxRetries, intervals: intervals
                )
            }

            self.currentItem = nil
            self.isProcessing = false

            // 继续处理下一个（间隔节流，避开后端分钟限额）
            if !self.pendingItems.isEmpty && !self.dailyLimitHit {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                self.processNext()
            }
            // V2（2026-09-05 方案 §8.3）：队列清空不再自动触发旧共现归并建议——
            // 旧 ThoughtTagConvergenceJob 自动入口退出主链路，浏览入口由自动合集承担。
        }
    }

    // MARK: - 配额耗尽处理

    /// 配额耗尽：当前条回退 pending（状态已是 pending，此处幂等确认），整体暂停
    private func handleRateLimited(thoughtId: UUID) {
        rollbackToPending(thoughtId: thoughtId, reason: "配额耗尽")
        self.dailyLimitHit = true
        self.dailyLimitHitAt = Date()
    }

    /// 跨天复位配额暂停：配额按日重置，触发日与今天不同日即解锁
    private func resetDailyLimitIfNewDay() {
        guard let hitAt = dailyLimitHitAt,
              !Calendar.current.isDate(hitAt, inSameDayAs: Date()) else { return }
        logger.info("配额暂停已跨天，自动复位续做")
        dailyLimitHit = false
        dailyLimitHitAt = nil
    }

    // MARK: - 失败重试处理

    /// 处理失败：重试、断网挂起或标记 failed
    private func handleFailure(
        thoughtId: UUID,
        error: Error,
        retryCount: Int,
        maxRetries: Int,
        intervals: [TimeInterval]
    ) {
        // 断网已确认：重试必然失败，直接回退 pending 等网络恢复沿（不空转重试）
        if isOffline {
            rollbackToPending(thoughtId: thoughtId, reason: "断网")
            return
        }

        let nextRetry = retryCount + 1

        if nextRetry <= maxRetries {
            // 重试：放回队列头部，带延迟
            let interval = intervals[min(retryCount, intervals.count - 1)]
            logger.info("重试 \(nextRetry)/\(maxRetries)：\(thoughtId)，等待 \(interval)s，错误：\(error.localizedDescription)")

            let retryItem = QueueItem(thoughtId: thoughtId, retryCount: nextRetry)

            Task { [weak self] in
                guard let self = self else { return }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                self.pendingItems.insert(retryItem, at: 0)
                self.processNext()
            }
        } else if let apiError = error as? APIError, apiError.isConnectivityLoss {
            // 连接层失败重试耗尽（飞行模式/长时间弱网）：回退 pending，
            // 网络恢复沿或下次启动 rebuild 自动续做——内容本身没问题，不该进失败终态
            rollbackToPending(thoughtId: thoughtId, reason: "网络不可用（重试耗尽）")
        } else {
            logger.warning("超过最大重试次数，标记 failed：\(thoughtId)")
            // Service 透传错误不再标 failed，由 Queue 在重试耗尽时标记终态
            do {
                try repository.updateOrganizedStatus(thoughtId: thoughtId, status: "failed")
            } catch {
                logger.error("标记 failed 失败：\(thoughtId) \(error.localizedDescription)")
            }
            onItemDone(isTerminal: true)
        }
    }

    /// 回退 pending：非终态，等网络恢复沿 / 次日配额重置 / 下次启动 rebuild 续做
    private func rollbackToPending(thoughtId: UUID, reason: String) {
        do {
            try repository.updateOrganizedStatus(thoughtId: thoughtId, status: "pending")
            logger.info("回退 pending（\(reason)）：\(thoughtId)")
        } catch {
            logger.error("回退 pending 失败（\(reason)）：\(thoughtId) \(error.localizedDescription)")
        }
    }

    // MARK: - 进度更新

    /// 单条处理结束更新批量进度
    /// - Parameter isTerminal: 是否终态（成功/跳过/终态failed）；重试中传 false 不计数
    private func onItemDone(isTerminal: Bool) {
        guard isTerminal, batchTotal != nil else { return }
        self.batchCompleted += 1

        // 批量全部完成：清空进度（banner 随 batchTotal==nil 消失，列表已刷新显示新标签）
        if batchCompleted >= (batchTotal ?? 0) {
            logger.info("批量整理全部完成：\(self.batchCompleted) 条")
            self.batchTotal = nil
            self.batchCompleted = 0
        }
    }

    // MARK: - Queue State

    /// 当前队列长度
    var count: Int {
        pendingItems.count + (isProcessing ? 1 : 0)
    }

    /// 队列是否为空
    var isEmpty: Bool {
        pendingItems.isEmpty && !isProcessing
    }

    /// 是否正在批量整理（UI 据此显示批量进度 banner）
    var isBatchOrganizing: Bool {
        batchTotal != nil && !isEmpty
    }
}

// MARK: - Queue Item

/// 队列条目
private struct QueueItem {
    let thoughtId: UUID
    let retryCount: Int
}
