//
//  MemoryInsightRepository.swift
//  Holo
//
//  记忆洞察数据仓储层
//  负责洞察记录的查询、保存、状态更新
//

import Foundation
import CoreData
import os.log

/// 记忆洞察数据仓储
final class MemoryInsightRepository {

    private static let logger = Logger(subsystem: "com.holo.app", category: "MemoryInsightRepository")

    private let context: NSManagedObjectContext

    init(context: NSManagedObjectContext = CoreDataStack.shared.viewContext) {
        self.context = context
    }

    // MARK: - Fetch

    /// 查询指定周期的可用洞察（只返回 ready 或 stale）
    /// 按 generatedAt 降序取最新一条
    func fetchInsight(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date
    ) throws -> MemoryInsight? {
        MemoryInsight.fetchAvailable(
            periodType: periodType,
            start: start,
            end: end,
            in: context
        )
    }

    /// 查询指定周期的可用洞察，同时匹配 snapshotHash 和 promptVersion
    func fetchInsight(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date,
        snapshotHash: String,
        promptVersion: Int16
    ) -> MemoryInsight? {
        MemoryInsight.fetchAvailable(
            periodType: periodType,
            start: start,
            end: end,
            in: context,
            snapshotHash: snapshotHash,
            promptVersion: promptVersion
        )
    }

    /// 查询任意状态的洞察（包含 generating/failed）
    func fetchAnyInsight(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date
    ) throws -> MemoryInsight? {
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSPredicate(
            format: "periodType == %@ AND periodStart == %@",
            periodType.rawValue,
            start as CVarArg
        )
        request.sortDescriptors = [NSSortDescriptor(key: "generatedAt", ascending: false)]
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    /// 按 UUID 获取可展示洞察；生成中和失败尝试不会进入用户内容层。
    func fetchAvailableInsight(id: UUID) -> MemoryInsight? {
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "id == %@", id as CVarArg),
            NSPredicate(
                format: "status IN %@",
                [MemoryInsightStatus.ready.rawValue, MemoryInsightStatus.stale.rawValue]
            ),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    /// 获取指定年份的所有月度洞察（ready 状态）
    func fetchMonthlyInsights(for year: Int) -> [MemoryInsight] {
        let calendar = Calendar.current
        guard let yearStart = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let yearEnd = calendar.date(from: DateComponents(year: year, month: 12, day: 31)) else {
            return []
        }

        let request = MemoryInsight.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "periodType == %@ AND periodStart >= %@ AND periodStart <= %@ AND status IN %@",
                MemoryInsightPeriodType.monthly.rawValue,
                yearStart as CVarArg,
                yearEnd as CVarArg,
                [MemoryInsightStatus.ready.rawValue, MemoryInsightStatus.stale.rawValue]
            ),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "periodStart", ascending: true)]

        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 全部可展示洞察（ready / stale，未删除），不限周期类型——报告档案回填用：
    /// 从未被点开过的洞察没有对应聊天消息，报告页签看不到它
    func fetchViewableInsights() -> [MemoryInsight] {
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "status IN %@",
                [MemoryInsightStatus.ready.rawValue, MemoryInsightStatus.stale.rawValue]
            ),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "periodStart", ascending: true)]
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    // MARK: - Save Generating

    /// 生成前保存 generating 状态，同时清理同周期旧的 failed 记录
    func saveGenerating(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date,
        snapshotHash: String,
        observationStage: MemoryInsightObservationStage = .full7d
    ) throws -> MemoryInsight {
        // 清理旧的 failed 记录
        MemoryInsight.cleanupFailed(
            periodType: periodType,
            start: start,
            end: end,
            in: context
        )

        let insight = MemoryInsight.createGenerating(
            in: context,
            periodType: periodType,
            start: start,
            end: end,
            snapshotHash: snapshotHash,
            observationStage: observationStage
        )
        try context.save()
        return insight
    }

    // MARK: - Sweep Abandoned

    /// 生成超时窗口（MemoryInsightService.generationTimeout=70s）+ 缓冲：超过它还停在 generating
    /// 的记录，其生成任务必然已随进程被挂起/杀掉，不会再有人把它收口。
    static let abandonedGeneratingThreshold: TimeInterval = 130

    /// 把「僵尸」生成中记录收口为 failed(abandoned)，返回收口条数。
    /// 生产证据：63 条洞察永远停在 generating（App 被系统挂起时没人收尾）。
    @discardableResult
    func sweepAbandonedGenerating(
        olderThan seconds: TimeInterval = MemoryInsightRepository.abandonedGeneratingThreshold,
        now: Date = Date()
    ) -> Int {
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSPredicate(
            format: "status == %@ AND generatedAt < %@",
            MemoryInsightStatus.generating.rawValue,
            now.addingTimeInterval(-seconds) as NSDate
        )
        guard let abandoned = try? context.fetch(request), !abandoned.isEmpty else { return 0 }
        for insight in abandoned {
            insight.markFailed(errorMessage: "上次生成被中断，可以重新生成。", category: "abandoned")
        }
        do {
            try context.save()
        } catch {
            Self.logger.error("收口僵尸生成中记录失败：\(error.localizedDescription)")
            return 0
        }
        Self.logger.info("已收口 \(abandoned.count) 条僵尸生成中记录")
        return abandoned.count
    }

    // MARK: - Save Ready

    /// AI 生成成功后更新为 ready 状态
    func saveReady(
        insight: MemoryInsight,
        payload: MemoryInsightPayload,
        rawResponse: String,
        providerName: String?,
        promptVersion: Int16,
        requestId: String? = nil
    ) throws {
        insight.markReady(
            payload: payload,
            rawResponse: rawResponse,
            providerName: providerName,
            promptVersion: promptVersion,
            requestId: requestId
        )
        try context.save()
    }

    // MARK: - Save Failed

    /// AI 生成失败后更新为 failed 状态
    func saveFailed(
        insight: MemoryInsight,
        errorMessage: String,
        category: String? = nil,
        requestId: String? = nil
    ) throws {
        insight.markFailed(
            errorMessage: errorMessage,
            category: category,
            requestId: requestId
        )
        try context.save()
    }

    // MARK: - Mark Stale

    /// 快照 hash 变化时将 ready 标记为 stale
    func markStaleIfNeeded(
        periodType: MemoryInsightPeriodType,
        start: Date,
        end: Date,
        newSnapshotHash: String
    ) throws {
        guard let insight = try fetchInsight(periodType: periodType, start: start, end: end) else {
            return
        }

        if insight.sourceSnapshotHash != newSnapshotHash && insight.status == MemoryInsightStatus.ready.rawValue {
            insight.markStale()
            try context.save()
            Self.logger.info("洞察已标记 stale：\(periodType.rawValue)")
        }
    }

    // MARK: - Mark Read（方案 §7.5）

    /// 标记洞察已读（回写 readAt，首页胶囊不再当新观察顶置）
    func markRead(insight: MemoryInsight, now: Date = Date()) throws {
        insight.markRead(now: now)
        try context.save()
    }

    // MARK: - Latest Insight

    /// 取最新一条可展示洞察（严格只含 ready/stale）。
    func fetchLatestReadyInsight(periodType: MemoryInsightPeriodType) -> MemoryInsight? {
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "periodType == %@ AND status IN %@",
                periodType.rawValue,
                [MemoryInsightStatus.ready.rawValue, MemoryInsightStatus.stale.rawValue]
            ),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "generatedAt", ascending: false)]
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    /// 取指定周期最近一次生成尝试，仅供恢复和诊断，不参与用户内容展示。
    func fetchLatestGenerationAttempt(
        periodType: MemoryInsightPeriodType,
        start: Date
    ) -> MemoryInsight? {
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSPredicate(
            format: "periodType == %@ AND periodStart == %@ AND status IN %@",
            periodType.rawValue,
            start as CVarArg,
            [MemoryInsightStatus.generating.rawValue, MemoryInsightStatus.failed.rawValue]
        )
        request.sortDescriptors = [NSSortDescriptor(key: "generatedAt", ascending: false)]
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    // MARK: - Feedback

    /// 保存结构化反馈
    func saveFeedback(
        insightId: UUID,
        cardId: String?,
        accuracyRating: AccuracyRating?,
        valueRating: ValueRating?,
        reasonType: FeedbackReasonType?,
        module: String?,
        patternType: String?,
        userCorrection: String?
    ) throws {
        let feedback = MemoryInsightFeedback.create(
            in: context,
            insightId: insightId,
            cardId: cardId,
            accuracyRating: accuracyRating,
            valueRating: valueRating,
            reasonType: reasonType,
            module: module,
            patternType: patternType,
            userCorrection: userCorrection
        )
        _ = feedback
        try context.save()
        Self.logger.info("洞察反馈已保存：insightId=\(insightId), cardId=\(cardId ?? "整体")")
    }

    /// 查询未消费的反馈
    func fetchUnconsumedFeedback() -> [MemoryInsightFeedback] {
        DuplicateRowFilter.deduplicatingCopies(MemoryInsightFeedback.fetchUnconsumed(in: context))
    }

    /// 查询指定洞察的反馈
    func fetchFeedback(for insightId: UUID) -> [MemoryInsightFeedback] {
        DuplicateRowFilter.deduplicatingCopies(
            MemoryInsightFeedback.fetchForInsight(insightId: insightId, in: context)
        )
    }

    /// 标记反馈为已消费
    func markFeedbackConsumed(_ feedback: [MemoryInsightFeedback]) throws {
        for item in feedback {
            item.markConsumed()
        }
        try context.save()
    }

    /// 更新用户评分
    func updateRating(insight: MemoryInsight, rating: Int16, note: String? = nil) throws {
        insight.userRating = rating
        insight.userRatingAt = Date()
        insight.feedbackNote = note
        try context.save()
    }

    // MARK: - Cleanup

    /// 删除 stale 和 failed 状态的洞察记录
    /// - Returns: (删除数量, cardsJSON + rawResponse 释放字节数)
    @discardableResult
    func deleteStaleAndFailed() -> (count: Int, bytes: Int64) {
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSPredicate(
            format: "status IN %@",
            [MemoryInsightStatus.stale.rawValue, MemoryInsightStatus.failed.rawValue]
        )

        do {
            let results = try context.fetch(request)
            var freedBytes: Int64 = 0
            for insight in results {
                freedBytes += Int64(insight.cardsJSON.utf8.count)
                if let raw = insight.rawResponse {
                    freedBytes += Int64(raw.utf8.count)
                }
                context.delete(insight)
            }
            try context.save()
            if !results.isEmpty {
                Self.logger.info("已清理 \(results.count) 条过期洞察，释放 \(freedBytes) 字节")
            }
            return (results.count, freedBytes)
        } catch {
            Self.logger.error("清理过期洞察失败: \(error.localizedDescription)")
            return (0, 0)
        }
    }

    // MARK: - Recent Insights (Dedup & Review)

    /// 获取最近 N 条同 periodType 且 ready 的洞察（支持按 promptVersion 过滤）
    /// - Parameter observationStage: 观察阶段过滤（方案 §4.2 核心修复）。
    ///   full7d 含 legacy(nil)，light3d 严格匹配——避免 light3d 被算作 full7d 的相似历史而被复用挡住。
    func fetchRecentReadyInsights(
        periodType: MemoryInsightPeriodType,
        observationStage: MemoryInsightObservationStage,
        promptVersion: Int16? = nil,
        limit: Int = 3
    ) -> [MemoryInsight] {
        let request = MemoryInsight.fetchRequest()

        // stage 子谓词：full7d 把 nil(legacy) 也纳入；light3d 严格等值
        let stagePredicate: NSPredicate = {
            if observationStage == .full7d {
                return NSPredicate(
                    format: "observationStage == nil OR observationStage == %@",
                    MemoryInsightObservationStage.full7d.rawValue
                )
            } else {
                return NSPredicate(
                    format: "observationStage == %@",
                    observationStage.rawValue
                )
            }
        }()

        let basePredicate = NSPredicate(
            format: "periodType == %@ AND status == %@",
            periodType.rawValue,
            MemoryInsightStatus.ready.rawValue
        )

        if let version = promptVersion {
            let versionPredicate = NSPredicate(format: "promptVersion == %d", version)
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                basePredicate, stagePredicate, versionPredicate, NSPredicate(format: "deletedAt == nil")
            ])
        } else {
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                basePredicate, stagePredicate, NSPredicate(format: "deletedAt == nil")
            ])
        }

        request.sortDescriptors = [NSSortDescriptor(key: "generatedAt", ascending: false)]
        request.fetchLimit = limit
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 获取最近 N 期 ready 回放，**跨所有周期类型**，自然排除本期（periodStart < currentStart）。
    /// 用于周期回放历史归纳的"近期明细"窗口。
    /// - Note: 不锁 periodType，周/月/季/自定义回放混合返回，按 periodStart 降序。
    func fetchRecentReadyInsightsAcrossPeriods(
        before currentStart: Date,
        limit: Int = 3
    ) -> [MemoryInsight] {
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "status == %@ AND periodStart < %@",
                MemoryInsightStatus.ready.rawValue,
                currentStart as CVarArg
            ),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "periodStart", ascending: false)]
        request.fetchLimit = limit
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }

    /// 获取所有 ready 历史回放，**跨所有周期类型**，按 periodStart 升序。
    /// 用于老用户首次升级时的累计摘要回填（backfill）。
    func fetchAllReadyInsightsAcrossPeriods() -> [MemoryInsight] {
        let request = MemoryInsight.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(
                format: "status == %@",
                MemoryInsightStatus.ready.rawValue
            ),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "periodStart", ascending: true)]
        return DuplicateRowFilter.deduplicatingCopies((try? context.fetch(request)) ?? [])
    }
}
