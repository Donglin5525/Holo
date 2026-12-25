//
//  ThoughtCategoryBriefMaintainer.swift
//  Holo
//
//  归档类别理解维护者（2026-10-12 主题双通道·零打扰）
//
//  挂语义管线谷时段心跳（与 embed/relate/discovery 同节拍，每拍最多维护一个主题）：
//  · 起草：classification 主题无 brief 且有效成员 ≥5 → 零问起草（宁可不启用，不猜）；
//  · 精化：brief 存在且（新增移出 或 成员较上一版 +5）且距上版 ≥12h → 攒批精化；
//  · 接管：topic.categoryDefinition 非空（用户写过定义）→ 永不维护，用户的话优先。
//  brief 只存本机语义库；升版进关联重评指纹（Verifier 拼接 brief 版本键）。
//
//  失败治理（B3，2026-12-19）：此前「每拍选标题序第一个符合条件的主题」，该主题的请求
//  稳定 400 时每拍重发、后面的主题永远轮不到——线上七天 7,208 次请求零成功的直接来源。
//  现在选主题前先过 ThoughtMaintenanceGate：本地就不合规的不出网；同一份输入被确定性
//  拒绝后不再外发；临时性失败只推迟到明确时刻；并在候选里轮转，单个主题堵不住其余主题。
//

import CoreData
import Foundation
import OSLog

nonisolated final class ThoughtCategoryBriefMaintainer: @unchecked Sendable {

    static let shared = ThoughtCategoryBriefMaintainer()
    private init() {}

    private let logger = Logger(subsystem: "com.holo.Holo", category: "ThoughtCategoryBrief")
    /// 在途保护：心跳与手动加速同时到达时，同一时刻只放行一个维护
    private let singleFlight = ThoughtSingleFlightGate()

    /// 起草门槛：有效成员不足时类别判定退化为「标题+用户确认代表例」，不猜定义
    static let draftMinMembers = 5
    /// 精化门槛：成员较上一版基数的增量
    static let refineMemberDelta = 5
    /// 同一主题两次精化的最小间隔（小时）
    static let refineMinIntervalHours: Double = 12
    /// 单次请求成员样本上限（与后端契约一致）
    static let memberSampleLimit = 10
    /// 单次请求移出反证上限
    static let removalSampleLimit = 3

    struct MaintenanceNeed {
        enum Mode: String { case draft, refine }
        let mode: Mode
        let topicID: UUID
        let title: String
        let userDefinition: String?
        let members: [(ref: String, text: String, source: String)]
        let removals: [(ref: String, text: String)]
        let totalMemberCount: Int
        let totalRemovalCount: Int
        /// 实际规范化后的证据摘要（失败记忆据此识别「同一份输入」）
        var inputDigest: String = ""
    }

    /// 每个节拍最多维护一个主题；任何失败都不阻塞队列其他工作。
    /// 失败按类别记忆（见 ThoughtMaintenanceGate）：确定性错误不再重发同一份输入，临时性失败推迟到明确时刻。
    func process(store: ThoughtSemanticStore, gate supplied: ThoughtMaintenanceGate? = nil) async {
        let gate = supplied ?? store.maintenanceGate
        guard !gate.isPaused(.brief) else { return }
        // 已有维护在跑（心跳与手动加速同时到达）：直接返回，不排队
        guard let leave = singleFlight.enter() else { return }
        defer { leave() }

        let granted = await MainActor.run { HoloAIDataProcessingConsent.shared.isGranted }
        let relationOn = await MainActor.run { ThoughtSemanticFeatureFlags.relation != .off }
        guard granted, relationOn else { return }
        let generation = await MainActor.run { ThoughtSemanticFeatureFlags.consentGeneration }
        guard let need = await pickNeed(store: store, gate: gate) else { return }
        do {
            let record = try await store.loadCategoryBrief(topicID: need.topicID)
            let topicID = need.topicID
            let saved = try await ThoughtCategoryBriefClient.refreshBrief(
                topicID: need.topicID,
                record: record,
                title: need.title,
                userDefinition: need.userDefinition,
                members: need.members,
                removals: need.removals,
                totalMemberCount: need.totalMemberCount,
                totalRemovalCount: need.totalRemovalCount,
                provider: HoloBackendAIProvider(),
                store: store,
                beforePersist: {
                    // 落库前再核对：请求期间用户撤销了授权、换了授权代次，或亲手写了定义（接管），
                    // 这次的结果不再落库——用户的话优先，旧回调作废
                    let stillAuthorized = await MainActor.run {
                        ThoughtSemanticFeatureFlags.consentGeneration == generation
                            && HoloAIDataProcessingConsent.shared.isGranted
                    }
                    guard stillAuthorized else { return false }
                    let context = CoreDataStack.shared.newBackgroundContext()
                    // 主题已删除，或用户已亲手写了定义：都不再落库
                    return await context.perform {
                        guard let topic = Topic.resolveValid(id: topicID, in: context) else { return false }
                        return topic.categoryDefinition?.isEmpty ?? true
                    }
                })
            gate.recordSuccess(topicID: need.topicID)
            logger.notice("类别理解已维护 mode=\(need.mode.rawValue, privacy: .public) topic=\(need.topicID.uuidString, privacy: .public) v\(saved.version)")
        } catch {
            guard !gate.pauseIfLimited(error, bucket: .brief) else { return }
            let outcome = Self.outcome(of: error, now: Date())
            if let until = outcome.deferredUntil {
                gate.recordDeferred(topicID: need.topicID, digest: need.inputDigest, reason: outcome.reason, until: until)
            } else {
                gate.recordRejected(topicID: need.topicID, digest: need.inputDigest, reason: outcome.reason)
            }
            // 只记固定枚举原因，不记 error.localizedDescription（可能拼入请求内容）
            logger.error("类别理解维护未完成 reason=\(outcome.reason, privacy: .public)")
        }
    }

    /// 失败分类：确定性输入错误 → 同一输入不再外发；临时性失败 → 推迟到明确时刻。
    /// 原因是固定枚举，可安全落日志。
    static func outcome(of error: Error, now: Date) -> (reason: String, deferredUntil: Date?) {
        switch error as? APIError {
        case .httpError(let status, _) where [400, 413, 422].contains(status):
            return ("server:\(status)", nil)
        case .httpError(let status, _):
            return ("deferred:http_\(status)", now.addingTimeInterval(15 * 60))
        case .rateLimited:
            return ("deferred:rate_limited", now.addingTimeInterval(60 * 60))
        case .thoughtRateLimited(let code, let reason, let scope, let resetAt, _):
            // 服务端给了恢复时间就等到那一刻；没给则按已知桶回退，有界
            let until = now.addingTimeInterval(ThoughtSemanticRetryPolicy.waitLimitDelay(
                code: code, reason: reason, scope: scope, resetAt: resetAt, attempt: 1, now: now))
            return ("deferred:\(code)", until)
        case .backendError(_, let code, _, _) where code == "MODEL_OUTPUT_INVALID" || code == "EMPTY_MODEL_RESPONSE":
            // 服务端已对该证据进入 24 小时冷却，客户端同步推迟
            return ("deferred:model_output_invalid", now.addingTimeInterval(24 * 3600))
        case .backendError(let status, _, _, _):
            return ("deferred:http_\(status)", now.addingTimeInterval(15 * 60))
        default:
            break
        }
        if case ThoughtCategoryBriefClient.BriefError.contractViolation = error {
            return ("deferred:contract_violation", now.addingTimeInterval(6 * 3600))
        }
        if case ThoughtCategoryBriefClient.BriefError.contextChanged = error {
            // 用户改了定义或撤销了授权：不算失败、不记为拒绝；条件恢复后下一拍可再试
            return ("cancelled:context_changed", now.addingTimeInterval(15 * 60))
        }
        // 网络中断、超时、其他：短冷却后可再试
        return ("deferred:transient", now.addingTimeInterval(15 * 60))
    }

    /// 选一个需要维护的主题。先在候选里轮转（上一拍处理过的排到最后），
    /// 再对每个候选过本地边界与失败记忆，返回第一个「现在值得尝试」的。
    private func pickNeed(store: ThoughtSemanticStore, gate: ThoughtMaintenanceGate) async -> MaintenanceNeed? {
        let context = CoreDataStack.shared.newBackgroundContext()
        let candidates: [(id: UUID, title: String, userDefinition: String?)] = await context.perform {
            let request = Topic.fetchRequest()
            request.predicate = NSPredicate(format: "deletedAt == nil")
            let rows = Topic.resolveValidRows((try? context.fetch(request)) ?? [])
            return rows.filter(\.isClassificationTopic)
                .sorted { $0.title < $1.title }
                .map { ($0.id, $0.title, $0.categoryDefinition) }
        }
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for topicID in gate.orderForSweep(candidates: candidates.map(\.id)) {
            guard let topic = byID[topicID] else { continue }
            // 用户接管：写过定义的主题 AI 不再维护
            if let userDef = topic.userDefinition, !userDef.isEmpty { continue }
            guard let evidence = await gatherEvidence(topicID: topic.id, context: context) else { continue }
            let brief = try? await store.loadCategoryBrief(topicID: topic.id)
            let mode: MaintenanceNeed.Mode
            if let brief {
                let hoursSince = Date().timeIntervalSince(brief.updatedAt) / 3600
                let memberDelta = evidence.totalMemberCount - brief.basisMemberCount
                let removalDelta = evidence.totalRemovalCount - brief.basisRemovalCount
                guard hoursSince >= Self.refineMinIntervalHours,
                      removalDelta > 0 || memberDelta >= Self.refineMemberDelta else { continue }
                mode = .refine
            } else {
                guard evidence.totalMemberCount >= Self.draftMinMembers else { continue }
                mode = .draft
            }
            // 本地边界：不合规的输入不出网，原因记入失败记忆（证据或规则变化后重新判定一次）
            let built = ThoughtCategoryBriefClient.buildRequest(
                title: topic.title, userDefinition: nil, currentBrief: brief?.definition,
                members: evidence.members, removals: evidence.removals)
            guard let request = built.request else {
                _ = gate.shouldAttempt(
                    topicID: topic.id,
                    digest: ThoughtCategoryBriefClient.evidenceDigest(
                        title: topic.title, userDefinition: nil, currentBrief: brief?.definition,
                        members: evidence.members, removals: evidence.removals),
                    localViolation: built.violation ?? "unknown")
                continue
            }
            // 失败记忆：同一份输入被确定性拒绝后不再外发；未到推迟时刻的不外发
            let digest = ThoughtCategoryBriefClient.inputDigest(of: request)
            guard gate.shouldAttempt(topicID: topic.id, digest: digest) else { continue }
            gate.noteHandled(topic.id)
            return MaintenanceNeed(mode: mode, topicID: topic.id, title: topic.title,
                                   userDefinition: nil,
                                   members: request.members.map { ($0.ref, $0.text, $0.source) },
                                   removals: request.removals.map { ($0.ref, $0.text) },
                                   totalMemberCount: evidence.totalMemberCount,
                                   totalRemovalCount: evidence.totalRemovalCount,
                                   inputDigest: digest)
        }
        return nil
    }

    private typealias Evidence = (members: [(ref: String, text: String, source: String)],
                                  removals: [(ref: String, text: String)],
                                  totalMemberCount: Int,
                                  totalRemovalCount: Int)

    /// 证据采集：有效成员（用户确认优先取样）+ 用户移出反证（最近优先）。
    private func gatherEvidence(topicID: UUID, context: NSManagedObjectContext) async -> Evidence? {
        await context.perform {
            guard let topic = Topic.resolveValid(id: topicID, in: context) else { return nil }
            let memberRequest = Thought.fetchRequest()
            // 成员样本正文会上传：排除「不参与 AI」标签的想法
            memberRequest.predicate = ThoughtAIAudience.aiVisible(
                NSPredicate(format: "deletedAt == nil AND isArchived == NO AND ANY topicLinks.topic.id == %@", topicID as CVarArg))
            let members = ((try? context.fetch(memberRequest)) ?? []).filter {
                ThoughtTopicLinkProjection.isEffectiveMember($0, of: topic)
            }
            let ordered = members.sorted {
                let sa = ThoughtTopicLinkProjection.categorySampleRank(of: $0, in: topic)
                let sb = ThoughtTopicLinkProjection.categorySampleRank(of: $1, in: topic)
                if sa != sb { return sa < sb }
                return $0.updatedAt > $1.updatedAt
            }
            let memberSamples = ordered.prefix(Self.memberSampleLimit).compactMap { thought -> (String, String, String)? in
                let text = ThoughtSemanticText.prefix(ThoughtIndexV2Policy.redactedText(forUpload: thought.content), maxUTF16: 240)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let source: String
                switch ThoughtTopicLinkProjection.membershipSource(of: thought, in: topic) {
                case .user: source = "user"
                case .ai: source = "ai"
                case .legacy: source = "legacy"
                case nil: return nil
                }
                return (thought.id.uuidString, text, source)
            }
            // 用户移出反证：rejected 墓碑链接的想法（正文仍在库），最近优先
            let removalRequest = ThoughtTopicLink.fetchRequest()
            removalRequest.predicate = NSPredicate(format: "topic.id == %@ AND state == %@", topicID as CVarArg, "rejected")
            removalRequest.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
            let rejectedLinks = (try? context.fetch(removalRequest)) ?? []
            var removalSamples: [(String, String)] = []
            for link in rejectedLinks {
                // 移出反证同样上传正文：历史 rejected 的想法若已带排除标签，不再外泄
                guard let thought = link.thought, !thought.isSoftDeleted,
                      !ThoughtAIAudience.isExcluded(thought) else { continue }
                let content = thought.content as String?
                guard let content, !content.isEmpty else { continue }
                let text = ThoughtSemanticText.prefix(ThoughtIndexV2Policy.redactedText(forUpload: content), maxUTF16: 240)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                removalSamples.append((thought.id.uuidString, text))
                if removalSamples.count >= Self.removalSampleLimit { break }
            }
            return Evidence(members: memberSamples, removals: removalSamples,
                            totalMemberCount: members.count,
                            totalRemovalCount: rejectedLinks.count)
        }
    }
}
