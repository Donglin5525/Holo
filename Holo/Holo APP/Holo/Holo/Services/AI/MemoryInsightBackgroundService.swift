//
//  MemoryInsightBackgroundService.swift
//  Holo
//
//  后台自动尝试生成洞察
//  使用 BGAppRefreshTask，不保证准时执行，仅作为 best-effort 增强
//

import Foundation
#if canImport(UIKit)
import BackgroundTasks
#endif
import os.log

@MainActor
final class MemoryInsightBackgroundService {

    static let shared = MemoryInsightBackgroundService()

    private let logger = Logger(subsystem: "com.holo.app", category: "MemoryInsightBackground")

    private let taskIdentifier = "com.holo.app.memoryInsightRefresh"
    private let retryWeekKey = "holo.weeklyObservation.retry.week"
    private let retryCountKey = "holo.weeklyObservation.retry.count"
    private let retryAfterKey = "holo.weeklyObservation.retry.after"
    private let automaticQuotaCooldownKey = "holo.memoryInsight.automaticQuotaCooldownUntil"
    private var foregroundCompensationInFlight = false

    private static let quotaDateFormatterWithFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let quotaDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private init() {}

    // MARK: - Registration

    /// 在 App 启动时注册后台任务
    func registerBackgroundTask() {
        #if canImport(UIKit)
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier,
            using: nil
        ) { task in
            Task { @MainActor in
                guard let bgTask = task as? BGAppRefreshTask else { return }
                await self.handleBackgroundTask(bgTask)
            }
        }
        #endif
    }

    /// 不再排期后台生成（2026-12-04 洞察可信度方案）：
    /// BGAppRefreshTask 只有约 30s，而洞察生成要 ~40s，后台结构上做不完——
    /// 生产 60% 的洞察请求因此在中途断连。自动生成改为「打开 App 时发起云端任务」。
    /// 保留方法名是为了调用点清理历史排期（老版本已提交的任务），不再提交新任务。
    func scheduleBackgroundTask() {
        cancelScheduledTask()
    }

    /// 取消后台任务
    func cancelScheduledTask() {
        #if canImport(UIKit)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
        logger.info("后台洞察生成任务已取消")
        #endif
    }

    // MARK: - Task Handler

    #if canImport(UIKit)
    /// 老版本残留的后台任务被系统唤醒时的空处理器：直接结束，不生成。
    /// 必须保留 register，否则系统唤醒未注册的任务标识会出错。
    private func handleBackgroundTask(_ task: BGAppRefreshTask) async {
        logger.info("后台洞察任务已退役，直接结束")
        task.setTaskCompleted(success: true)
    }
    #endif

    // MARK: - Route

    /// 自动生成的去向决策（云端 / 既有本地前台补偿 / 跳过）。输入全部取现状，逻辑见 HoloInsightCloudRoutePolicy。
    private func autoRoute(for periodType: MemoryInsightPeriodType, periodStart: Date) -> HoloInsightRoute {
        let record = HoloInsightAutoAttemptLedger().record(
            for: HoloInsightAutoAttemptLedger.periodKey(periodType, start: periodStart)
        )
        let entitlement = HoloEntitlementState.shared
        return HoloInsightCloudRoutePolicy.decide(HoloInsightRouteInput(
            trigger: .automatic,
            periodType: periodType,
            cloudRolloutEnabled: HoloAIFeatureFlags.galleryInsightCloudEnabled,
            cloudConsentGranted: HoloCloudAnalysisService.privacyConsented,
            quotaRemaining: entitlement.quotas["memoryInsight"]?.remaining,
            isPlus: entitlement.hasSettledStatus ? entitlement.isPlusActive : nil,
            cloudSlotFree: !HoloCloudAnalysisService.shared.hasActiveTask,
            autoFailureCount: record.failureCount,
            lastAutoFailureAt: record.lastFailureAt
        ))
    }

    // MARK: - Foreground Compensation

    /// 前台打开 App 时检查是否需要补生成
    /// 在 MemoryGalleryViewModel.refresh() 或 App 进入前台时调用
    func checkForegroundCompensation() async {
        guard !foregroundCompensationInFlight else {
            logger.info("前台自动补偿已在执行，跳过重复触发")
            return
        }
        foregroundCompensationInFlight = true
        defer { foregroundCompensationInFlight = false }

        let settings = MemoryInsightScheduleSettings.shared
        let service = MemoryInsightService.shared
        // 先收口上次被系统挂起/杀掉遗留的「生成中」僵尸记录（本进程正在生成时不动）
        if !service.isGenerating {
            MemoryInsightRepository().sweepAbandonedGenerating()
        }
        guard service.isAIConfigured else { return }
        // 用户主动生成的周期回放优先，自动补偿稍后再做，避免抢占唯一生成通道。
        guard !HoloPeriodReplayCoordinator.shared.hasActiveUserReplay else {
            logger.info("用户周期回放正在生成，跳过本轮前台自动补偿")
            return
        }
        guard !service.isGenerating else { return }
        guard canAttemptAutomaticInsight() else { return }

        let repository = MemoryInsightRepository()

        if settings.weeklyAutoGenerationEnabled {
            await generatePreviousWeekObservationIfNeeded(
                service: service,
                repository: repository
            )
        }

        guard canAttemptAutomaticInsight() else { return }

        guard settings.backgroundAutoGenerationEnabled else { return }

        // 补生成今日洞察
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) {
            if let _ = try? repository.fetchInsight(
                periodType: .daily, start: today, end: tomorrow
            ) {
                // 日洞察已存在，跳过
            } else if case .cloud = autoRoute(for: .daily, periodStart: today) {
                await HoloPeriodReplayCoordinator.shared.startSilently(
                    periodType: .daily, start: today, end: tomorrow
                )
            } else if case .local = autoRoute(for: .daily, periodStart: today) {
                logger.info("前台补偿：尝试生成日洞察")
                do {
                    _ = try await service.generateInsight(
                        periodType: .daily,
                        start: today,
                        end: tomorrow,
                        forceRefresh: false
                    )
                    logger.info("前台补偿日洞察生成成功")
                } catch {
                    if let quotaError = error as? HoloQuotaError {
                        recordAutomaticQuotaCooldown(quotaError, scope: "前台补偿日洞察")
                        return
                    }
                    logger.error("前台补偿日洞察生成失败：\(error.localizedDescription)")
                }
            }
        }

        guard canAttemptAutomaticInsight() else { return }

        // 补生成月度洞察（使用智能回退）
        let (monthStart, monthEnd, monthFallback) = MemoryInsightContextBuilder.effectivePeriodRange(
            periodType: .monthly, referenceDate: Date()
        )

        if monthFallback {
            if let _ = try? repository.fetchInsight(
                periodType: .monthly, start: monthStart, end: monthEnd
            ) {
                // 上月洞察已存在，跳过
            } else if case .cloud = autoRoute(for: .monthly, periodStart: monthStart) {
                await HoloPeriodReplayCoordinator.shared.startSilently(
                    periodType: .monthly, start: monthStart, end: monthEnd
                )
            } else if case .local = autoRoute(for: .monthly, periodStart: monthStart) {
                logger.info("前台补偿：尝试生成月度洞察")
                do {
                    _ = try await service.generateInsight(
                        periodType: .monthly,
                        start: monthStart,
                        end: monthEnd,
                        forceRefresh: false
                    )
                    logger.info("前台补偿月度洞察生成成功")
                } catch {
                    if let quotaError = error as? HoloQuotaError {
                        recordAutomaticQuotaCooldown(quotaError, scope: "前台补偿月度洞察")
                        return
                    }
                    logger.error("前台补偿月度洞察生成失败：\(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Weekly Observation（方案 §3.4 / §4.3）

    /// 生成上一完整自然周洞察；数据不足是正常跳过，不创建失败产物。
    func generatePreviousWeekObservationIfNeeded(
        referenceDate: Date = Date(),
        service: MemoryInsightService,
        repository: MemoryInsightRepository
    ) async {
        guard HoloAIFeatureFlags.aiDataProcessingConsentGranted else { return }
        let period = WeeklyObservationPeriod.previousCompletedWeek(containing: referenceDate)
        guard canAttemptWeeklyObservation(period: period) else { return }
        let eligibility = await EffectiveRecordDayService.shared.result(for: period)
        guard eligibility.eligibility != .nurturing else {
            logger.info("上周有效记录不足，跳过洞察生成")
            return
        }

        if let existing = try? repository.fetchInsight(
            periodType: .weekly,
            start: period.start,
            end: period.end
        ), existing.insightStatus == .ready || existing.insightStatus == .stale {
            logger.info("上周洞察已存在，跳过重复生成")
            return
        }

        switch autoRoute(for: .weekly, periodStart: period.start) {
        case .cloud:
            // 交给云端：只上传素材，用户随时可离开，完成后推送；不占本地 40s 生成窗口
            await HoloPeriodReplayCoordinator.shared.startSilently(
                periodType: .weekly, start: period.start, end: period.end
            )
            return
        case .skip, .needsCloudConsent:
            return
        case .local:
            break
        }

        do {
            let insight = try await service.generateInsight(
                periodType: .weekly,
                start: period.start,
                end: period.end,
                forceRefresh: false,
                observationStage: .full7d
            )
            logger.info("上周洞察生成成功：\(insight.title)")
            clearWeeklyRetryState()
            HomeScheduleService.shared.refresh()
        } catch let quotaError as HoloQuotaError {
            recordAutomaticQuotaCooldown(quotaError, scope: "上周洞察")
        } catch {
            recordWeeklyFailure(period: period)
            logger.error("上周洞察生成失败，等待下次前台恢复：\(error.localizedDescription)")
        }
    }

    private func canAttemptWeeklyObservation(
        period: WeeklyObservationPeriod,
        now: Date = Date()
    ) -> Bool {
        let defaults = UserDefaults.standard
        guard let storedWeek = defaults.object(forKey: retryWeekKey) as? Date,
              Calendar.current.isDate(storedWeek, inSameDayAs: period.start) else {
            clearWeeklyRetryState()
            return true
        }
        // 初次尝试后最多再恢复两次：1 分钟、10 分钟。
        guard defaults.integer(forKey: retryCountKey) < 3 else { return false }
        let retryAfter = defaults.object(forKey: retryAfterKey) as? Date ?? .distantPast
        return now >= retryAfter
    }

    private func recordWeeklyFailure(
        period: WeeklyObservationPeriod,
        now: Date = Date()
    ) {
        let defaults = UserDefaults.standard
        let sameWeek = (defaults.object(forKey: retryWeekKey) as? Date)
            .map { Calendar.current.isDate($0, inSameDayAs: period.start) } ?? false
        let count = sameWeek ? defaults.integer(forKey: retryCountKey) + 1 : 1
        let delay: TimeInterval = count == 1 ? 60 : 10 * 60
        defaults.set(period.start, forKey: retryWeekKey)
        defaults.set(count, forKey: retryCountKey)
        defaults.set(now.addingTimeInterval(delay), forKey: retryAfterKey)
    }

    private func clearWeeklyRetryState() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: retryWeekKey)
        defaults.removeObject(forKey: retryCountKey)
        defaults.removeObject(forKey: retryAfterKey)
    }

    // MARK: - Automatic Quota Cooldown

    /// 自动任务不应在额度耗尽后反复请求；只冷却自动生成，不影响用户主动发起的洞察。
    private func canAttemptAutomaticInsight(now: Date = Date()) -> Bool {
        let defaults = UserDefaults.standard
        if let cooldownUntil = automaticQuotaCooldownUntil() {
            guard now >= cooldownUntil else {
                logger.info("自动洞察额度冷却中（至 \(cooldownUntil)），跳过本次请求")
                return false
            }
            defaults.removeObject(forKey: automaticQuotaCooldownKey)
        }

        // 已刷新过订阅状态时，直接利用本地快照短路；首次冷启动没有快照则允许一次请求。
        if let quota = HoloEntitlementState.shared.quotas["memoryInsight"], quota.remaining <= 0 {
            if let resetAt = parseQuotaDate(quota.resetAt), resetAt > now {
                defaults.set(resetAt, forKey: automaticQuotaCooldownKey)
            }
            logger.info("已知记忆洞察额度耗尽，跳过自动生成")
            return false
        }
        return true
    }

    private func recordAutomaticQuotaCooldown(_ error: HoloQuotaError, scope: String) {
        let now = Date()
        let resetAt = parseQuotaDate(error.payload.resetAt)
        let cooldownUntil = resetAt.flatMap { $0 > now ? $0 : nil }
            ?? now.addingTimeInterval(60 * 60)
        UserDefaults.standard.set(cooldownUntil, forKey: automaticQuotaCooldownKey)
        logger.info(
            "\(scope)额度耗尽，自动生成冷却至 \(cooldownUntil)：\(error.diagnosticDescription)"
        )
    }

    private func automaticQuotaCooldownUntil() -> Date? {
        UserDefaults.standard.object(forKey: automaticQuotaCooldownKey) as? Date
    }

    private func parseQuotaDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return Self.quotaDateFormatterWithFractionalSeconds.date(from: value)
            ?? Self.quotaDateFormatter.date(from: value)
    }
}
