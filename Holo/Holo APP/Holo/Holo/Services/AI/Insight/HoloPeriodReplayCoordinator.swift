//
//  HoloPeriodReplayCoordinator.swift
//  Holo
//
//  周期回放的唯一执行入口。
//  负责原消息续跑、网络中断重试、continued processing 到期收口与冷启动恢复。
//

import Foundation
import Network
import os.log

@MainActor
final class HoloPeriodReplayCoordinator {
    static let shared = HoloPeriodReplayCoordinator()

    private let logger = Logger(subsystem: "com.holo.app", category: "PeriodReplay")
    private let repository = ChatMessageRepository.shared
    private let maxAttempts = 3
    /// 静默云端任务无对应云端任务时，占位消息的最长保留时间（云端轮询上限 15 分钟，留余量）
    private static let silentOrphanTimeout: TimeInterval = 20 * 60
    private let networkMonitor = NWPathMonitor()
    private let networkMonitorQueue = DispatchQueue(label: "com.holo.period-replay.network")

    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var continuedLeases: [UUID: HoloInsightContinuedProcessingLease] = [:]

    private init() {
        networkMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                await CoreDataStack.shared.waitUntilReady()
                self?.resumePendingJobs(
                    reason: "network_restored",
                    onlyState: .waitingForNetwork
                )
            }
        }
        networkMonitor.start(queue: networkMonitorQueue)
        registerCloudHandlers()
        observeInsightGeneration()
    }

    /// 报告生成即进聊天（2026-11-17 东林拍板）：洞察生成成功的同一时刻（本地/
    /// 云端/自动补跑轨道共用此广播）就把报告卡静默落进聊天——此前报告只在
    /// 「深度分析完成刷新报告页」或「用户点开首页胶囊」时才补卡，自动洞察会
    /// 积压在档案里直到下一次深度分析完成被一次性倒出。backfill 自带 triple
    /// 去重：用户主动回放的 streaming 占位消息已占住同周期键，不会重复落卡。
    private func observeInsightGeneration() {
        NotificationCenter.default.addObserver(
            forName: .memoryInsightDidGenerate,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.backfillUnopenedInsightCards()
            }
        }
    }

    /// 云端回放轨道接线（2026-09-01 云端化统一）：进度/终态/回落三个回调由
    /// HoloCloudAnalysisService 轮询驱动；恢复场景（杀 App 后冷启动领取）同样生效。
    private func registerCloudHandlers() {
        let cloud = HoloCloudAnalysisService.shared
        cloud.periodReplayProgressHandler = { [weak self] messageId, title, detail in
            guard let self else { return }
            guard var job = self.repository.periodReplayJob(messageId: messageId) else { return }
            job.state = .generating
            job.updatedAt = Date()
            self.repository.updatePeriodReplayJob(
                messageId,
                job: job,
                content: title.isEmpty ? detail : "\(title)\n\(detail)",
                isStreaming: true
            )
        }
        cloud.periodReplayFinalizer = { [weak self] context, result in
            self?.finalizeCloudReplay(context: context, result: result)
        }
        cloud.periodReplayFallbackHandler = { [weak self] context in
            guard let self else { return }
            if context.isSilent {
                if let typeRaw = context.replayPeriodTypeRaw,
                   let periodType = MemoryInsightPeriodType(rawValue: typeRaw),
                   let startTS = context.replayPeriodStart {
                    HoloInsightAutoAttemptLedger().recordFailure(
                        periodKey: HoloInsightAutoAttemptLedger.periodKey(
                            periodType,
                            start: Date(timeIntervalSince1970: startTS)
                        )
                    )
                }
                // 兼容老版本残留的静默占位消息：顺手清掉
                if let legacyJob = self.repository.periodReplayJob(messageId: context.messageID), legacyJob.isSilent {
                    self.repository.deleteMessage(context.messageID)
                }
                self.logger.error("[silent-cloud-failed] period=\(context.replayPeriodTypeRaw ?? "unknown")")
                return
            }
            guard let job = self.repository.periodReplayJob(messageId: context.messageID) else { return }
            // 静默（自动）任务失败不留失败卡：撤掉占位并计入自动尝试账本
            if job.isSilent {
                self.discardSilentJob(messageId: context.messageID, job: job)
                return
            }
            // 软退役（2026-11-10 东林拍板本地分析退役）：云端生成中断不再回落
            // 本地执行链——诚实失败卡，重试即重新走云端（与深度分析 9-11 口径一致）
            self.markFailed(messageId: context.messageID, job: job, category: "CLOUD_INTERRUPTED")
        }
        cloud.cloudTaskSlotReleasedHandler = { [weak self] in
            // 云端任务位已释放：唤醒因单飞排队的回放（含云端失败回落后排队的那个）
            self?.resumePendingJobs(reason: "cloud_slot_released", onlyState: .waitingForForeground)
        }
    }

    /// 云端回放结果落卡：解析走与本地同一条 MemoryInsightResponseParser；
    /// 解析失败如实落失败卡（云端额度已消耗，不自动重跑本地避免双扣）。
    /// 成功时同步落洞察档案并发 memoryInsightDidGenerate——与本地轨道同一真相源
    /// （此后再次发起同周期回放会命中档案复用；摘要归纳/记忆候选提取同样吃到）。
    /// - Returns: nil 表示本地尚未保存，不能销毁服务端副本。
    func finalizeCloudReplay(
        context: HoloCloudAnalysisService.TaskContext,
        result: HoloCloudAnalysisClient.StatusResponse.CloudResult
    ) -> CloudResultOutcome? {
        let messageId = context.messageID
        let snapshotHash = context.snapshotHash
        let output = result.output ?? ""

        // 真正静默的后台自动回放：没有聊天占位消息，成功后直接落洞察档案并通过广播补落成品卡
        if context.isSilent, repository.periodReplayJob(messageId: messageId) == nil {
            guard let typeRaw = context.replayPeriodTypeRaw,
                  let periodType = MemoryInsightPeriodType(rawValue: typeRaw),
                  let startTS = context.replayPeriodStart,
                  let endTS = context.replayPeriodEnd else {
                logger.error("[silent-cloud-missing-period] message=\(messageId.uuidString)")
                return .discarded
            }
            let start = Date(timeIntervalSince1970: startTS)
            let end = Date(timeIntervalSince1970: endTS)
            let periodKey = HoloInsightAutoAttemptLedger.periodKey(periodType, start: start)
            switch MemoryInsightResponseParser.parseResult(output) {
            case .success(let parsed):
                var processed = MemoryInsightResponseParser.fillModuleHints(parsed)
                if InsightFeatureFlags.rerankEnabled {
                    let profile = InsightPreferenceProfileService.shared.loadProfile()
                    processed = MemoryInsightPayload(
                        title: processed.title,
                        summary: processed.summary,
                        cards: InsightCardReranker.rerank(processed.cards, with: profile),
                        suggestedQuestions: processed.suggestedQuestions,
                        usedMemoryIDs: processed.usedMemoryIDs
                    )
                }
                var silentJob = HoloPeriodReplayJob(periodType: periodType, periodStart: start, periodEnd: end)
                silentJob.isSilent = true
                let archived = persistCloudInsight(
                    job: silentJob,
                    payload: processed,
                    rawResponse: output,
                    snapshotHash: snapshotHash ?? "cloud-silent-\(Int(startTS))"
                )
                if archived {
                    HoloInsightAutoAttemptLedger().reset(periodKey: periodKey)
                    logger.info("[silent-cloud-completed] period=\(periodType.rawValue)")
                }
                return archived ? .persisted : nil
            case .failure(let failure):
                HoloInsightAutoAttemptLedger().recordFailure(periodKey: periodKey)
                logger.error("[silent-cloud-parse-failed] period=\(periodType.rawValue) \(String(describing: failure), privacy: .public)")
                // 解析失败属于终态，应 ack 清理云端，避免下次重启重复拉取同一份坏结果
                return .discarded
            }
        }

        guard var job = repository.periodReplayJob(messageId: messageId) else { return .discarded }
        switch MemoryInsightResponseParser.parseResult(output) {
        case .success(let parsed):
            job.attemptCount += 1
            // 与本地轨道同一条后处理链：moduleHint/patternType 填充 + 偏好重排
            // （落卡与落档案共用同一份处理结果，两条轨道零漂移）
            var processed = MemoryInsightResponseParser.fillModuleHints(parsed)
            if InsightFeatureFlags.rerankEnabled {
                let profile = InsightPreferenceProfileService.shared.loadProfile()
                processed = MemoryInsightPayload(
                    title: processed.title,
                    summary: processed.summary,
                    cards: InsightCardReranker.rerank(processed.cards, with: profile),
                    suggestedQuestions: processed.suggestedQuestions,
                    usedMemoryIDs: processed.usedMemoryIDs
                )
            }
            _ = persistCloudInsight(job: job, payload: processed, rawResponse: output, snapshotHash: snapshotHash)
            let expected = finalizeSuccess(messageId: messageId, job: &job, payload: processed)
            if job.isSilent {
                HoloInsightAutoAttemptLedger().reset(
                    periodKey: HoloInsightAutoAttemptLedger.periodKey(job.periodType, start: job.periodStart)
                )
            }
            logger.info("[cloud-completed] message=\(messageId.uuidString)")
            guard let expected, repository.committedInsightResultJSON(messageId) == expected else { return nil }
            return .persisted
        case .failure(let failure):
            if job.isSilent {
                discardSilentJob(messageId: messageId, job: job)
            } else {
                markFailed(
                    messageId: messageId,
                    job: job,
                    category: "cloud_parse_failure",
                    quotaMessage: nil
                )
            }
            logger.error("[cloud-parse-failed] message=\(messageId.uuidString) \(String(describing: failure), privacy: .public)")
            return .discarded
        }
    }

    /// 云端回放结果写入洞察档案（本地轨道 generateInsight 的等价落库动作）。
    /// snapshotHash 缺失（杀 App 恢复等旧上下文）时降级只落卡不落档案，不阻塞展示。
    @discardableResult
    private func persistCloudInsight(
        job: HoloPeriodReplayJob,
        payload: MemoryInsightPayload,
        rawResponse: String,
        snapshotHash: String?
    ) -> Bool {
        guard let snapshotHash, !snapshotHash.isEmpty else { return false }
        let insightRepo = MemoryInsightRepository()
        guard let insight = try? insightRepo.saveGenerating(
            periodType: job.periodType,
            start: job.periodStart,
            end: job.periodEnd,
            snapshotHash: snapshotHash
        ) else {
            logger.error("[cloud-archive] 云端结果落洞察档案失败 period=\(job.periodType.rawValue)")
            return false
        }
        do {
            try insightRepo.saveReady(
                insight: insight,
                payload: payload,
                rawResponse: rawResponse,
                providerName: "cloud-m2a-replay",
                promptVersion: 0
            )
        } catch {
            logger.error("[cloud-archive] 洞察档案写入 ready 失败：\(error.localizedDescription)")
            return false
        }
        NotificationCenter.default.post(
            name: .memoryInsightDidGenerate,
            object: nil,
            userInfo: [
                "insightID": insight.id.uuidString,
                "periodType": job.periodType.rawValue,
                "periodStart": insight.periodStart,
                "periodEnd": insight.periodEnd,
                "payload": payload,
                // 与本地轨道同一份 cards：旧链路 HoloLongTermMemoryCandidateObserver 据此抽长期记忆候选，
                // 缺它云端生成的洞察会让记忆候选静默丢失
                "cards": MemoryInsightService.cardPayloads(from: payload)
            ]
        )
        return true
    }

    var hasActiveUserReplay: Bool {
        !activeTasks.isEmpty
    }

    /// 自动（用户没点按钮）的云端回放：真正静默执行，不往聊天流插「正在生成」占位气泡、
    /// 也不触发输入栏停止按钮；只有云端生成成功落档案后才静默补落成品卡。失败不留痕迹，只计入自动尝试账本。
    /// - Returns: 是否已发起（已有在途/已有可复用洞察/云端不可用都返回 false）
    @discardableResult
    func startSilently(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date
    ) async -> Bool {
        await CoreDataStack.shared.waitUntilReady()
        guard repository.recoverablePeriodReplayJob(periodType: periodType, start: start, end: end) == nil else {
            logger.info("[silent] 同周期已有在途任务，跳过 period=\(periodType.rawValue)")
            return false
        }
        guard !HoloCloudAnalysisService.shared.hasActiveSilentReplay(
            periodType: periodType, start: start, end: end
        ) else {
            logger.info("[silent] 同周期已有静默云端回放在途，跳过 period=\(periodType.rawValue)")
            return false
        }
        if await reusableInsight(periodType: periodType, start: start, end: end) != nil {
            return false
        }
        guard HoloCloudAnalysisService.shared.canTakeCloudTask(forSilent: true) else { return false }

        let virtualTaskMessageId = UUID()
        logger.info("[silent-started] id=\(virtualTaskMessageId.uuidString) period=\(periodType.rawValue)")
        Task { @MainActor in
            let handled = await HoloCloudAnalysisService.shared.attemptPeriodReplay(
                periodType: periodType,
                start: start,
                end: end,
                sourceMessageID: virtualTaskMessageId,
                isSilent: true
            )
            if !handled, !HoloCloudAnalysisService.shared.hasActiveUserTask {
                HoloInsightAutoAttemptLedger().recordFailure(
                    periodKey: HoloInsightAutoAttemptLedger.periodKey(periodType, start: start)
                )
            }
        }
        return true
    }

    /// 静默任务失败收口：撤掉占位消息，失败次数记入账本（达上限后本周期不再自动尝试）。
    private func discardSilentJob(messageId: UUID, job: HoloPeriodReplayJob) {
        repository.deleteMessage(messageId)
        HoloInsightAutoAttemptLedger().recordFailure(
            periodKey: HoloInsightAutoAttemptLedger.periodKey(job.periodType, start: job.periodStart)
        )
        logger.error("[silent-discarded] message=\(messageId.uuidString) period=\(job.periodType.rawValue)")
    }

    /// 用户主动生成回放。相同周期已有可恢复任务时复用原消息，避免重复生成。
    func start(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date
    ) async {
        await CoreDataStack.shared.waitUntilReady()

        if let existing = repository.recoverablePeriodReplayJob(
            periodType: periodType,
            start: start,
            end: end
        ) {
            // 同周期有自动（静默）云端任务在途：它在云端跑，不进本地执行链，也不重复发起
            if existing.job.isSilent {
                logger.info("[resume] 同周期静默云端任务在途，不重复发起 message=\(existing.messageId.uuidString)")
                return
            }
            logger.info("[resume] 复用同周期任务 message=\(existing.messageId.uuidString)")
            var resumedJob = existing.job
            resumedJob.resumeCount += 1
            resumedJob.updatedAt = Date()
            repository.updatePeriodReplayJob(existing.messageId, job: resumedJob)
            schedule(messageId: existing.messageId, job: resumedJob)
            return
        }

        // 同周期已有内容未变的 ready 洞察时直接展示，不再生成（云端轨道此前绕过
        // 本地轨道的缓存复用，同一期被两次生成、两次扣额度、两份内容并存）。
        // 素材 hash 与档案一致 = 数据没变，旧报告依然成立。
        if let cached = await reusableInsight(periodType: periodType, start: start, end: end) {
            let label = HoloPeriodReplayJob.rangeLabel(start: start, end: end, periodType: periodType)
            logger.info("[cache-hit] 复用同周期 ready 洞察 period=\(periodType.rawValue)")
            presentCachedInsight(cached, userContent: "生成\(label)回放")
            return
        }

        let job = HoloPeriodReplayJob(
            periodType: periodType,
            periodStart: start,
            periodEnd: end
        )
        // 额度预检（先验票再进场）：洞察额度（memoryInsight 池，免费 1 次/周）为 0 时
        // 直接落额度卡片，不进「正在生成回放…」转圈态。余量缺失或过期时放行，
        // 由执行中的额度错误 + markFailed 额度文案兜底。
        if let remaining = HoloEntitlementState.shared.quotas["memoryInsight"]?.remaining,
           remaining <= 0 {
            let quotaMessage = HoloQuotaError.memoryInsightExhaustedMessage(
                isPlusActive: HoloEntitlementState.shared.isPlusActive
            )
            let userMessageId = repository.addMessage(
                role: "user",
                content: "生成\(job.periodLabel)回放",
                messageType: .periodReplay
            )
            let assistantMessageId = repository.addStreamingMessage(
                role: "assistant",
                parentMessageId: userMessageId,
                messageType: .periodReplay,
                extractedDataJSON: nil
            )
            repository.finishStreaming(
                assistantMessageId,
                finalContent: quotaMessage,
                messageType: .quotaExhausted
            )
            logger.info("[quota-preflight] 洞察额度为 0，直接落额度卡片 period=\(periodType.rawValue)")
            return
        }
        let userMessageId = repository.addMessage(
            role: "user",
            content: "生成\(job.periodLabel)回放",
            messageType: .periodReplay
        )
        let assistantMessageId = repository.addStreamingMessage(
            role: "assistant",
            parentMessageId: userMessageId,
            messageType: .periodReplay,
            extractedDataJSON: job.json
        )
        logger.info("[created] 周期回放 message=\(assistantMessageId.uuidString) period=\(periodType.rawValue)")
        // 云端回放轨道（2026-09-01 云端化统一）：flag+隐私 v2+无并发任务时优先上云
        // （锁屏/离开 App 不再中断生成；失败自动回落本地执行链）。
        if HoloCloudAnalysisService.shared.canTakeCloudTask() {
            let cloudMessageId = assistantMessageId
            Task { @MainActor in
                let handled = await HoloCloudAnalysisService.shared.attemptPeriodReplay(
                    periodType: periodType,
                    start: start,
                    end: end,
                    sourceMessageID: cloudMessageId
                )
                if !handled {
                    // 软退役（2026-11-10）：云端未接管（功能关闭/未同意隐私/任务位
                    // 占用）不再回落本地生成——诚实失败卡
                    self.markFailed(messageId: cloudMessageId, job: job, category: "CLOUD_UNAVAILABLE")
                }
            }
            return
        }
        schedule(messageId: assistantMessageId, job: job)
    }

    /// 同周期 ready 洞察是否可直接复用：素材 hash 与档案一致（数据未变）才复用，
    /// 数据变了（补录账单/补打卡等）走正常重新生成。
    private func reusableInsight(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date
    ) async -> MemoryInsight? {
        let insightRepo = MemoryInsightRepository()
        guard let existing = try? insightRepo.fetchInsight(periodType: periodType, start: start, end: end),
              existing.insightStatus == .ready,
              existing.parsedPayload != nil else { return nil }
        let builder = MemoryInsightContextBuilder()
        let (_, snapshotHash) = await builder.build(periodType: periodType, start: start, end: end)
        guard snapshotHash == existing.sourceSnapshotHash else { return nil }
        return existing
    }

    /// 首页胶囊 / 系统通知直达：把已生成的洞察直接落成一张完成的回放卡片。
    /// 不触发生成（generateInsight 都不进）、不受额度预检拦截——额度拦的是新生成，
    /// 不是查看已有结果；因此也不进入重试/息屏接管链路。
    /// - Parameter userContent: 用户侧消息文案；nil 时用默认「查看X回放」。
    func presentCachedInsight(_ insight: MemoryInsight, userContent: String? = nil) {
        guard let payload = insight.parsedPayload else { return }
        let job = HoloPeriodReplayJob(
            periodType: insight.insightPeriodType,
            periodStart: insight.periodStart,
            periodEnd: insight.periodEnd,
            state: .completed
        )
        let userMessageId = repository.addMessage(
            role: "user",
            content: userContent ?? "查看\(job.periodLabel)回放",
            messageType: .periodReplay
        )
        let assistantMessageId = repository.addStreamingMessage(
            role: "assistant",
            parentMessageId: userMessageId,
            messageType: .periodReplay,
            extractedDataJSON: job.json
        )
        let fallbackText = [payload.title, payload.summary]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        repository.finalizeMessage(
            assistantMessageId,
            finalContent: fallbackText,
            intent: nil,
            extractedDataJSON: job.json,
            parsedBatchJSON: nil,
            executionBatchJSON: nil,
            insightResultJSON: Self.encode(payload),
            messageType: .periodReplay
        )
        logger.info("[present-cached] 已生成洞察直接落卡 message=\(assistantMessageId.uuidString) period=\(insight.periodType)")
    }

    /// 报告档案回填：已生成的洞察若从未被点开过（首页胶囊/通知直达），就没有
    /// periodReplay 聊天消息，报告页签因此看不到它——数据概览却计入「AI 报告」。
    /// 静默补一条 assistant 报告消息（不带用户气泡，区别于 presentCachedInsight
    /// 的「用户主动查看」语义），让档案与数据概览同口径；已落过卡的洞察不重复补。
    /// - Returns: 是否发生了回填（调用方可据此刷新档案）
    @discardableResult
    func backfillUnopenedInsightCards() -> Bool {
        let insights = MemoryInsightRepository().fetchViewableInsights()
        guard !insights.isEmpty else { return false }

        let existing = repository.periodReplayCardTriples()
        var didBackfill = false
        for insight in insights {
            guard let payload = insight.parsedPayload else { continue }
            var job = HoloPeriodReplayJob(
                periodType: insight.insightPeriodType,
                periodStart: insight.periodStart,
                periodEnd: insight.periodEnd,
                state: .completed
            )
            // 静默补落只服务于「报告」Tab 档案与数据概览，不进入对话流打扰用户
            job.isSilent = true
            guard let json = job.json else { continue }
            let triple = "\(job.periodType.rawValue)|\(String(job.periodStart.timeIntervalSince1970))|\(String(job.periodEnd.timeIntervalSince1970))"
            guard !existing.contains(triple) else { continue }

            let assistantMessageId = repository.addStreamingMessage(
                role: "assistant",
                parentMessageId: nil,
                messageType: .periodReplay,
                extractedDataJSON: json
            )
            let fallbackText = [payload.title, payload.summary]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            repository.finalizeMessage(
                assistantMessageId,
                finalContent: fallbackText,
                intent: nil,
                extractedDataJSON: json,
                parsedBatchJSON: nil,
                executionBatchJSON: nil,
                insightResultJSON: Self.encode(payload),
                messageType: .periodReplay
            )
            didBackfill = true
            logger.info("[archive-backfill] 未点开的洞察补落报告卡 message=\(assistantMessageId.uuidString) period=\(insight.periodType)")
        }
        return didBackfill
    }

    /// 用户在失败卡片上点击“继续生成”。
    func continueGeneration(messageId: UUID) {
        guard var job = repository.periodReplayJob(messageId: messageId) else { return }
        job.state = .generating
        job.attemptCount = 0
        job.lastErrorCategory = nil
        job.updatedAt = Date()
        repository.updatePeriodReplayJob(
            messageId,
            job: job,
            content: job.statusText,
            isStreaming: true
        )
        schedule(messageId: messageId, job: job)
    }

    /// 冷启动恢复。必须在 Core Data ready 后调用。
    func appDidLaunch() async {
        await CoreDataStack.shared.waitUntilReady()
        // 主线程治理（2026-12-06）：恢复扫描要整表读取周期回放消息并解析 JSON（真机约 220ms），
        // 不是用户当下要看的东西，等手停下来再做
        await HoloInteractionGate.shared.waitUntilIdle()
        resumePendingJobs(reason: "launch")
    }

    /// App 回到前台后继续系统暂停或网络中断的任务。
    func appWillEnterForeground() {
        Task { @MainActor in
            await HoloInteractionGate.shared.waitUntilIdle()
            resumePendingJobs(reason: "foreground")
        }
    }

    /// 孤儿 streaming 清理时必须保留的周期回放消息。
    func recoverableMessageIDs() -> Set<UUID> {
        Set(repository.recoverablePeriodReplayJobs().map(\.messageId))
    }

    private func resumePendingJobs(
        reason: String,
        onlyState: HoloPeriodReplayJobState? = nil
    ) {
        guard activeTasks.isEmpty else { return }
        for record in repository.recoverablePeriodReplayJobs() {
            if let onlyState, record.job.state != onlyState {
                continue
            }
            // 静默（自动）占位消息（老版本升级遗留）：新版静默回放不再创建聊天占位气泡；
            // 只要云端已无对应活跃任务即立刻清掉，绝不让孤儿「正在生成回放」卡在聊天里转圈。
            if record.job.isSilent {
                let hasCloudJob = HoloCloudAnalysisService.shared.isActiveTask(forMessageID: record.messageId)
                if !hasCloudJob {
                    discardSilentJob(messageId: record.messageId, job: record.job)
                }
                continue
            }
            var resumedJob = record.job
            resumedJob.resumeCount += 1
            resumedJob.updatedAt = Date()
            repository.updatePeriodReplayJob(record.messageId, job: resumedJob)
            logger.info("[resume] reason=\(reason) message=\(record.messageId.uuidString) state=\(resumedJob.state.rawValue)")
            schedule(messageId: record.messageId, job: resumedJob)
            // MemoryInsightService 是单通道；其余任务保留在消息中，前一个结束后再恢复。
            break
        }
    }

    private func schedule(messageId: UUID, job: HoloPeriodReplayJob) {
        guard activeTasks[messageId] == nil else {
            logger.debug("[dedupe] 已有执行任务 message=\(messageId.uuidString)")
            return
        }
        // 云端用户主动任务在途占用「单飞」（后台静默回放可让位，不阻塞用户主动请求）
        guard activeTasks.isEmpty, !HoloCloudAnalysisService.shared.hasActiveUserTask else {
            var queuedJob = job
            queuedJob.state = .waitingForForeground
            queuedJob.updatedAt = Date()
            repository.updatePeriodReplayJob(
                messageId,
                job: queuedJob,
                content: "前一份回放正在生成，这份已排队",
                isStreaming: true
            )
            logger.info("[queued] 等待上一份周期回放 message=\(messageId.uuidString)")
            return
        }

        HoloReplayDigestService.shared.beginUserReplay(messageId: messageId)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.execute(messageId: messageId, initialJob: job)
        }
        activeTasks[messageId] = task
    }

    private func execute(messageId: UUID, initialJob: HoloPeriodReplayJob) async {
        var job = repository.periodReplayJob(messageId: messageId) ?? initialJob
        var attemptsThisExecution = 0
        var completedSuccessfully = false
        let executionStartedAt = Date()

        acquireContinuedLease(messageId: messageId)
        defer {
            activeTasks[messageId] = nil
            let finalState = repository.periodReplayJob(messageId: messageId)?.state
            let waitingForExternalResume =
                finalState == .waitingForForeground || finalState == .waitingForNetwork
            if !waitingForExternalResume {
                resumePendingJobs(reason: "previous_completed")
            }
            HoloReplayDigestService.shared.endUserReplay(
                messageId: messageId,
                resumeQueuedDigest: !waitingForExternalResume
            )
            let finalJob = repository.periodReplayJob(messageId: messageId) ?? job
            let durationMilliseconds = Int(Date().timeIntervalSince(executionStartedAt) * 1_000)
            logger.info(
                "[summary] message=\(messageId.uuidString) state=\(finalJob.state.rawValue) durationMs=\(durationMilliseconds) attempts=\(finalJob.attemptCount) networkInterruptions=\(finalJob.networkInterruptionCount) resumes=\(finalJob.resumeCount) expirations=\(finalJob.backgroundExpirationCount)"
            )
        }

        while attemptsThisExecution < maxAttempts {
            if Task.isCancelled { break }

            // 自动洞察若已先开始，不抢写同一服务；用户任务保留在原消息中等待。
            if MemoryInsightService.shared.isGenerating {
                repository.updatePeriodReplayJob(
                    messageId,
                    job: job,
                    content: "正在完成上一项洞察，随后继续回放…",
                    isStreaming: true
                )
                do {
                    try await Task.sleep(for: .seconds(2))
                    continue
                } catch {
                    handleCancellation(messageId: messageId, job: &job)
                    break
                }
            }

            job.state = .generating
            job.attemptCount += 1
            attemptsThisExecution += 1
            job.updatedAt = Date()
            repository.updatePeriodReplayJob(
                messageId,
                job: job,
                content: job.attemptCount == 1
                    ? "正在生成\(job.periodLabel)回放…"
                    : "正在继续整理\(job.periodLabel)回放…",
                isStreaming: true
            )
            logger.info("[attempt] message=\(messageId.uuidString) count=\(job.attemptCount)")

            do {
                let insight = try await MemoryInsightService.shared.generateInsight(
                    periodType: job.periodType,
                    start: job.periodStart,
                    end: job.periodEnd,
                    forceRefresh: job.attemptCount > 1
                )
                try Task.checkCancellation()
                guard let payload = insight.parsedPayload else {
                    throw MemoryInsightParseFailure.invalidSchema
                }
                finalizeSuccess(messageId: messageId, job: &job, payload: payload)
                completedSuccessfully = true
                break
            } catch is CancellationError {
                handleCancellation(messageId: messageId, job: &job)
                break
            } catch {
                if Task.isCancelled {
                    handleCancellation(messageId: messageId, job: &job)
                    break
                }

                let category = errorCategory(error)
                let quotaMessage = (error as? HoloQuotaError)?.userMessage
                if isNetworkError(error) {
                    job.networkInterruptionCount += 1
                }
                job.lastErrorCategory = category
                job.updatedAt = Date()
                logger.error(
                    "[failure] message=\(messageId.uuidString) attempt=\(job.attemptCount) category=\(category) detail=\(error.localizedDescription)"
                )

                guard isRecoverable(error) else {
                    markFailed(messageId: messageId, job: job, category: category, quotaMessage: quotaMessage)
                    break
                }

                if attemptsThisExecution >= maxAttempts {
                    if isNetworkError(error) {
                        job.state = .waitingForNetwork
                        repository.updatePeriodReplayJob(
                            messageId,
                            job: job,
                            content: "网络仍未恢复，连接恢复后会自动继续",
                            isStreaming: true
                        )
                    } else {
                        markFailed(messageId: messageId, job: job, category: category, quotaMessage: quotaMessage)
                    }
                    break
                }

                job.state = isNetworkError(error) ? .waitingForNetwork : .generating
                let waitingText = isNetworkError(error)
                    ? "网络连接中断，正在重新连接…"
                    : "生成结果不完整，正在重新整理…"
                repository.updatePeriodReplayJob(
                    messageId,
                    job: job,
                    content: waitingText,
                    isStreaming: true
                )

                do {
                    let delaySeconds = UInt64(min(job.attemptCount, 2))
                    try await Task.sleep(for: .seconds(delaySeconds))
                } catch {
                    handleCancellation(messageId: messageId, job: &job)
                    break
                }
            }
        }

        await finishContinuedLease(
            messageId: messageId,
            success: completedSuccessfully
        )
    }

    @discardableResult
    func finalizeSuccess(
        messageId: UUID,
        job: inout HoloPeriodReplayJob,
        payload: MemoryInsightPayload
    ) -> String? {
        job.state = .completed
        job.lastErrorCategory = nil
        job.updatedAt = Date()
        let fallbackText = [payload.title, payload.summary]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let payloadJSON = Self.encode(payload)

        repository.finalizeMessage(
            messageId,
            finalContent: fallbackText,
            intent: nil,
            extractedDataJSON: job.json,
            parsedBatchJSON: nil,
            executionBatchJSON: nil,
            insightResultJSON: payloadJSON,
            messageType: .periodReplay
        )
        let completedAttemptCount = job.attemptCount
        logger.info("[completed] message=\(messageId.uuidString) attempts=\(completedAttemptCount)")
        return payloadJSON
    }

    /// 额度终态的错误分类标记（errorCategory 专用），markFailed 据此切换文案。
    private static let quotaExhaustedCategory = "QUOTA_EXHAUSTED"

    private func markFailed(
        messageId: UUID,
        job originalJob: HoloPeriodReplayJob,
        category: String,
        quotaMessage: String? = nil
    ) {
        var job = originalJob
        job.state = .failed
        job.lastErrorCategory = category
        job.updatedAt = Date()
        // 额度耗尽是档位限制：如实告知，不引导「点继续生成」（重置前必再失败）。
        let content: String
        if category == Self.quotaExhaustedCategory, let quotaMessage {
            content = quotaMessage
        } else {
            content = "这次\(job.periodLabel)回放没有生成完整，点“继续生成”即可接着处理。"
        }
        repository.updatePeriodReplayJob(
            messageId,
            job: job,
            content: content,
            isStreaming: false
        )
        logger.error("[terminal] message=\(messageId.uuidString) category=\(category)")
        // 记忆长廊在等这份回放（用户点了生成并留在页面）：告知失败，别让转圈挂着
        NotificationCenter.default.post(
            name: .periodReplayDidFail,
            object: nil,
            userInfo: [
                "periodType": job.periodType.rawValue,
                "periodStart": job.periodStart,
                "category": category,
                "message": content
            ]
        )
    }

    private func handleCancellation(
        messageId: UUID,
        job: inout HoloPeriodReplayJob
    ) {
        // expiration 回调已先写 waitingForForeground；普通任务取消也统一落为可恢复状态。
        if let persisted = repository.periodReplayJob(messageId: messageId),
           persisted.state == .waitingForForeground {
            job = persisted
            return
        }
        job.state = .waitingForForeground
        job.lastErrorCategory = "EXECUTION_CANCELLED"
        job.updatedAt = Date()
        repository.updatePeriodReplayJob(
            messageId,
            job: job,
            content: job.statusText,
            isStreaming: true
        )
    }

    private func acquireContinuedLease(messageId: UUID) {
        #if canImport(UIKit)
        guard #available(iOS 26.0, *),
              HoloAIFeatureFlags.aiDataProcessingConsentGranted else { return }

        let lease = HoloInsightContinuedProcessingLease(
            requestID: messageId.uuidString,
            client: HoloSystemContinuedProcessingClient()
        ) { [weak self] in
            self?.continuedLeaseDidExpire(messageId: messageId)
        }
        if lease.acquire() {
            continuedLeases[messageId] = lease
            logger.info("[continued] 已接管息屏执行 message=\(messageId.uuidString)")
        } else {
            logger.info("[continued] 系统未接纳，保持当前执行 message=\(messageId.uuidString)")
        }
        #else
        // macOS 无 BGContinuedProcessing，息屏接管不适用
        #endif
    }

    private func continuedLeaseDidExpire(messageId: UUID) {
        guard var job = repository.periodReplayJob(messageId: messageId),
              job.state.isRecoverable else { return }
        job.state = .waitingForForeground
        job.backgroundExpirationCount += 1
        job.lastErrorCategory = "BACKGROUND_TIME_EXPIRED"
        job.updatedAt = Date()
        repository.updatePeriodReplayJob(
            messageId,
            job: job,
            content: job.statusText,
            isStreaming: true
        )
        continuedLeases[messageId] = nil
        activeTasks[messageId]?.cancel()
        logger.warning("[continued] 系统时间到期，已保存待恢复状态 message=\(messageId.uuidString)")
    }

    private func finishContinuedLease(messageId: UUID, success: Bool) async {
        guard let lease = continuedLeases.removeValue(forKey: messageId) else { return }
        await lease.finish(success: success)
    }

    private func isNetworkError(_ error: Error) -> Bool {
        if let apiError = error as? APIError {
            switch apiError {
            case .networkUnavailable, .timeout:
                return true
            default:
                return false
            }
        }
        if let insightError = error as? MemoryInsightError,
           case .generationTimeout = insightError {
            return true
        }
        return error is URLError
    }

    private func isRecoverable(_ error: Error) -> Bool {
        if isNetworkError(error) || error is MemoryInsightParseFailure {
            return true
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .backendError(_, let code, _, _):
                return [
                    "EMPTY_MODEL_RESPONSE",
                    "TRUNCATED_MODEL_RESPONSE",
                    "INVALID_INSIGHT_JSON",
                    "UPSTREAM_SSE_INVALID_FRAME",
                    "UPSTREAM_SSE_INCOMPLETE"
                ].contains(code ?? "") || apiError.isRetryable
            default:
                return apiError.isRetryable
            }
        }
        if let insightError = error as? MemoryInsightError {
            switch insightError {
            case .generationInProgress, .generationTimeout, .parsingFailed:
                return true
            default:
                return false
            }
        }
        return false
    }

    private func errorCategory(_ error: Error) -> String {
        if error is HoloQuotaError {
            return Self.quotaExhaustedCategory
        }
        if let apiError = error as? APIError {
            return apiError.diagnosticCategory
        }
        if let failure = error as? MemoryInsightParseFailure {
            switch failure {
            case .emptyResponse: return "EMPTY_RESPONSE"
            case .invalidJSON: return "INVALID_JSON"
            case .invalidSchema: return "INVALID_SCHEMA"
            }
        }
        if let insightError = error as? MemoryInsightError {
            switch insightError {
            case .aiNotConfigured: return "AI_NOT_CONFIGURED"
            case .generationInProgress: return "GENERATION_IN_PROGRESS"
            case .generationTimeout: return "GENERATION_TIMEOUT"
            case .parsingFailed: return "PARSING_FAILED"
            case .contextBuildFailed: return "CONTEXT_BUILD_FAILED"
            case .aiDataProcessingConsentRequired: return "CONSENT_REQUIRED"
            }
        }
        return String(describing: type(of: error))
    }

    private static func encode(_ payload: MemoryInsightPayload) -> String? {
        guard let data = try? JSONEncoder().encode(payload) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension Notification.Name {
    /// 周期回放终态失败（非静默任务）。userInfo: periodType / periodStart / category / message
    static let periodReplayDidFail = Notification.Name("periodReplayDidFail")
}
