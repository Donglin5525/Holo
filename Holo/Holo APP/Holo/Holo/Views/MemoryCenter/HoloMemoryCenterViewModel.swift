//
//  HoloMemoryCenterViewModel.swift
//  Holo
//
//  「Holo 记忆」管理主页 ViewModel（方案 §3.2 M01 / §11.1）
//
//  只发送管理意图并展示结果：查询、筛选、分段切换；不判定权限——
//  桶/分组/可用操作的唯一口径是 HoloMemoryManagementProjection，
//  本类只把查询契约（ListQuery）套到快照上。
//

import Combine
import Foundation
import SwiftUI

@MainActor
final class HoloMemoryCenterViewModel: ObservableObject {

    // MARK: - 状态（§4.5：失败不得伪装成「0 条」假空态）

    enum LoadState: Equatable {
        case loading
        case loaded(HoloMemoryManagementSnapshot)
        case failed
    }

    /// 分段（减法原型 ①②）：已记住 / 值得确认。搜索与筛选始终作用于已记住列表。
    enum BucketSelection: Equatable {
        case remembered
        case worthConfirming
    }

    enum TimeFilter: String, CaseIterable, Identifiable {
        case all
        case recent
        case longTerm

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return "时间"
            case .recent: return "近期"
            case .longTerm: return "长期"
            }
        }

        var timeGroup: HoloMemoryManagementTimeGroup? {
            switch self {
            case .all: return nil
            case .recent: return .recent
            case .longTerm: return .longTerm
            }
        }
    }

    enum OriginFilter: String, CaseIterable, Identifiable {
        case all
        case userConfirmed
        case userCorrected
        case userAdded
        case autoFormed

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return "形成方式"
            case .userConfirmed: return "你确认过"
            case .userCorrected: return "你纠正过"
            case .userAdded: return "你添加"
            case .autoFormed: return "Holo 推断"
            }
        }

        var origin: HoloMemoryManagementOrigin? {
            switch self {
            case .all: return nil
            case .userConfirmed: return .userConfirmed
            case .userCorrected: return .userCorrected
            case .userAdded: return .userAdded
            case .autoFormed: return .autoFormed
            }
        }
    }

    @Published private(set) var state: LoadState = .loading
    @Published var selectedBucket: BucketSelection = .remembered
    @Published var searchText: String = ""
    @Published var timeFilter: TimeFilter = .all
    @Published var originFilter: OriginFilter = .all
    @Published var domainFilter: HoloMemoryDomain?

    // MARK: - 列表行元数据（四类分组 + 一行来源灰字，减法原型 ①）

    /// 单行的展示元数据：分组 + 灰字（从记录投影，列表不再挂彩色胶囊）。
    struct HoloMemoryListRowMeta: Equatable {
        let group: HoloMemoryListGroup
        let subline: String
    }

    @Published private(set) var rowMetaByRecordID: [String: HoloMemoryListRowMeta] = [:]

    /// 四类分组下的已记住行（空分组隐藏；顺序 = 偏好与约束/当前关注/重要经历/生活规律）。
    struct RememberedGroup: Identifiable, Equatable {
        let group: HoloMemoryListGroup
        let rows: [HoloMemoryManagementProjection]
        var id: Int { group.rawValue }
    }

    var rememberedGroups: [RememberedGroup] {
        let rows = currentRows
        var byGroup: [HoloMemoryListGroup: [HoloMemoryManagementProjection]] = [:]
        for row in rows {
            let meta = rowMetaByRecordID[row.recordID]
            byGroup[meta?.group ?? .focus, default: []].append(row)
        }
        return HoloMemoryListGroup.allCases.compactMap { group in
            guard let rows = byGroup[group], !rows.isEmpty else { return nil }
            return RememberedGroup(group: group, rows: rows)
        }
    }

    // MARK: - 操作回执（§5.1：行内回执 + 撤销；保存成功才展示成功）

    struct ActionReceipt: Identifiable, Equatable {
        /// 回执来源账本：撤销必须回到记账的那本（11-05 挑刺 P0#3：
        /// 知识层确认的回执曾被派给用户控制服务撤销，ID 体系对不上必失败）
        enum Source: Equatable {
            /// 知识层（HoloKnowledgeControlService）：按 propositionID+语义指纹+因果操作集撤销
            case knowledge
            /// 用户控制层（HoloMemoryUserControlService）：按 recordID+内容版本撤销
            case userControl
        }

        let id = UUID()
        let recordID: String
        let text: String
        let operationID: String
        let contentVersionAfterApply: Int
        let source: Source
        /// 知识层撤销所需：发起时绑定的语义指纹与见过的操作集（userControl 侧为 nil/空）
        let expectedSemanticDigest: String?
        let knownOperationIDs: Set<String>

        init(
            recordID: String,
            text: String,
            operationID: String,
            contentVersionAfterApply: Int,
            source: Source,
            expectedSemanticDigest: String? = nil,
            knownOperationIDs: Set<String> = []
        ) {
            self.recordID = recordID
            self.text = text
            self.operationID = operationID
            self.contentVersionAfterApply = contentVersionAfterApply
            self.source = source
            self.expectedSemanticDigest = expectedSemanticDigest
            self.knownOperationIDs = knownOperationIDs
        }
    }

    @Published var receipt: ActionReceipt?
    /// 非成功路径的行内提示（冲突/被拒/落库失败；条目与草稿不动，§2.3）。
    @Published var actionNotice: String?

    // MARK: - 值得确认（v2.2 §5：推荐区一次最多 3 条；成熟候选可主动查看全部；不展示半成品数量）

    @Published private(set) var worthConfirming: [HoloResolvedKnowledge] = []
    @Published var showsAllWorthConfirming = false

    nonisolated static let worthConfirmingRecommendationLimit = 3

    /// 推荐区：排除冷却中的（暂不处理 30 天仍可在「全部」里主动查到），按新增信息排序。
    var recommendedWorthConfirming: [HoloResolvedKnowledge] {
        let now = Date()
        let active = worthConfirming.filter { ($0.cooldownUntil ?? .distantPast) <= now }
        return Array(active.prefix(Self.worthConfirmingRecommendationLimit))
    }

    /// 已确认的知识理解（规律确认、发现保存等知识层条目；无记录载体，
    /// 单独成组展示在「已记住」顶部，否则确认完即消失——2026-11-01 补件）。
    @Published private(set) var confirmedKnowledge: [HoloResolvedKnowledge] = []

    /// 主列表展示的已确认理解（2026-11-20 B 方案：自动过滤旧版浅层算术/习惯复述，不物理删除）。
    var activeConfirmedKnowledge: [HoloResolvedKnowledge] {
        confirmedKnowledge.filter { !HoloLifeFeatureDistiller.isLegacyShallowTemplate($0.displayText) }
    }

    /// 自动收纳折叠的旧版统计类确认记录（可逆查看，不挤占主界面）。
    var foldedLegacyConfirmedKnowledge: [HoloResolvedKnowledge] {
        confirmedKnowledge.filter { HoloLifeFeatureDistiller.isLegacyShallowTemplate($0.displayText) }
    }

    var hasMoreWorthConfirming: Bool {
        worthConfirming.count > recommendedWorthConfirming.count
    }

    /// 知识层控制入口（来自页面上的具体条目）：语义指纹与因果操作集由条目解析。
    @MainActor
    func performKnowledge(
        _ action: HoloKnowledgeControlAction,
        on knowledge: HoloResolvedKnowledge
    ) async {
        let digest = knowledge.proposedRevision?.semanticDigest ?? knowledge.currentRevision?.semanticDigest
        await performKnowledge(
            action,
            propositionID: knowledge.propositionID,
            expectedSemanticDigest: digest,
            knownOperationIDs: knowledge.restrictingOperationIDs
        )
    }

    /// 知识层控制核心：确认绑定当前语义指纹；保存成功才回执；撤销按回执里的因果输入重放。
    @MainActor
    func performKnowledge(
        _ action: HoloKnowledgeControlAction,
        propositionID: String,
        expectedSemanticDigest: String?,
        knownOperationIDs: Set<String>
    ) async {
        let isUndo: Bool = { if case .undo = action { return true }; return false }()
        do {
            let repository = try await HoloMemoryRuntime.shared.repository()
            let service = HoloKnowledgeControlService(repository: repository)
            let request = HoloKnowledgeControlRequest(
                propositionID: propositionID,
                expectedSemanticDigest: expectedSemanticDigest,
                knownOperationIDs: knownOperationIDs,
                action: action,
                entry: "memoryCenter"
            )
            let outcome = try await service.apply(request)
            switch outcome {
            case .applied(_, let undoableID):
                if isUndo {
                    // 撤销成功：回执横幅完成使命，清掉（刷新后条目回到原状态）
                    self.receipt = nil
                } else if let undoableID {
                    receipt = ActionReceipt(
                        recordID: propositionID,
                        text: knowledgeReceiptText(for: action),
                        operationID: undoableID,
                        contentVersionAfterApply: 0,
                        source: .knowledge,
                        // 撤销需要发起时的因果输入：语义指纹与见过的操作集
                        expectedSemanticDigest: expectedSemanticDigest,
                        knownOperationIDs: knownOperationIDs
                    )
                }
                await load()
            case .alreadyApplied:
                if isUndo { self.receipt = nil }
                await load()
            case .conflict:
                actionNotice = isUndo
                    ? "这条理解刚刚有过新变化，撤销没有执行；稍后再试。"
                    : "这条理解刚有更新，先看看最新版本再操作。"
            case .notFound:
                actionNotice = "这条理解已不存在，列表已刷新。"
                self.receipt = nil
                await load()
            case .notAllowed(let reason):
                actionNotice = reason == "notMature" ? "这条观察还没有达到可确认的证据门槛。" : "这个操作在这里不适用。"
            case .persistenceFailed:
                actionNotice = "保存没成功，内容没丢，稍后再试。"
            }
        } catch {
            NSLog("[HoloMemoryCenter] 知识操作异常: \(String(describing: error))")
            actionNotice = isUndo
                ? "这次撤销没成功，记录没有变化，稍后再试。"
                : "暂时没做成，稍后再试一次。"
        }
    }

    private func knowledgeReceiptText(for action: HoloKnowledgeControlAction) -> String {
        switch action {
        case .confirm: return "已记住 · 相关回答会参考这条理解"
        case .correct: return "已改好 · 回答将使用你的说法"
        case .markInaccurate: return "已标记不准确 · 不再用于回答"
        case .narrowScope: return "已标记现在不适用 · 保留历史"
        case .disable: return "已停用 · 不再影响回答"
        case .restore: return "已重新启用"
        case .deferCooldown: return "先放着 · 30 天内不再主动提"
        case .forget, .undo: return "已完成"
        }
    }

    private var controlService: HoloMemoryUserControlService?

    /// 供详情/编辑页复用同一服务实例（同一账本与仓库）。
    func makeControlService() async throws -> HoloMemoryUserControlService {
        if let controlService { return controlService }
        let repository = try await HoloMemoryRuntime.shared.repository()
        let controller = try await HoloMemoryRuntime.shared.persistenceController()
        let service = HoloMemoryUserControlService(
            repository: repository,
            eventStore: HoloMemoryControlEventStore(controller: controller)
        )
        controlService = service
        return service
    }

    // MARK: - 操作执行（预检→事务→回执/提示→刷新）

    @MainActor
    func perform(
        _ action: HoloMemoryUserControlAction,
        on projection: HoloMemoryManagementProjection
    ) async {
        do {
            let service = try await makeControlService()
            // 先收敛崩溃残留，保证账本与记录一致。
            _ = try await service.reconcileOutstanding()
            let request = HoloMemoryUserControlRequest(
                operationID: "op-\(UUID().uuidString)",
                recordID: projection.recordID,
                expectedContentVersion: projection.contentVersion,
                action: action,
                issuedAt: Date()
            )
            let outcome = try await service.apply(request, projection: projection)
            await handle(outcome, action: action, projection: projection)
        } catch {
            NSLog("[HoloMemoryCenter] 操作异常: \(String(describing: error))")
            actionNotice = "暂时没做成，稍后再试一次。"
        }
    }

    /// 撤销回执对应的那笔操作。谁记账谁撤销：知识层回执走知识层服务
    /// （带发起时的语义指纹与因果操作集），用户控制回执走内容版本预检（11-05 挑刺 P0#3）。
    @MainActor
    func undoReceipt() async {
        guard let receipt = receipt else { return }
        switch receipt.source {
        case .knowledge:
            await performKnowledge(
                .undo(targetOperationID: receipt.operationID),
                propositionID: receipt.recordID,
                expectedSemanticDigest: receipt.expectedSemanticDigest,
                knownOperationIDs: receipt.knownOperationIDs
            )
        case .userControl:
            await undoUserControlReceipt(receipt)
        }
    }

    /// 用户控制层回执撤销（原链路：版本预检 + 事件账本撤销）。
    @MainActor
    private func undoUserControlReceipt(_ receipt: ActionReceipt) async {
        do {
            let service = try await makeControlService()
            let request = HoloMemoryUserControlRequest(
                operationID: "op-undo-\(UUID().uuidString)",
                recordID: receipt.recordID,
                expectedContentVersion: receipt.contentVersionAfterApply,
                action: .undo(operationID: receipt.operationID),
                issuedAt: Date()
            )
            let outcome = try await service.apply(request, projection: nil)
            self.receipt = nil
            if outcome.isSuccess {
                await load()
            } else {
                actionNotice = noticeText(for: outcome)
                await load()
            }
        } catch {
            actionNotice = "这次撤销没成功，记录没有变化，稍后再试。"
        }
    }

    @MainActor
    private func handle(
        _ outcome: HoloMemoryUserControlOutcome,
        action: HoloMemoryUserControlAction,
        projection: HoloMemoryManagementProjection
    ) async {
        switch outcome {
        case .applied(let newVersion, let undoableID):
            // P0-7 MEM-006：记忆中心 UI 手动遗忘/停用/标错/过时/更正，统一走 HoloAILifecycleInvalidator 同步清理 PortraitStore 与今日简报缓存
            switch action {
            case .forget, .disable, .markInaccurate, .markOutdated, .correct:
                HoloAILifecycleInvalidator.onMemoryUserControlled(
                    summary: projection.displayText,
                    subjectKey: projection.recordID,
                    reason: "记忆中心手动\(action)"
                )
            default:
                break
            }
            if let undoableID, action != .forget {
                receipt = ActionReceipt(
                    recordID: projection.recordID,
                    text: receiptText(for: action),
                    operationID: undoableID,
                    contentVersionAfterApply: newVersion,
                    source: .userControl
                )
            }
            await load()
        case .alreadyApplied:
            await load()
        default:
            // 冲突/被拒/失败：条目与状态不动，给可读解释（§2.3）。
            actionNotice = noticeText(for: outcome)
        }
    }

    private func receiptText(for action: HoloMemoryUserControlAction) -> String {
        switch action {
        case .confirm: return "已确认 · 相关回答会参考这条信息"
        case .correct: return "已改好 · 回答将使用新的说法"
        case .markOutdated: return "已标记过时 · 移入过去的记忆"
        case .markInaccurate: return "已标记不准确 · 不再用于回答"
        case .disable: return "已停用 · 不再影响回答"
        case .restore: return "已重新启用 · 重新校验通过后生效"
        case .forget, .undo: return "已完成"
        }
    }

    private func noticeText(for outcome: HoloMemoryUserControlOutcome) -> String {
        switch outcome {
        case .conflict:
            return "这条记忆已有新修改，先看看最新版本再操作。"
        case .notFound:
            return "这条记忆已不存在，列表已刷新。"
        case .notAllowed(let reason):
            switch reason {
            case .sourceInvalid: return "原记录已删除，这条理解不能这样确认——可改为重新核对。"
            case .prohibitedInference: return "这类推断不支持这样操作。"
            case .unknownDecisionVersion: return "这条记忆的数据版本暂不认识，先不动它。"
            case .recordRemoved: return "这条记忆已被删除。"
            case .actionNotAvailable: return "这个操作在这里不适用。"
            }
        case .persistenceFailed:
            return "保存没成功，内容没丢，稍后再试。"
        case .applied, .alreadyApplied:
            return ""
        }
    }

    /// 供空态区分「自动形成开启/关闭」两种解释（§4.5）；不改设置。
    let automaticMemoryEnabled: Bool
    /// 顶栏「已保存，当前不用于回答」提示的依据（§7.1）。
    let answeringEnabled: Bool

    private let settings: HoloMemorySettings

    /// 内存快照缓存（2026-11-20 秒开优化：Stale-While-Revalidate，再次进入记忆页 0ms 首帧直出，后台静默刷新）。
    private struct CachedPayload {
        let snapshot: HoloMemoryManagementSnapshot
        let worthConfirming: [HoloResolvedKnowledge]
        let confirmedKnowledge: [HoloResolvedKnowledge]
        let rowMetaByRecordID: [String: HoloMemoryListRowMeta]
    }
    private static var memoryCache: CachedPayload?

    /// 后台完整核验任务句柄（防并发重复核验）。
    private var backgroundVerifyTask: Task<Void, Never>?

    /// 冷启动预热记忆中心快照缓存（2026-11-20 秒开根治：App 启动后后台预热，首次点进「Holo 记忆」即 0ms 首帧直出）。
    static func prewarmIfNeeded() async {
        guard memoryCache == nil else { return }
        let settings = HoloMemorySettings.shared
        do {
            let repository = try await HoloMemoryRuntime.shared.repository()
            let fastService = HoloMemoryManagementReadService(
                repository: repository,
                sourceVerifier: HoloMemoryUnknownSourceVerifier()
            )
            async let snapshotTask = fastService.loadSnapshot(
                answeringEnabled: settings.memoryAssistedAnsweringEnabled
            )
            async let resolvedTask = repository.resolvedKnowledgeAll(now: Date())
            let (snapshot, resolved) = try await (snapshotTask, resolvedTask)
            let recordsByID = snapshot.recordsByID
            let nextWorthConfirming = resolved
                .filter {
                    $0.decision == .worthConfirming
                        || Self.isPromotedUnderstandingCandidate($0, recordsByID: recordsByID)
                }
                .sorted { $0.lastUpdatedAt > $1.lastUpdatedAt }
            let nextConfirmed = resolved
                .filter { $0.decision == .confirmedValid }
                .sorted { $0.lastUpdatedAt > $1.lastUpdatedAt }
            let nextRowMeta = Dictionary(
                snapshot.projections.compactMap { projection -> (String, HoloMemoryListRowMeta)? in
                    guard let record = recordsByID[projection.recordID] else { return nil }
                    return (projection.recordID, HoloMemoryListRowMeta(
                        group: HoloMemoryListGroup.group(for: record),
                        subline: HoloMemorySourceLine.listSubline(origin: projection.originLabel, record: record)
                    ))
                },
                uniquingKeysWith: { first, _ in first }
            )
            memoryCache = CachedPayload(
                snapshot: snapshot,
                worthConfirming: nextWorthConfirming,
                confirmedKnowledge: nextConfirmed,
                rowMetaByRecordID: nextRowMeta
            )
        } catch {
            NSLog("[HoloMemoryCenter] 冷启动预热忽略异常: \(String(describing: error))")
        }
    }

    init(settings: HoloMemorySettings? = nil) {
        let settings = settings ?? .shared
        self.settings = settings
        self.automaticMemoryEnabled = settings.automaticMemoryEnabled
        self.answeringEnabled = settings.memoryAssistedAnsweringEnabled
        if let cached = Self.memoryCache {
            self.worthConfirming = cached.worthConfirming
            self.confirmedKnowledge = cached.confirmedKnowledge
            self.rowMetaByRecordID = cached.rowMetaByRecordID
            self.state = .loaded(cached.snapshot)
        }
    }

    // MARK: - 读取（不触发萃取、不产生模型调用）

    func load() async {
        // 已有缓存或已加载态时绝不回退到全屏 loading 菊花，保证秒开体验。
        if case .loaded = state {
            // 保持当前画面静默刷新
        } else {
            state = .loading
        }
        do {
            let repository = try await HoloMemoryRuntime.shared.repository()

            // 阶段一（极速首帧）：先用无 CoreData 逐条核验的快路径并发读快照与知识决议，
            // 避免首次进页被重型来源核验卡 3–5 秒。
            let fastService = HoloMemoryManagementReadService(
                repository: repository,
                sourceVerifier: HoloMemoryUnknownSourceVerifier()
            )
            async let fastSnapshotTask = fastService.loadSnapshot(
                answeringEnabled: settings.memoryAssistedAnsweringEnabled
            )
            async let resolvedTask = repository.resolvedKnowledgeAll(now: Date())
            let (fastSnapshot, resolved) = try await (fastSnapshotTask, resolvedTask)
            applyLoaded(snapshot: fastSnapshot, resolved: resolved)

            // 阶段二（后台静默核验）：补跑崩溃残留收敛 + 真实来源可用性核验，不阻塞首帧。
            backgroundVerifyTask?.cancel()
            backgroundVerifyTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let warmupService = try await self.makeControlService()
                    _ = try await warmupService.reconcileOutstanding()
                    guard !Task.isCancelled else { return }
                    let verifier = HoloKnowledgeCoreDataSourceVerifier(
                        businessContainer: CoreDataStack.shared.persistentContainer
                    )
                    let fullService = HoloMemoryManagementReadService(
                        repository: repository,
                        sourceVerifier: HoloKnowledgeSourceAvailabilityBridge(verifier: verifier)
                    )
                    let verifiedSnapshot = try await fullService.loadSnapshot(
                        answeringEnabled: self.settings.memoryAssistedAnsweringEnabled
                    )
                    let refreshedResolved = try await repository.resolvedKnowledgeAll(now: Date())
                    guard !Task.isCancelled else { return }
                    self.applyLoaded(snapshot: verifiedSnapshot, resolved: refreshedResolved)
                } catch {
                    NSLog("[HoloMemoryCenter] 后台核验刷新忽略异常: \(String(describing: error))")
                }
            }
        } catch {
            // 已有缓存时不覆盖为失败态，避免偶发抖动白屏。
            if case .loaded = state {
                NSLog("[HoloMemoryCenter] 静默刷新失败（保留缓存）: \(String(describing: error))")
            } else {
                NSLog("[HoloMemoryCenter] 加载失败: \(String(describing: error))")
                state = .failed
            }
        }
    }

    private func applyLoaded(
        snapshot: HoloMemoryManagementSnapshot,
        resolved: [HoloResolvedKnowledge]
    ) {
        let recordsByID = snapshot.recordsByID
        let nextWorthConfirming = resolved
            .filter {
                $0.decision == .worthConfirming
                    || Self.isPromotedUnderstandingCandidate($0, recordsByID: recordsByID)
            }
            .sorted { $0.lastUpdatedAt > $1.lastUpdatedAt }
        let nextConfirmed = resolved
            .filter { $0.decision == .confirmedValid }
            .sorted { $0.lastUpdatedAt > $1.lastUpdatedAt }
        let nextRowMeta = Dictionary(
            snapshot.projections.compactMap { projection -> (String, HoloMemoryListRowMeta)? in
                guard let record = recordsByID[projection.recordID] else { return nil }
                return (projection.recordID, HoloMemoryListRowMeta(
                    group: HoloMemoryListGroup.group(for: record),
                    subline: HoloMemorySourceLine.listSubline(origin: projection.originLabel, record: record)
                ))
            },
            uniquingKeysWith: { first, _ in first }
        )
        worthConfirming = nextWorthConfirming
        confirmedKnowledge = nextConfirmed
        rowMetaByRecordID = nextRowMeta
        state = .loaded(snapshot)
        Self.memoryCache = CachedPayload(
            snapshot: snapshot,
            worthConfirming: nextWorthConfirming,
            confirmedKnowledge: nextConfirmed,
            rowMetaByRecordID: nextRowMeta
        )
    }

    // MARK: - 列表与计数（与快照同一投影）

    private var snapshot: HoloMemoryManagementSnapshot? {
        if case .loaded(let snapshot) = state { return snapshot }
        return nil
    }

    var rememberedCount: Int { snapshot?.summary.remembered ?? 0 }
    var observingCount: Int { snapshot?.summary.observing ?? 0 }

    /// 当前桶的列表行（搜索/筛选取自已记住列表；值得确认分段走知识层卡片）。
    var currentRows: [HoloMemoryManagementProjection] {
        rows(matching: currentQuery())
    }

    /// 搜索/筛选取自已记住列表；默认不含过去与停用（§4.3）。
    private func currentQuery(
        timeGroup: HoloMemoryManagementTimeGroup? = nil
    ) -> HoloMemoryManagementListQuery {
        HoloMemoryManagementListQuery(
            bucket: .remembered,
            timeGroup: timeGroup ?? timeFilter.timeGroup,
            origin: originFilter.origin,
            domain: domainFilter,
            searchText: searchText.isEmpty ? nil : searchText
        )
    }

    private func rows(matching query: HoloMemoryManagementListQuery) -> [HoloMemoryManagementProjection] {
        guard let snapshot else { return [] }
        return snapshot.applying(query)
    }

    /// 筛选无结果与「没有记忆」是两种状态（§4.3）：有快照但列表空 = 筛选无结果。
    var isFilterActive: Bool {
        timeFilter != .all || originFilter != .all || domainFilter != nil || !searchText.isEmpty
    }

    /// 可选领域（动态，来自快照真实数据）。
    var availableDomains: [HoloMemoryDomain] {
        guard let snapshot else { return [] }
        let domains = Set(snapshot.projections.flatMap { snapshot.sourceDomainsByRecordID[$0.recordID] ?? [] })
        return domains.sorted()
    }

    func resetFilters() {
        timeFilter = .all
        originFilter = .all
        domainFilter = nil
        searchText = ""
    }

    /// 影子理解直出晋升的命题走 observed→sourceLinked，知识层决议为 .remembered，
    /// 对应旧记录仍停在 candidate / observeOnly（不在「已记住」分组）。
    /// 将这类待确认的理解命题纳入「值得确认」，由用户确认/否定后再决定是否长期引用。
    private static func isPromotedUnderstandingCandidate(
        _ knowledge: HoloResolvedKnowledge,
        recordsByID: [String: HoloMemoryRecord]
    ) -> Bool {
        guard knowledge.decision == .remembered else { return false }
        let candidateIDs = Set(
            knowledge.legacyAliases
                + (knowledge.proposedRevision?.sourceAliases ?? [])
                + (knowledge.currentRevision?.sourceAliases ?? [])
        )
        return candidateIDs.contains { id in
            guard let record = recordsByID[id] else { return false }
            let isUnderstanding = (record.lastObservationKey?.hasPrefix("understanding-promotion-") == true)
                || (record.personalContext?.v1?.contextID.hasPrefix("understanding-") == true)
            return isUnderstanding && record.state == .candidate && record.userDecision == .none
        }
    }
}

// MARK: - 值得确认统一合并投影（动态画像推测 + 知识库候选）

/// 「值得确认」分页的统一卡片项：两套数据源在同一列表以一致的交互与视觉呈现。
enum HoloMemoryPendingItem: Identifiable, Equatable {
    case portrait(PortraitEntry)
    case knowledge(HoloResolvedKnowledge)

    var id: String {
        switch self {
        case .portrait(let entry): return "portrait:\(entry.key)"
        case .knowledge(let knowledge): return "knowledge:\(knowledge.propositionID)"
        }
    }
}

/// 将动态画像待确认（PortraitStore.inferred）与知识库待确认合并、去重、排序的纯函数。
enum HoloMemoryPendingMerger {
    struct MergedQueue: Equatable {
        let recommendedItems: [HoloMemoryPendingItem]
        let allItems: [HoloMemoryPendingItem]
        let clarification: PortraitClarification?
        /// 与顶部「值得确认 (N)」分段标签一致的去重总计。
        let badgeCount: Int

        var hasMore: Bool {
            allItems.count > recommendedItems.count
        }
    }

    static func merge(
        portraitStore: PortraitStore,
        worthConfirming: [HoloResolvedKnowledge],
        recommendationLimit: Int = HoloMemoryCenterViewModel.worthConfirmingRecommendationLimit,
        now: Date = Date()
    ) -> MergedQueue {
        // 收集知识库已有条目的别名与清洗后文本，避免桥接进知识库的同条画像重复成双卡。
        var knowledgeStatements = Set<String>()
        var knowledgeAliases = Set<String>()
        for knowledge in worthConfirming {
            knowledgeStatements.insert(normalizedStatement(knowledge.displayText))
            knowledgeAliases.formUnion(knowledge.legacyAliases)
            if let proposed = knowledge.proposedRevision {
                knowledgeAliases.formUnion(proposed.sourceAliases)
            }
            if let current = knowledge.currentRevision {
                knowledgeAliases.formUnion(current.sourceAliases)
            }
        }

        let inferredPortraits = portraitStore.entries.values
            .filter { entry in
                guard entry.confidence == .inferred && !entry.isUserConfirmed else { return false }
                if knowledgeAliases.contains("portrait-\(entry.key)")
                    || knowledgeAliases.contains("portrait_\(entry.key)") {
                    return false
                }
                if knowledgeStatements.contains(normalizedStatement(entry.statement)) {
                    return false
                }
                return true
            }
            .sorted { lhs, rhs in
                let lhsPriority = lhs.dimension == .crossDomainInsight ? 0 : 1
                let rhsPriority = rhs.dimension == .crossDomainInsight ? 0 : 1
                if lhsPriority != rhsPriority {
                    return lhsPriority < rhsPriority
                }
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.key < rhs.key
            }

        let activeKnowledge = worthConfirming.filter { ($0.cooldownUntil ?? .distantPast) <= now }
        let cooledKnowledge = worthConfirming.filter { ($0.cooldownUntil ?? .distantPast) > now }

        let activeItems: [HoloMemoryPendingItem] =
            inferredPortraits.map(HoloMemoryPendingItem.portrait)
            + activeKnowledge.map(HoloMemoryPendingItem.knowledge)
        let allItems: [HoloMemoryPendingItem] =
            activeItems
            + cooledKnowledge.map(HoloMemoryPendingItem.knowledge)
        let recommendedItems = Array(activeItems.prefix(max(0, recommendationLimit)))

        let clarification = portraitStore.clarifications.values
            .sorted { $0.createdAt > $1.createdAt }
            .first

        let badgeCount = allItems.count + portraitStore.clarifications.count
        return MergedQueue(
            recommendedItems: recommendedItems,
            allItems: allItems,
            clarification: clarification,
            badgeCount: badgeCount
        )
    }

    static func badgeCount(
        portraitStore: PortraitStore,
        worthConfirming: [HoloResolvedKnowledge],
        now: Date = Date()
    ) -> Int {
        merge(portraitStore: portraitStore, worthConfirming: worthConfirming, now: now).badgeCount
    }

    private static func normalizedStatement(_ text: String) -> String {
        PortraitTextSanitizer.sanitize(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
