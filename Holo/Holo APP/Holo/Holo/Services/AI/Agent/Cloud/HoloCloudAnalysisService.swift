//
//  HoloCloudAnalysisService.swift
//  Holo
//
//  云端异步分析（二期 M2b）——设备侧编排：快照聚合 → 建任务 → 上传 →
//  轮询领取 → 结果落消息。云端独占语义（2026-09-11 拍板）：深度分析
//  不再回落本地——云端失败/超时/不可用一律落诚实失败卡，由用户决定重试。
//  - 锁屏/离开 App：轮询随进程挂起暂停，云端继续执行；回前台恢复轮询
//    （HoloApp scenePhase 钩子调 resumePolling）。结果云端密文等 7 天。
//  - 隐私文案：首次云端分析需用户确认（ChatView sheet），确认后不再打扰；
//    分析期间状态卡持续展示「加密上传·仅本次·结束即删」口径。
//

import Foundation
import os.log

/// 云端轨道尝试结果（云端独占语义）：失败不回落本地，成功与失败都由云端轨道终局落卡。
nonisolated enum HoloCloudAttemptOutcome: Equatable, Sendable {
    /// 已终局：成功落分析卡，或失败落诚实失败卡
    case handled
    /// 用户点了停止
    case userCancelled
    /// 云端不可用：调用方落不可用说明卡
    case unavailable(HoloCloudUnavailableReason)
}

nonisolated enum HoloCloudUnavailableReason: Equatable, Sendable {
    /// 功能开关关闭（调试覆盖项，默认开启）
    case featureDisabled
    /// 未完成 v2 隐私确认
    case needsConsent
    /// 已有云端任务在途（单任务位）
    case busy
}

@MainActor
final class HoloCloudAnalysisService {

    static let shared = HoloCloudAnalysisService()

    private let logger = Logger(subsystem: "com.holo.app", category: "CloudAnalysis")
    private let client: any HoloCloudAnalysisTaskAPI
    private let repository: ChatMessageRepository
    private let defaults: UserDefaults
    /// 可注入时钟：测试用来模拟「锁屏挂起后墙钟已越过本轮等待上限」
    private let now: () -> Date
    private let pollInterval: TimeInterval
    private let pollTimeout: TimeInterval

    /// 云端任务上下文：消息、问题、任务类型（deep_analysis=多轮分析 /
    /// period_replay=周期回放单轮生成）。轮询终态按类型分流落卡。
    /// snapshotHash：回放素材指纹，period_replay 专用——云端结果落洞察档案时
    /// 作为 sourceSnapshotHash（后续复用判断「数据是否变化」的依据）。
    struct TaskContext {
        let messageID: UUID
        let question: String
        let taskType: String
        var snapshotHash: String? = nil
        /// 显式场景 rawValue（P1 冻结任务；恢复轮询期仅用于展示，
        /// 范围已随快照在服务端冻结，恢复不需要重传）
        var scenarioID: String? = nil
        /// 目标回顾范围（§6.4）：随任务登记持久化，冷启动恢复后 finalize 仍能把
        /// 报告归到正确目标（服务端回显缺失时的本地兜底）
        var goalScope: HoloAgentGoalScope? = nil
        /// 后台自动周期回放（真正静默，不创建聊天占位气泡，可被用户主动任务抢占让位）
        var isSilent: Bool = false
        var replayPeriodTypeRaw: String? = nil
        var replayPeriodStart: TimeInterval? = nil
        var replayPeriodEnd: TimeInterval? = nil
        /// Agent 步骤外显实时轨迹（2026-12-12 方案 A）：随任务持久化，杀 App 冷启动恢复不丢失数据清单与计时
        var executionTrace: HoloAgentExecutionTrace? = nil
        /// 已处理完的结果只需补回执，重启后不再领正文或重复落卡。
        var pendingAck: CloudResultOutcome? = nil
    }

    /// 进行中的云端任务。回前台恢复轮询用；同步持久化（杀 App 后冷启动恢复领取
    /// ——云端结果等 7 天，但没有恢复入口就等于丢失）。
    private var activeTasks: [String: TaskContext] = [:] {
        didSet { persistActiveTasks() }
    }
    /// 每个任务最多一路查询（提交后、回前台、冷启动、点通知共用 startPollingIfNeeded）。
    /// token 防止旧查询收尾时误清新查询的登记。
    private struct PollingEntry {
        let token: UUID
        let task: Task<Void, Never>
    }
    private var pollingTasks: [String: PollingEntry] = [:]
    /// 用户明确停止、但 DELETE 尚未送达的任务（离线点停止）：持久化，网络/前台恢复时补发
    private var pendingCancelTaskIDs: Set<String> = [] {
        didSet { defaults.set(Array(pendingCancelTaskIDs).sorted(), forKey: Self.pendingCancelDefaultsKey) }
    }

    /// 周期回放任务的进度/终态回调（HoloPeriodReplayCoordinator 启动时注册）：
    /// 云端轮询的进度文案与结果落卡由回放侧接管（job 状态机制与深度分析的消息
    /// 进度机制不同；恢复场景据此重建处理路径）。
    var periodReplayProgressHandler: ((UUID, _ title: String, _ detail: String) -> Void)?
    /// 云端回放落库或明确丢弃才签收；nil 表示未确认写盘，保留副本待重领。
    var periodReplayFinalizer: ((_ context: TaskContext, _ result: HoloCloudAnalysisClient.StatusResponse.CloudResult) -> CloudResultOutcome?)?
    /// 云端回放失败/超时收口入口（Coordinator 负责更新用户消息为失败卡或静默记入自动尝试账本）
    var periodReplayFallbackHandler: ((_ context: TaskContext) -> Void)?
    /// 云端任务位释放（poll 结束、任务位清空）后触发：Coordinator 唤醒因
    /// 单飞排队等待的回放——云端终态不走本地 execute 的 defer 唤醒链，必须补这一枪。
    var cloudTaskSlotReleasedHandler: (() -> Void)?

    /// 隐私同意版本化：v1 = 仅分析数据上云；v2 = 周期回放素材含健康与活动摘要
    /// （2026-09-01 东林拍板方案 C）。云端轨道统一要求 v2；v1 老用户重弹一次升级确认。
    static let consentVersionDefaultsKey = "holo.cloudAnalysis.consentVersion"
    static let activeTasksDefaultsKey = "holo.cloudAnalysis.activeTasks"
    static let pendingCancelDefaultsKey = "holo.cloudAnalysis.pendingCancelTaskIDs"
    /// 旧布尔标志（v1）——迁移读取用
    private static let legacyConsentDefaultsKey = "holo.cloudAnalysis.privacyConsented"

    static let defaultPollInterval: TimeInterval = 5
    // 云端复合分析实测可达 6-10 分钟（多轮工具+推理）。15 分钟只限制「本轮主动等待」：
    // 到点只停高频查询、保留任务，回前台/冷启动/点通知继续领取；绝不因等待超时删除云端任务
    // （2026-12-10 事故：超时即 DELETE 删掉了已生成未领取的 13 条结论）。
    static let defaultPollTimeout: TimeInterval = 15 * 60

    init(
        client: (any HoloCloudAnalysisTaskAPI)? = nil,
        repository: ChatMessageRepository? = nil,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        pollInterval: TimeInterval = HoloCloudAnalysisService.defaultPollInterval,
        pollTimeout: TimeInterval = HoloCloudAnalysisService.defaultPollTimeout
    ) {
        self.client = client ?? HoloCloudAnalysisClient()
        self.repository = repository ?? .shared
        self.defaults = defaults
        self.now = now
        self.pollInterval = pollInterval
        self.pollTimeout = pollTimeout
        self.pendingCancelTaskIDs = Set(defaults.stringArray(forKey: Self.pendingCancelDefaultsKey) ?? [])
    }

    static var consentVersion: Int {
        if UserDefaults.standard.object(forKey: consentVersionDefaultsKey) != nil {
            return UserDefaults.standard.integer(forKey: consentVersionDefaultsKey)
        }
        // v1 布尔迁移：已同意过分析上云的用户视为 v1（需再确认一次健康扩展）
        return UserDefaults.standard.bool(forKey: legacyConsentDefaultsKey) ? 1 : 0
    }

    /// 双闸门：必须同时满足全局 AI 数据处理同意与云端分析 v2 同意，防止关闭全局授权后仍上云。
    static var privacyConsented: Bool {
        HoloAIDataProcessingConsent.shared.isGranted && consentVersion >= 2
    }

    static func markPrivacyConsented() {
        UserDefaults.standard.set(2, forKey: consentVersionDefaultsKey)
    }

    private func persistActiveTasks() {
        let payload = activeTasks.mapValues { context in
            var dict: [String: String] = [
                "messageID": context.messageID.uuidString,
                "question": context.question,
                "taskType": context.taskType,
            ]
            if let outcome = context.pendingAck {
                return ["messageID": context.messageID.uuidString, "taskType": context.taskType,
                        "question": "", "pendingAck": outcome.rawValue]
            }
            if let snapshotHash = context.snapshotHash {
                dict["snapshotHash"] = snapshotHash
            }
            if let scenarioID = context.scenarioID {
                dict["scenarioID"] = scenarioID
            }
            if let goalScope = context.goalScope,
               let data = try? JSONEncoder().encode(goalScope),
               let json = String(data: data, encoding: .utf8) {
                dict["goalScope"] = json
            }
            if context.isSilent {
                dict["isSilent"] = "1"
            }
            if let replayPeriodTypeRaw = context.replayPeriodTypeRaw {
                dict["replayPeriodTypeRaw"] = replayPeriodTypeRaw
            }
            if let replayPeriodStart = context.replayPeriodStart {
                dict["replayPeriodStart"] = String(replayPeriodStart)
            }
            if let replayPeriodEnd = context.replayPeriodEnd {
                dict["replayPeriodEnd"] = String(replayPeriodEnd)
            }
            if let traceJSON = context.executionTrace?.encodedJSON() {
                dict["executionTrace"] = traceJSON
            }
            return dict
        }
        defaults.set(payload, forKey: Self.activeTasksDefaultsKey)
    }

    private func restoreActiveTasks() {
        guard activeTasks.isEmpty,
              let payload = defaults.dictionary(forKey: Self.activeTasksDefaultsKey)
        else { return }
        var restored: [String: TaskContext] = [:]
        for (taskId, value) in payload {
            guard let dict = value as? [String: String],
                  let messageID = UUID(uuidString: dict["messageID"] ?? ""),
                  let question = dict["question"]
            else { continue }
            // 旧持久化无 taskType：按深度分析处理（v1 存量任务只有这一类）
            let taskType = dict["taskType"] ?? "deep_analysis"
            let goalScope = dict["goalScope"]
                .flatMap { $0.data(using: .utf8) }
                .flatMap { try? JSONDecoder().decode(HoloAgentGoalScope.self, from: $0) }
            restored[taskId] = TaskContext(
                messageID: messageID,
                question: question,
                taskType: taskType,
                snapshotHash: dict["snapshotHash"],
                scenarioID: dict["scenarioID"],
                goalScope: goalScope,
                isSilent: dict["isSilent"] == "1",
                replayPeriodTypeRaw: dict["replayPeriodTypeRaw"],
                replayPeriodStart: dict["replayPeriodStart"].flatMap(TimeInterval.init),
                replayPeriodEnd: dict["replayPeriodEnd"].flatMap(TimeInterval.init),
                executionTrace: HoloAgentExecutionTrace.decode(from: dict["executionTrace"]),
                pendingAck: dict["pendingAck"].flatMap(CloudResultOutcome.init(rawValue:))
            )
        }
        activeTasks = restored
    }

    /// 冷启动恢复：杀 App 后未领取的云端任务重新轮询（结果在云端密文暂存，≤7 天）
    func recoverIfNeeded() {
        restoreActiveTasks()
        resumePolling()
    }

    /// 云端轨道入口（ChatViewModel 在本地 runAnalysis 之前调用）。
    /// scenario：显式场景（随快照冻结为 AnswerTaskV1 上云）；nil = 常规深度分析。
    /// goalScope/goalReview：目标回顾（GoalReviewCoordinator 发起）——范围与事实由代码冻结随快照上云，
    /// 完成后报告带 goalScope 落同一条消息；快照只装载与该目标相关的数据集。
    /// - Returns: handled = 云端轨道已终局（成功落卡或失败落诚实失败卡，不再回落本地）；
    ///   userCancelled = 用户点停止；unavailable = 云端不可用，调用方落不可用说明。
    func attempt(
        question: String,
        sourceMessageID: UUID,
        scenario: AnalysisScenario? = nil,
        goalScope: HoloAgentGoalScope? = nil,
        goalReview: GoalEvaluationSnapshot? = nil,
        parentReportBrief: String? = nil
    ) async -> HoloCloudAttemptOutcome {
        guard HoloAIFeatureFlags.cloudDeepAnalysisEnabled else { return .unavailable(.featureDisabled) }
        guard Self.privacyConsented else { return .unavailable(.needsConsent) }
        if hasActiveTask, !hasActiveUserTask {
            await preemptSilentTasksIfNeeded()
        }
        guard !hasActiveTask else {
            // 同一时间只承载一个云端任务；云端独占语义下不排队、也不回落本地。
            // 已停查的在途任务顺手补查一次：其实已到终态的会被领取并释放任务位
            resumePolling()
            return .unavailable(.busy)
        }

        let traceStartedAt = now()
        var trace = HoloAgentExecutionTrace.initialDeepAnalysis(startedAt: traceStartedAt)
        repository.updateAgentMessageProgress(sourceMessageID, status: HoloAgentChatStatus(
            title: trace.activeHeadline,
            detail: "数据仅用于这一次分析，结束即从云端删除；结果只保存在这台设备。",
            keepsMessageStreaming: true,
            showsActivityIndicator: true,
            executionTrace: trace
        ))

        var startedTaskId: String?
        do {
            // 先发起任务并由云端轻量 AI 确定本次需要读取的领域范围（单域/定向跨域/全域），
            // 再按需从本机打包上传，避免无关领域被读取、上传或展示。
            let started = try await client.start(
                question: question,
                taskType: "deep_analysis",
                scenarioId: scenario?.rawValue,
                parentReportBrief: parentReportBrief,
                hasGoalScope: goalScope != nil
            )
            startedTaskId = started.taskId
            try Task.checkCancellation()

            let resolvedScope = goalScope == nil ? started.domainScope : nil
            let scopePresentation = Self.describeDomainScope(resolvedScope, hasGoalScope: goalScope != nil)
            trace.markScopePlanned(
                at: now(),
                detail: scopePresentation.detail,
                singleDomainLabel: scopePresentation.singleDomainLabel
            )
            var context = TaskContext(
                messageID: sourceMessageID,
                question: question,
                taskType: "deep_analysis",
                scenarioID: scenario?.rawValue,
                goalScope: goalScope,
                executionTrace: trace
            )
            // start 成功即登记（提前于快照上传）：上传中途被杀，冷启动也能恢复轮询
            // 领取，对账兜底也能据此识别「云端在途」、不按「无 job 超 90s」误判中断
            activeTasks[started.taskId] = context
            repository.updateAgentMessageProgress(sourceMessageID, status: HoloAgentChatStatus(
                title: trace.activeHeadline,
                detail: "数据仅用于这一次分析，结束即从云端删除；结果只保存在这台设备。",
                keepsMessageStreaming: true,
                showsActivityIndicator: true,
                executionTrace: trace
            ))

            // 目标回顾：快照窗口 = 观察窗的两倍（含必要比较窗），不默认装载 180 天全量
            let historyDays: Int
            if let goalScope {
                let windowDays = max(Int(goalScope.snapshotCutoffAt.timeIntervalSince(goalScope.windowStart) / 86_400), 7)
                historyDays = min(max(windowDays * 2, 30), HoloCloudAnalysisSnapshotBuilder.defaultHistoryDays)
            } else {
                historyDays = HoloCloudAnalysisSnapshotBuilder.defaultHistoryDays
            }
            let built = try await HoloCloudAnalysisSnapshotBuilder.buildJSONWithSummary(
                historyDays: historyDays,
                scenario: scenario,
                userQuestion: question,
                goalScope: goalScope,
                goalReview: goalReview,
                parentReportBrief: parentReportBrief,
                domainScope: resolvedScope
            )
            // 快照打包完成即先更新本机数据清单，让用户立刻看到真实读取了哪些数据
            if let label = built.windowLabel,
               let syncIdx = trace.steps.firstIndex(where: { $0.id == "sync_data" }) {
                trace.steps[syncIdx].title = String(localized: "同步\(label)数据")
            }
            trace.dataSources = built.dataSources
            trace.includesMemory = built.includesMemory
            context.executionTrace = trace
            activeTasks[started.taskId] = context
            repository.updateAgentMessageProgress(sourceMessageID, status: HoloAgentChatStatus(
                title: trace.activeHeadline,
                detail: "数据仅用于这一次分析，结束即从云端删除；结果只保存在这台设备。",
                keepsMessageStreaming: true,
                showsActivityIndicator: true,
                executionTrace: trace
            ))

            try await uploadSnapshotConfirmingDelivery(taskId: started.taskId, snapshotJSON: built.data)
            trace.markSyncUploaded(
                at: now(),
                dataSources: built.dataSources,
                includesMemory: built.includesMemory
            )
            context.executionTrace = trace
            activeTasks[started.taskId] = context
            repository.updateAgentMessageProgress(sourceMessageID, status: HoloAgentChatStatus(
                title: trace.activeHeadline,
                detail: "分析在云端进行，锁屏或离开 App 都不影响；完成后结果自动出现在这里。",
                keepsMessageStreaming: true,
                showsActivityIndicator: true,
                executionTrace: trace
            ))
            logger.info("云端任务已提交 taskId=\(started.taskId, privacy: .public) type=deep_analysis")
            await startPollingIfNeeded(taskId: started.taskId, context: context).value
            return .handled
        } catch is CancellationError {
            abandonUnsubmittedTask(startedTaskId)
            return .userCancelled
        } catch {
            abandonUnsubmittedTask(startedTaskId)
            logger.error("云端轨道启动失败：\(String(describing: error), privacy: .public)")
            trace.markFailed(reason: "上传启动失败，本次数据未产生云端留存。", at: now())
            markDeepAnalysisFailed(
                sourceMessageID: sourceMessageID,
                summary: "云端分析启动失败，本次数据未成功上云、云端无任何留存；重新提问即可重试。",
                executionTrace: trace
            )
            return .handled
        }
    }

    /// 追问上云（2026-11-10 东林拍板：追问与深度分析同通道）：把父报告压缩成
    /// 随快照上行的结论摘要。父身份只认消息库 canonical 重读（对齐本地 Runtime
    /// 的 cloudParentLoader 方案B——云端 ack 即焚不落档案），UI 回传文本不可信。
    /// 读不到父报告时退化为根问题+关系标签：指代仍有最低限度的锚，不阻塞追问。
    nonisolated static func makeParentReportBrief(
        draft: HoloAgentContinuationDraft
    ) async -> String? {
        let rootLine = "【父报告】根问题：\(draft.rootUserQuestion)"
        let relationLine = "追问关系：\(draft.relation.shortLabel)"
        guard let parent = await ChatMessageRepository.shared.loadRenderedResultByResultID(draft.parentResultID) else {
            return "\(rootLine)\n\(relationLine)\n（父报告正文已不可读，仅根问题作锚）"
        }
        var lines: [String] = [rootLine, relationLine, "父报告结论（背景指代用，本轮结论须重新查工具取证，不得直接沿用这些数字）："]
        lines.append("· 标题：\(parent.title)")
        if !parent.summary.isEmpty { lines.append("· 摘要：\(parent.summary)") }
        for section in parent.sections.prefix(8) {
            let body = section.body.count > 160 ? String(section.body.prefix(160)) + "…" : section.body
            lines.append("· \(section.title)：\(body)")
        }
        let joined = lines.joined(separator: "\n")
        return joined.count > 1600 ? String(joined.prefix(1600)) + "…" : joined
    }

    /// 周期回放云端轨道（2026-09-01 云端化统一）：
    /// 素材 = iOS 聚合的回放上下文（含健康摘要——东林拍板方案 C），复用任务底座
    /// （密文上传/轮询/推送/即焚）；完成/失败经 periodReplay 回调交回 Coordinator。
    /// - Returns: true = 云端已接管；false = 云端不可用/未同意/并发占位，调用方走本地。
    func attemptPeriodReplay(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date,
        sourceMessageID: UUID,
        isSilent: Bool = false
    ) async -> Bool {
        guard HoloAIFeatureFlags.cloudDeepAnalysisEnabled else { return false }
        guard Self.privacyConsented else { return false }
        if !isSilent, hasActiveTask, !hasActiveUserTask {
            await preemptSilentTasksIfNeeded()
        }
        guard !hasActiveTask else { return false }

        if !isSilent {
            periodReplayProgressHandler?(
                sourceMessageID,
                "正在加密上传回放素材…",
                "素材仅用于这一次生成，结束即从云端删除；结果只保存在这台设备。"
            )
        }

        var startedTaskId: String?
        do {
            // 与本地生成共用同一份聚合器（素材口径零漂移；健康摘要随素材上云）
            let builder = MemoryInsightContextBuilder()
            let (context, snapshotHash) = await builder.build(periodType: periodType, start: start, end: end)
            try Task.checkCancellation()
            // 聚合素材耗时期间若有用户主动任务进场，静默任务立即让位，禁止并发写 activeTasks
            if isSilent, hasActiveTask {
                logger.info("静默回放构建素材期间已有活跃云端任务，主动让位")
                return false
            }
            let material = try JSONEncoder().encode(context)
            let started = try await client.start(question: "period_replay", taskType: "period_replay")
            startedTaskId = started.taskId
            try Task.checkCancellation()
            let taskContext = TaskContext(
                messageID: sourceMessageID,
                question: "period_replay",
                taskType: "period_replay",
                snapshotHash: snapshotHash,
                isSilent: isSilent,
                replayPeriodTypeRaw: periodType.rawValue,
                replayPeriodStart: start.timeIntervalSince1970,
                replayPeriodEnd: end.timeIntervalSince1970
            )
            // 与深度分析同口径：start 成功即登记，上传失败自行撤回
            activeTasks[started.taskId] = taskContext
            try await uploadSnapshotConfirmingDelivery(taskId: started.taskId, snapshotJSON: material)
            logger.info("云端回放任务已提交 taskId=\(started.taskId, privacy: .public) silent=\(isSilent, privacy: .public)")
            await startPollingIfNeeded(taskId: started.taskId, context: taskContext).value
            return true
        } catch is CancellationError {
            abandonUnsubmittedTask(startedTaskId)
            return false
        } catch {
            abandonUnsubmittedTask(startedTaskId)
            logger.error("云端回放轨道失败：\(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// 每个任务唯一的查询入口：已有查询在跑就复用，不会为同一任务起第二路。
    @discardableResult
    private func startPollingIfNeeded(taskId: String, context: TaskContext) -> Task<Void, Never> {
        if let existing = pollingTasks[taskId] { return existing.task }
        if activeTasks[taskId] == nil { activeTasks[taskId] = context }
        let token = UUID()
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.poll(taskId: taskId, context: context)
            if self.pollingTasks[taskId]?.token == token {
                self.pollingTasks[taskId] = nil
            }
        }
        pollingTasks[taskId] = PollingEntry(token: token, task: task)
        return task
    }

    /// 云端已终局（领取/失败/过期/停止）：释放任务位与恢复记录。
    private func finishTask(_ taskId: String) {
        guard let context = activeTasks.removeValue(forKey: taskId) else { return }
        if context.pendingAck == nil { cloudTaskSlotReleasedHandler?() }
    }

    /// 轮询一轮。只有云端明确终态或用户停止才结束任务；等待超时、后台挂起、
    /// 断网与查询自身被取消都只结束本轮查询，保留任务等回前台/冷启动/点通知续领。
    private func poll(taskId: String, context: TaskContext) async {
        let pollStart = now()
        let deadline = pollStart.addingTimeInterval(pollTimeout)
        while true {
            // 任务已被用户停止或被用户任务抢占移除：退出
            guard let liveContext = activeTasks[taskId], !Task.isCancelled else { return }
            if let outcome = liveContext.pendingAck {
                await acknowledgeAndFinish(taskId: taskId, outcome: outcome)
                return
            }
            do {
                let status = try await client.fetchStatus(taskId: taskId)
                guard let currentContext = activeTasks[taskId], !Task.isCancelled else { return }
                if await handle(status: status, taskId: taskId, context: currentContext) { return }
            } catch let error as APIError {
                if case .httpError(let statusCode, _) = error, statusCode == 404 {
                    handleTaskGone(taskId: taskId, context: liveContext)
                    return
                }
                logger.error("轮询失败（稍后重试）：\(String(describing: error), privacy: .public)")
            } catch is CancellationError {
                return
            } catch {
                logger.error("轮询异常（稍后重试）：\(String(describing: error), privacy: .public)")
            }
            // 先查后判超时：挂起醒来即便已越过上限，也一定先查过一次真实状态
            let currentNow = now()
            if currentNow >= deadline {
                parkAfterWaitTimeout(taskId: taskId, context: activeTasks[taskId] ?? liveContext)
                return
            }
            // 前 60 秒用 2s 轮询让步骤切换更丝滑，60 秒后回落默认 5s 节拍
            let elapsed = currentNow.timeIntervalSince(pollStart)
            let nextSleep = elapsed < 60 ? min(pollInterval, 2) : pollInterval
            try? await Task.sleep(for: .seconds(nextSleep))
        }
    }

    private func mergedTrace(
        from context: TaskContext,
        status: HoloCloudAnalysisClient.StatusResponse,
        taskId: String
    ) -> HoloAgentExecutionTrace? {
        guard context.taskType != "period_replay" else { return nil }
        var trace = context.executionTrace ?? HoloAgentExecutionTrace.initialDeepAnalysis(startedAt: now())
        let updates = status.stageTrace?.map {
            HoloAgentExecutionTrace.CloudStepUpdate(
                id: $0.id,
                status: $0.status,
                startedAtMs: $0.startedAt,
                finishedAtMs: $0.finishedAt,
                detail: $0.detail
            )
        }
        trace.applyCloudStageTrace(updates, asOf: now())
        if var stored = activeTasks[taskId], stored.executionTrace != trace {
            stored.executionTrace = trace
            activeTasks[taskId] = stored
        }
        return trace
    }

    /// 处理一次状态回包。返回 true = 本轮查询结束（终态已处理或需等下次恢复）。
    private func handle(
        status: HoloCloudAnalysisClient.StatusResponse,
        taskId: String,
        context: TaskContext
    ) async -> Bool {
        let stoppedByUser = !context.isSilent && repository.isUserCancelled(context.messageID)
        switch status.status {
        case "completed":
            if stoppedByUser {
                // 用户已停止：不复活已停止的消息，销毁云端副本
                await acknowledgeAndFinish(taskId: taskId, outcome: .discarded)
                return true
            }
            var finalTrace = mergedTrace(from: context, status: status, taskId: taskId)
            finalTrace?.markCompleted(at: now())
            await deliverCompleted(status.result, taskId: taskId, context: context, executionTrace: finalTrace)
            return true
        case "failed", "cancelled", "expired":
            logger.log("云端任务终态=\(status.status, privacy: .public) type=\(context.taskType, privacy: .public)")
            var failedTrace = mergedTrace(from: context, status: status, taskId: taskId)
            finishTask(taskId)
            if stoppedByUser { return true }
            if context.taskType == "period_replay" {
                if !context.isSilent {
                    periodReplayProgressHandler?(context.messageID, "云端生成中断", "这次回放没有生成完整，稍后重试即可。")
                }
                periodReplayFallbackHandler?(context)
                return true
            }
            let reason = status.failureReason.flatMap { $0.isEmpty ? nil : $0 }
            failedTrace?.markFailed(
                reason: reason ?? "云端临时波动，本次数据已自动清理，未产生留存。",
                at: now()
            )
            markDeepAnalysisFailed(
                sourceMessageID: context.messageID,
                summary: reason.map { "云端分析未能完成：\($0)。重新提问即可重试。" } ?? "云端分析未能完成。重新提问即可重试。",
                executionTrace: failedTrace
            )
            return true
        default:
            if stoppedByUser {
                // 停止意图已落在消息上（例如停止时 DELETE 未送达）：按任务号补发取消
                activeTasks[taskId] = nil
                requestCancel([taskId])
                cloudTaskSlotReleasedHandler?()
                return true
            }
            let liveTrace = mergedTrace(from: context, status: status, taskId: taskId)
            showRunningProgress(context: context, executionTrace: liveTrace)
            return false
        }
    }

    /// completed：落盘确认后才签收。本地已有同任务报告（签收回包丢失后的重领）只补签收，
    /// 不再落卡、不再通知下游。
    private func deliverCompleted(
        _ result: HoloCloudAnalysisClient.StatusResponse.CloudResult?,
        taskId: String,
        context: TaskContext,
        executionTrace: HoloAgentExecutionTrace? = nil
    ) async {
        if context.taskType == "period_replay" {
            guard let result else {
                finishTask(taskId)
                periodReplayFallbackHandler?(context)
                return
            }
            // 回放由 Coordinator 落库与核验（insightResultJSON/洞察档案）
            if let outcome = periodReplayFinalizer?(context, result) {
                await acknowledgeAndFinish(taskId: taskId, outcome: outcome)
            } else {
                logger.error("云端回放未确认写盘，保留任务和副本待重领")
            }
            return
        }
        if hasPersistedReport(taskId: taskId, messageID: context.messageID) {
            await acknowledgeAndFinish(taskId: taskId, outcome: .persisted)
            return
        }
        guard let result else {
            // completed 但无正文且本地也没有：结果已失效
            finishTask(taskId)
            markDeepAnalysisFailed(sourceMessageID: context.messageID, summary: "云端结果已失效。重新提问即可重试。")
            return
        }
        if repository.messageType(for: context.messageID) == nil {
            // 原消息已被删除：没有可写入的位置，销毁云端副本并释放任务位
            logger.info("云端结果的原消息已删除，销毁云端副本 taskId=\(taskId, privacy: .public)")
            await acknowledgeAndFinish(taskId: taskId, outcome: .discarded)
            return
        }
        let saved = finalizeCloudResult(
            result,
            question: context.question,
            taskId: taskId,
            sourceMessageID: context.messageID,
            goalScope: context.goalScope,
            executionTrace: executionTrace
        )
        if saved, hasPersistedReport(taskId: taskId, messageID: context.messageID) {
            await acknowledgeAndFinish(taskId: taskId, outcome: .persisted)
        } else {
            // 未确认写盘：不签收、保留任务，回前台/冷启动时重新领取保存
            logger.error("云端结果写盘未确认，保留任务待重领 taskId=\(taskId, privacy: .public) messageId=\(context.messageID, privacy: .public)")
            repository.updateAgentMessageProgress(context.messageID, status: HoloAgentChatStatus(
                title: "报告已生成，正在保存…",
                detail: "这次没有保存成功。回到 App 时会自动重新领取，不需要重新提问。",
                keepsMessageStreaming: true,
                showsActivityIndicator: false
            ))
        }
    }

    /// 已落盘校验：按「cloud-任务ID」血统从持久化存储反查，且必须是同一条原消息
    private func hasPersistedReport(taskId: String, messageID: UUID) -> Bool {
        repository.messageIdForAgentJobID("cloud-\(taskId)") == messageID
    }

    /// 签收成功才释放任务；签收回包丢失时保留任务，下次恢复按「本地已有报告」只补签收
    private func acknowledgeAndFinish(taskId: String, outcome: CloudResultOutcome) async {
        guard let current = activeTasks[taskId] else { return }
        if current.pendingAck == nil {
            // 先持久化，再让出任务位。回执断网不应阻止下一份用户报告。
            activeTasks[taskId]?.pendingAck = outcome
            cloudTaskSlotReleasedHandler?()
        }
        do {
            try await client.ackResult(taskId: taskId, outcome: outcome)
            finishTask(taskId)
        } catch let error as APIError {
            if case .httpError(let statusCode, _) = error, statusCode == 404 {
                finishTask(taskId)
                return
            }
            logger.error("签收未送达，保留任务稍后补签 taskId=\(taskId, privacy: .public)：\(String(describing: error), privacy: .public)")
        } catch {
            logger.error("签收未送达，保留任务稍后补签 taskId=\(taskId, privacy: .public)：\(String(describing: error), privacy: .public)")
        }
    }

    /// 服务端 404：任务行已不存在（签收后销毁或 7 天过期清理）
    private func handleTaskGone(taskId: String, context: TaskContext) {
        logger.log("云端任务已不存在 taskId=\(taskId, privacy: .public)")
        finishTask(taskId)
        if context.taskType != "period_replay", hasPersistedReport(taskId: taskId, messageID: context.messageID) {
            return
        }
        if !context.isSilent, repository.isUserCancelled(context.messageID) { return }
        if context.taskType == "period_replay" {
            periodReplayFallbackHandler?(context)
        } else {
            markDeepAnalysisFailed(
                sourceMessageID: context.messageID,
                summary: "云端结果已不可用（最多保留 7 天）。重新提问即可重试。"
            )
        }
    }

    /// 本轮等待到上限：只停高频查询，任务与恢复记录保留，不发取消
    private func parkAfterWaitTimeout(taskId: String, context: TaskContext) {
        logger.log("云端任务本轮等待到上限，停止高频查询并保留任务 taskId=\(taskId, privacy: .public)")
        guard !context.isSilent else { return }
        if context.taskType == "period_replay" {
            periodReplayProgressHandler?(
                context.messageID,
                "云端还在生成回放",
                "回到 App 时会自动继续领取，不需要重新发起。"
            )
        } else {
            repository.updateAgentMessageProgress(context.messageID, status: HoloAgentChatStatus(
                title: "云端还在分析",
                detail: "这次分析比较久。回到 App 时会自动继续领取，不需要重新提问；不想等了可以点停止。",
                keepsMessageStreaming: true,
                showsActivityIndicator: false
            ))
        }
    }

    private func showRunningProgress(
        context: TaskContext,
        executionTrace: HoloAgentExecutionTrace? = nil
    ) {
        guard !context.isSilent else { return }
        if context.taskType == "period_replay" {
            periodReplayProgressHandler?(
                context.messageID,
                "回放云端生成中…",
                "生成在云端进行，锁屏或离开 App 都不影响；完成后结果自动出现在这里。"
            )
        } else {
            let activeTitle = executionTrace?.activeHeadline ?? "云端深度分析中…"
            repository.updateAgentMessageProgress(context.messageID, status: HoloAgentChatStatus(
                title: activeTitle,
                detail: "分析在云端进行，锁屏或离开 App 都不影响；完成后结果自动出现在这里。",
                keepsMessageStreaming: true,
                showsActivityIndicator: true,
                executionTrace: executionTrace
            ))
        }
    }

    /// 是否有云端任务在途（深度分析或回放）。
    var hasActiveTask: Bool {
        activeTasks.values.contains { $0.pendingAck == nil }
    }

    /// 是否有用户主动发起的云端任务在途（静默自动回放不计入，用户主动请求可抢占让位）。
    var hasActiveUserTask: Bool {
        activeTasks.values.contains { $0.pendingAck == nil && !$0.isSilent }
    }

    /// 是否有同周期的静默云端回放在途。
    func hasActiveSilentReplay(periodType: MemoryInsightPeriodType, start: Date, end: Date) -> Bool {
        activeTasks.values.contains { ctx in
            ctx.pendingAck == nil && ctx.isSilent
                && ctx.taskType == "period_replay"
                && ctx.replayPeriodTypeRaw == periodType.rawValue
                && ctx.replayPeriodStart == start.timeIntervalSince1970
                && ctx.replayPeriodEnd == end.timeIntervalSince1970
        }
    }

    /// 指定消息是否有在途云端任务（轮询中，或冷启动恢复后待领取）。
    /// HoloAgentAnalysisService 的对账兜底据此豁免：云端轨道刻意不落本地 job、
    /// 真实耗时可达 6-10 分钟，不能按「无 job 超 90s」误判为「没真正开始」。
    func isActiveTask(forMessageID messageID: UUID) -> Bool {
        activeTasks.values.contains { $0.pendingAck == nil && $0.messageID == messageID }
    }

    /// 云端轨道快查（不触发上云）：flag 开启 + 隐私 v2 已同意 + 无并发冲突任务。
    /// 用户主动任务（forSilent = false）允许抢占静默后台回放；静默任务要求完全空闲。
    func canTakeCloudTask(forSilent: Bool = false) -> Bool {
        let slotAvailable = forSilent ? !hasActiveTask : !hasActiveUserTask
        return HoloAIFeatureFlags.cloudDeepAnalysisEnabled && Self.privacyConsented && slotAvailable
    }

    /// 用户点击停止时取消对应消息的在途云端任务，切断“已停止后又被云端迟到结果复活”的竞态。
    func cancelActiveTasks(forMessageIDs messageIDs: Set<UUID>) {
        guard !messageIDs.isEmpty else { return }
        let matched = activeTasks.filter { $0.value.pendingAck == nil && messageIDs.contains($0.value.messageID) }.map(\.key)
        guard !matched.isEmpty else { return }
        for taskId in matched {
            pollingTasks[taskId]?.task.cancel()
            pollingTasks[taskId] = nil
            activeTasks[taskId] = nil
        }
        cloudTaskSlotReleasedHandler?()
        requestCancel(matched)
    }

    /// 用户主动请求到来时，取消在途的后台静默回放，让出唯一云端任务位。
    private func preemptSilentTasksIfNeeded() async {
        let silentTaskIDs = activeTasks.filter { $0.value.pendingAck == nil && $0.value.isSilent }.map(\.key)
        guard !silentTaskIDs.isEmpty else { return }
        for taskId in silentTaskIDs {
            pollingTasks[taskId]?.task.cancel()
            pollingTasks[taskId] = nil
            activeTasks[taskId] = nil
        }
        // 静默回放只占位不涉及用户报告；取消可离线补发
        requestCancel(silentTaskIDs)
        logger.info("用户主动请求优先，已让出静默云端回放任务位 count=\(silentTaskIDs.count, privacy: .public)")
    }

    /// 回前台 / 冷启动 / 点完成通知：继续领取所有已登记任务（同一任务不会起第二路），
    /// 并补发离线时未送达的停止请求。
    func resumePolling() {
        for (taskId, context) in activeTasks {
            startPollingIfNeeded(taskId: taskId, context: context)
        }
        flushPendingCancels()
    }

    #if DEBUG
    /// 测试用：等待当前所有查询收尾
    func awaitPollingForTesting() async {
        for entry in pollingTasks.values { await entry.task.value }
    }
    #endif

    /// 明确的停止意图：先持久化再发 DELETE，失败（离线）时保留，恢复时补发。
    private func requestCancel(_ taskIds: [String]) {
        guard !taskIds.isEmpty else { return }
        pendingCancelTaskIDs.formUnion(taskIds)
        flushPendingCancels()
    }

    private var isFlushingCancels = false

    private func flushPendingCancels() {
        guard !isFlushingCancels, !pendingCancelTaskIDs.isEmpty else { return }
        isFlushingCancels = true
        let taskIds = pendingCancelTaskIDs
        Task { @MainActor [weak self] in
            guard let self else { return }
            for taskId in taskIds {
                do {
                    try await self.client.cancel(taskId: taskId)
                    self.pendingCancelTaskIDs.remove(taskId)
                } catch let error as APIError {
                    // 404：任务已不存在，停止目的已达成
                    if case .httpError(let statusCode, _) = error, statusCode == 404 {
                        self.pendingCancelTaskIDs.remove(taskId)
                    } else {
                        self.logger.error("停止请求未送达，稍后补发 taskId=\(taskId, privacy: .public)")
                    }
                } catch {
                    self.logger.error("停止请求未送达，稍后补发 taskId=\(taskId, privacy: .public)")
                }
            }
            self.isFlushingCancels = false
            // 发送期间新加入的停止请求接着发；本轮失败的留到下次恢复
            if !self.pendingCancelTaskIDs.subtracting(taskIds).isEmpty {
                self.flushPendingCancels()
            }
        }
    }

    /// 提交未完成（快照未确认送达）或提交途中被停止：撤回登记，并删除云端空壳任务
    private func abandonUnsubmittedTask(_ taskId: String?) {
        guard let taskId else { return }
        pollingTasks[taskId]?.task.cancel()
        pollingTasks[taskId] = nil
        activeTasks[taskId] = nil
        requestCancel([taskId])
    }

    /// 上传快照；回包丢失时先查任务状态确认是否已入队，避免把已在云端执行的任务当失败
    /// （也避免盲目重传撞服务端 409「快照已收到」）。仍在等快照时用同一任务号补传一次。
    private func uploadSnapshotConfirmingDelivery(taskId: String, snapshotJSON: Data) async throws {
        do {
            try await client.uploadSnapshot(taskId: taskId, snapshotJSON: snapshotJSON)
            return
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.error("快照上传回包异常，核对云端是否已收到 taskId=\(taskId, privacy: .public)：\(String(describing: error), privacy: .public)")
            let status = try? await client.fetchStatus(taskId: taskId)
            if let status, status.status != "uploading" {
                logger.info("云端已收到快照（status=\(status.status, privacy: .public)），继续领取")
                return
            }
            guard status != nil else { throw error }
            try Task.checkCancellation()
            try await client.uploadSnapshot(taskId: taskId, snapshotJSON: snapshotJSON)
        }
    }

    /// 点完成推送时按云端任务号定位结果消息：在途任务查登记表；
    /// 已领取（任务位已清）按血统编号 "cloud-<任务ID>" 反查落库的报告卡。
    /// 两者都查不到返回 nil（冷启动恢复未完成/旧版本报告无血统），调用方兜底进 AI 页。
    func messageID(forCloudTaskId taskId: String?) -> UUID? {
        guard let taskId, !taskId.isEmpty else { return nil }
        if let context = activeTasks[taskId] { return context.messageID }
        return repository.messageIdForAgentJobID("cloud-\(taskId)")
    }

    /// 云端结果 → 结构化卡片落消息（复用 Agent 消息管道）。
    /// 渲染规则与本地轨道对齐（2026-08-31 验收修复）：
    /// - summary 优先用云端生成的自然摘要（narrativeSummary），缺失或未过防线时回退
    ///   claims 人话拼接，不再把模型内部 reasoning（含工具名/协议术语）直接上屏；
    /// - section 标题走与本地同源的语义短标题（Renderer.cloudSectionTitle），
    ///   不再固定「发现 N」（2026-09-15 温暖陪伴 P0 契约止损）；
    /// - claim 的 type/confidence/interpretation 随卡透传，UI 分层消费；
    /// - scope 标注快照时间窗（卡片展示「近N天」口径）；
    /// - 证据引用由云端回传的 evidence 原料翻译成中文口径（metric）与行样本（rows）；
    /// - claim 文本走与本地同一条内部 token 防线（含 metricKey/工具名的整条丢弃）。
    private func finalizeCloudResult(
        _ result: HoloCloudAnalysisClient.StatusResponse.CloudResult,
        question: String,
        taskId: String,
        sourceMessageID: UUID,
        goalScope: HoloAgentGoalScope? = nil,
        executionTrace: HoloAgentExecutionTrace? = nil
    ) -> Bool {
        let composed = Self.composedCloudNarrative(from: result)
        // 证据收敛：云端证据池是「查过什么就有什么」，按结论引用（claims.evidenceIDs）
        // 过滤后上屏，探索阶段带出的无关分类（问电费带出房租/红包）不再混进核对列表
        let evidencePool = result.evidence ?? []
        let citedEvidence = HoloCloudEvidencePresenter.citedEvidence(from: evidencePool, claims: result.claims ?? [])
        var rendered = HoloRenderedAgentResult(
            title: composed.title,
            summary: composed.summary,
            sections: composed.sections,
            evidenceReferences: HoloCloudEvidencePresenter.evidenceReferences(from: citedEvidence),
            failure: nil,
            question: question,
            scope: Self.answerScope(for: result),
            narrativeSummary: composed.narrativeSummary,
            keyInsight: composed.keyInsight,
            dataSamplePreview: HoloCloudEvidencePresenter.dataSamplePreview(from: citedEvidence)
        )
        // v27 研报式结构：章节由云端核验过的 reportStructure 提供，claimID 在此
        // 解析成文本（段落正文=对应 claim 的 displayText）；解析不出段落则不启用报告版式
        rendered.reportStructure = Self.renderedReportStructure(
            from: result.reportStructure,
            claims: result.claims ?? []
        )
        // 数据组件与正文同一次事实计算产出；没有报告版式（无小节）时组件仍可在「总」区展示
        rendered.reportComponents = result.reportComponents.flatMap { $0.items.isEmpty ? nil : $0 }
        // Agent 步骤外显完整轨迹：随报告持久落库，历史对话中默认折叠成一行，随时可展开回看
        rendered.executionTrace = executionTrace
        // 追问血统身份（方案B）：云端结果不落本地 Job/Result 档案，用「cloud-任务ID」作本地等价编号——
        // 报告页据此显示追问入口，追问记录据此挂载血统；cloud- 前缀与本地 UUID 空间天然不冲突
        let cloudIdentity = "cloud-\(taskId)"
        rendered.agentJobID = cloudIdentity
        rendered.agentResultID = cloudIdentity
        rendered.rootUserQuestion = question
        // 目标闭环（§6.4 / §6.5）：服务端回显的 goalScope 为权威归类；缺失时用登记时的本地范围兜底。
        // 修正草案只接受与本范围同目标、同计划版本的草案，操作形状再过一次本地白名单。
        let resolvedGoalScope = result.goalScope ?? goalScope
        rendered.goalScope = resolvedGoalScope
        if let resolvedGoalScope {
            rendered.goalAdjustmentDraft = GoalAdjustmentDraftWireMapper.map(
                result.goalAdjustmentDraft,
                scope: resolvedGoalScope,
                reportMessageID: sourceMessageID
            )
        }
        // 空态诚实化（2026-09-24 17:24 实锤：云端交付 7 条结论、手机渲染「没有
        // 可信结论」）：claims 非空但 usableClaims 全被显示防线滤掉时标记
        // unverifiable（副标题如实说「已查到数据但未过核验」）并打日志留取证线索，
        // 不再与「确实没数据」混为一谈。
        if composed.sections.isEmpty, let rawClaimCount = result.claims?.count, rawClaimCount > 0 {
            rendered.emptyReason = .unverifiable
            logger.error("云端结论全被显示防线滤除 rawClaims=\(rawClaimCount, privacy: .public) taskId=\(taskId, privacy: .public) —— 取证:检查各 claim 正文是否含 metricKey/下划线/等号")
        }
        // S03 截断如实标注（2026-10-04 体检）：任一数据集发生 2000 行截断时，
        // 范围行带上说明——明细被截断不冒充全量，金额统计的覆盖边界用户可见
        let truncatedCount = (result.snapshotCoverage ?? [:]).values
            .filter { $0.truncated == true }
            .count
        if truncatedCount > 0, rendered.scope != nil {
            rendered.scope?.truncatedNote = "部分数据已按上限截断"
        }
        // AI02 交付核验标注（2026-10-04 体检）：后端 warnings 此前解码后全 App
        // 无消费——核验撤回/降级对用户不可见。现在翻译成一句人话随范围行展示；
        // 哪条结论被撤由后端负责（单一真相源），客户端不做第二套核验器。
        if let note = Self.verificationNote(for: result.warnings ?? []), rendered.scope != nil {
            rendered.scope?.verificationNote = note
        }
        // 报告理解信封（2026-10-18 方案）：随消息持久化结构化 claims+证据池投影，
        // 报告理解链路据此提取（不依赖渲染文字；旧消息无此字段解码为 nil）
        rendered.reportUnderstanding = HoloReportSourceAdapter.envelope(
            claims: result.claims ?? [],
            evidence: evidencePool,
            taskRangeStart: result.taskRange.map(\.start),
            taskRangeEnd: result.taskRange.map(\.end),
            truncated: truncatedCount > 0,
            coverageNote: rendered.scope?.truncatedNote,
            usedMemoryIDs: []
        )
        guard repository.finalizeAgentMessage(sourceMessageID, rendered: rendered, intent: "query_analysis") else {
            return false
        }
        logger.info("云端结果已落地 claims=\(composed.sections.count, privacy: .public) narrative=\(composed.narrativeSummary != nil, privacy: .public) keyInsight=\(composed.keyInsight != nil, privacy: .public) evidence=\(citedEvidence.count, privacy: .public)/池\(evidencePool.count, privacy: .public)")
        return true
    }

    /// AI02 交付核验警告 → 用户可读标注（2026-10-04 体检）：撤回类优先
    /// （编数/无证据结论已被服务端撤回，幸存结论正常交付）；仅降级类时说明
    /// 结论为定性观察。操作提示类警告不上屏。纯函数，供契约测试共用。
    nonisolated static func verificationNote(for warnings: [String]) -> String? {
        let withdrawnPrefixes = [
            "METRIC_MISMATCH", "METRIC_UNKNOWN",
            "CLAIM_NUMBERS_UNVERIFIED", "NUMERIC_CLAIM_UNVERIFIED",
            "QUALITATIVE_CLAIM_NO_EVIDENCE",
        ]
        if warnings.contains(where: { warning in withdrawnPrefixes.contains { warning.hasPrefix($0) } }) {
            return "部分结论未通过核验，已撤回处理"
        }
        if warnings.contains(where: { $0.hasPrefix("DOMAIN_COVERAGE_MISSING") }) {
            return "部分领域未在报告中覆盖，已如实标注"
        }
        if warnings.contains(where: { $0.hasPrefix("NO_TOOL_EVIDENCE") }) {
            return "本轮未查到量化数据，结论为定性观察"
        }
        // 无依据的动机类解读已被服务端剥离——与撤回类同级提示，用户应知道
        // 那类「心理归因」不会无凭据出现（2026-11-01 复查意见必修 3）
        if warnings.contains(where: { $0.hasPrefix("INTERPRETATION_UNGROUNDED") }) {
            return "部分解读缺少记录支撑，已隐去"
        }
        return nil
    }

    /// 诚实范围标注：冻结任务回显优先（场景默认窗/用户改写后仍由服务端冻结），
    /// 否则退回快照窗全量口径——「近180天」不再覆盖用户实际问的范围。
    private nonisolated static func answerScope(
        for result: HoloCloudAnalysisClient.StatusResponse.CloudResult
    ) -> HoloRenderedAnswerScope {
        if let range = result.taskRange {
            let cutoff = result.snapshotCutoffAt.flatMap {
                ISO8601DateFormatter().date(from: $0)
            }
            return HoloRenderedAnswerScope(
                label: range.label,
                start: Date(timeIntervalSince1970: range.start),
                end: Date(timeIntervalSince1970: range.end),
                snapshotCutoffAt: cutoff,
                attribution: nil
            )
        }
        return HoloRenderedAnswerScope(
            label: "近\(HoloCloudAnalysisSnapshotBuilder.defaultHistoryDays)天",
            start: nil,
            end: nil,
            snapshotCutoffAt: nil,
            attribution: nil
        )
    }

    /// 云端叙事编排（温暖陪伴 P0）：纯函数，供 finalize 与契约测试共用。
    /// 叙事字段全部走与 claims 同一条内部 token 防线；缺失/坏字段/旧结果
    /// 一律回退既有拼接口径（分号摘要 + 兜底标题），不因叙事缺失丢事实。
    nonisolated static func composedCloudNarrative(
        from result: HoloCloudAnalysisClient.StatusResponse.CloudResult
    ) -> (title: String, summary: String, sections: [HoloRenderedAgentSection], narrativeSummary: String?, keyInsight: String?) {
        func sanitized(_ text: String?) -> String? {
            guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  !HoloAnswerCoverageVerifier.containsInternalToken(trimmed) else { return nil }
            return trimmed
        }

        let usableClaims = (result.claims ?? []).compactMap { claim -> (body: String, kind: String?, confidence: Double?, interpretation: String?, claimTitle: String?, assertions: [HoloRenderedMetricAssertion]?)? in
            let body = (claim.displayText ?? claim.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let usable = sanitized(body) else { return nil }
            let assertions = (claim.metricAssertions ?? []).compactMap { assertion -> HoloRenderedMetricAssertion? in
                guard assertion.value != nil || assertion.baselineValue != nil else { return nil }
                return HoloRenderedMetricAssertion(
                    metricKey: assertion.metricKey,
                    value: assertion.value,
                    baselineValue: assertion.baselineValue,
                    unit: assertion.unit,
                    comparison: assertion.comparison,
                    evidenceIDs: assertion.evidenceIDs
                )
            }
            return (usable, claim.type, claim.confidence, sanitized(claim.interpretation), sanitized(claim.claimTitle), assertions.isEmpty ? nil : assertions)
        }
        var usedTitles = Set<String>()
        let sections = usableClaims.map { claim in
            // 仅采用经过反偷懒校验的独立语义标题（claimTitle）；没有独立标题时留空，
            // 禁止机械截取正文前 14 字当大标题（2026-12-11 根治老病灶）。
            let modelTitle = HoloAgentResultRenderer.validatedClaimTitle(claim.claimTitle, body: claim.body)
            let title: String
            if let modelTitle, !usedTitles.contains(modelTitle) {
                usedTitles.insert(modelTitle)
                title = modelTitle
            } else {
                title = ""
            }
            return HoloRenderedAgentSection(
                title: title,
                body: claim.body,
                confidence: claim.confidence,
                kind: claim.kind,
                interpretation: claim.interpretation,
                metricAssertions: claim.assertions
            )
        }
        let narrativeSummary = sanitized(result.narrativeSummary)
        let summary = narrativeSummary
            ?? (usableClaims.isEmpty ? "本期暂无显著观察" : usableClaims.map(\.body).joined(separator: "；"))
        return (
            title: sanitized(result.title) ?? "深度分析",
            summary: summary,
            sections: sections,
            narrativeSummary: narrativeSummary,
            keyInsight: sanitized(result.keyInsight)
        )
    }

    /// 目标回顾发起方（GoalReviewCoordinator）在云端不可用时落诚实失败卡的出口：
    /// 原计划继续有效，显示真实原因并允许重试（§2.2「失败、离线或额度不足」）
    func markAnalysisUnavailable(sourceMessageID: UUID, summary: String) {
        markDeepAnalysisFailed(sourceMessageID: sourceMessageID, summary: summary)
    }

    /// 云端独占语义的诚实终局：把深度分析消息落为可辨识的失败卡（与本地
    /// analysisFailed 卡同构），不再回落本地轨道（2026-09-11 拍板）。
    private func markDeepAnalysisFailed(
        sourceMessageID: UUID,
        summary: String,
        executionTrace: HoloAgentExecutionTrace? = nil
    ) {
        let title = "云端深度分析未完成"
        let rendered = HoloRenderedAgentResult(
            title: title,
            summary: summary,
            sections: [],
            evidenceReferences: [],
            failure: .analysisFailed,
            executionTrace: executionTrace
        )
        let agentResultJSON = (try? JSONEncoder().encode(rendered))
            .flatMap { String(data: $0, encoding: .utf8) }
        repository.finalizeMessage(
            sourceMessageID,
            finalContent: [title, summary].joined(separator: "\n"),
            intent: "query_analysis",
            extractedDataJSON: nil,
            parsedBatchJSON: nil,
            executionBatchJSON: nil,
            analysisContextJSON: nil,
            rawLogJSON: nil,
            agentResultJSON: agentResultJSON
        )
    }
}


extension HoloCloudAnalysisService {
    /// v27：云端 reportStructure（claimID 引用式）→ 渲染层报告结构（文本式）。
    /// 任一章节解析不出段落文本即整节丢弃；全部失败返回 nil（详情页回退原版式）。
    static func renderedReportStructure(
        from structure: HoloCloudAnalysisClient.StatusResponse.CloudResult.CloudReportStructure?,
        claims: [HoloCloudAnalysisClient.StatusResponse.CloudResult.CloudClaim]
    ) -> HoloRenderedReportStructure? {
        guard let structure, let rawSections = structure.sections, !rawSections.isEmpty else { return nil }
        let textByID: [String: String] = claims.reduce(into: [:]) { map, claim in
            if let id = claim.id?.trimmingCharacters(in: .whitespaces),
               let text = claim.displayText?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
                map[id] = text
            }
        }
        var figureNo = 0
        let sections: [HoloRenderedReportStructure.Section] = rawSections.compactMap { sec in
            let paragraphs = (sec.paragraphClaimIDs ?? []).compactMap { textByID[$0] }
            guard !paragraphs.isEmpty else { return nil }
            var chart: HoloRenderedReportStructure.Section.ChartHint?
            if let hint = sec.chartHint,
               let kind = hint.kind?.trimmingCharacters(in: .whitespaces),
               let dataset = hint.dataset?.trimmingCharacters(in: .whitespaces), !dataset.isEmpty,
               ["trend", "delta"].contains(kind) {
                figureNo += 1
                let rawCaption = hint.caption?.trimmingCharacters(in: .whitespaces) ?? ""
                let caption = rawCaption.isEmpty ? "图 \(figureNo)" : rawCaption
                chart = .init(kind: kind, dataset: dataset, caption: caption)
            }
            let noticeBody = sec.notice.flatMap { notice -> String? in
                guard let id = notice.bodyClaimID else { return nil }
                return textByID[id]
            }
            let noticeWindow = sec.notice?.window?.trimmingCharacters(in: .whitespaces)
            return .init(
                no: sec.no?.trimmingCharacters(in: .whitespaces) ?? "",
                title: sec.title?.trimmingCharacters(in: .whitespaces) ?? "",
                kicker: sec.kicker?.trimmingCharacters(in: .whitespaces),
                paragraphs: paragraphs,
                chartHint: chart,
                noticeBody: noticeBody,
                noticeWindow: noticeWindow.flatMap { $0.isEmpty ? nil : $0 }
            )
        }
        guard !sections.isEmpty else { return nil }
        let conclusionItems = (structure.conclusionItems ?? []).compactMap { item -> HoloRenderedReportStructure.ConclusionItem? in
            guard let id = item.claimID, let text = textByID[id] else { return nil }
            return .init(text: text, sub: item.sub?.trimmingCharacters(in: .whitespaces) ?? "")
        }
        return .init(
            sections: sections,
            conclusionItems: conclusionItems,
            disclosureNotes: (structure.disclosureNotes ?? []).filter { !$0.isEmpty }
        )
    }

    /// 把云端返回的领域范围转为面向用户的简明中文说明与单域标签（供执行步骤面板动态展示）。
    static func describeDomainScope(
        _ scope: HoloCloudAnalysisClient.StartResponse.DomainScope?,
        hasGoalScope: Bool
    ) -> (detail: String, singleDomainLabel: String?) {
        if hasGoalScope {
            return (String(localized: "已锁定该目标及关联记录"), String(localized: "目标"))
        }
        guard let scope else {
            return (String(localized: "已确定范围：全生活记录综合分析"), nil)
        }
        let domainDisplay: [String: (full: String, short: String)] = [
            "finance": (String(localized: "消费与收支"), String(localized: "财务")),
            "habit": (String(localized: "习惯打卡"), String(localized: "习惯")),
            "health": (String(localized: "健康与睡眠"), String(localized: "健康")),
            "task": (String(localized: "任务与待办"), String(localized: "任务")),
            "thought": (String(localized: "想法与记录"), String(localized: "想法")),
            "goal": (String(localized: "目标进度"), String(localized: "目标")),
        ]
        if scope.mode == "single", let only = scope.domains.first?.lowercased() {
            let names = domainDisplay[only] ?? (only, only)
            return (String(localized: "已确定范围：仅读取\(names.full)"), names.short)
        }
        if scope.mode == "multi", !scope.domains.isEmpty {
            let joined = scope.domains
                .map { domainDisplay[$0.lowercased()]?.full ?? $0 }
                .joined(separator: "、")
            return (String(localized: "已确定范围：\(joined)（跨域分析）"), nil)
        }
        return (String(localized: "已确定范围：全生活记录综合分析"), nil)
    }
}
