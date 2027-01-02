//
//  HealthRepository.swift
//  Holo
//
//  健康数据仓库
//  负责读取 HealthKit 数据（步数、睡眠、站立时长）
//

import Foundation
import HealthKit
import Combine

// MARK: - HealthSleepSampleAggregator

nonisolated struct HealthSleepSampleAggregator {
    struct Interval {
        let start: Date
        let end: Date
    }

    /// 排序并合并重叠/相接的区间（多设备多源同晚记录天然重叠）。
    static func merged(_ intervals: [Interval]) -> [Interval] {
        let sorted = intervals
            .filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }
        guard var current = sorted.first else { return [] }
        var result: [Interval] = []
        for interval in sorted.dropFirst() {
            if interval.start <= current.end {
                current = Interval(start: current.start, end: max(current.end, interval.end))
            } else {
                result.append(current)
                current = interval
            }
        }
        result.append(current)
        return result
    }

    static func totalHours(for intervals: [Interval]) -> Double {
        let seconds = merged(intervals).reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) }
        return seconds / 3600
    }

    static func clippedInterval(start: Date, end: Date, to window: Interval) -> Interval? {
        let clippedStart = max(start, window.start)
        let clippedEnd = min(end, window.end)
        guard clippedEnd > clippedStart else { return nil }
        return Interval(start: clippedStart, end: clippedEnd)
    }
}

struct HealthSleepDetail: Sendable {
    var date: Date
    var totalHours: Double
    var coreHours: Double?
    var deepHours: Double?
    var remHours: Double?
    var awakeHours: Double?
    var inBedHours: Double?
    var bedtime: Date?
    var wakeTime: Date?
    var interruptionCount: Int?
    // 睡眠结构特征（SleepStructureAnalyzer 产出）。
    // nil = 无阶段数据（需 Apple Watch 分期）或多源错位，不得当 0 解读。
    var remEpisodes: Int? = nil
    var remLatencyMinutes: Double? = nil
    var deepFrontLoadPercent: Double? = nil
    var sleepOnsetLatencyMinutes: Double? = nil
    // 当日小睡摘要（不含夜间主睡眠）；nil = 当日无小睡。
    var napCount: Int? = nil
    var napHours: Double? = nil

    /// 是否包含睡眠阶段数据（深睡/浅睡/REM），无 Apple Watch 类数据源时为 false
    var hasStageData: Bool {
        deepHours != nil || coreHours != nil || remHours != nil
    }
}

/// 每日 24 小时步数桶（index = 小时），供活动分布分析。
struct HourlyStepsData: Sendable {
    let date: Date
    let hourly: [Double]
}

/// 每日体征（二期身体状态页）。字段 nil = 当日无该项样本（不可得 ≠ 0）。
/// 静息心率/HRV/呼吸频率均需 Apple Watch 产生。
struct DailyVitals: Sendable {
    let date: Date
    var restingHeartRate: Double?
    var heartRateVariability: Double?
    var respiratoryRate: Double?
}

// MARK: - HealthStandHourAggregator

nonisolated struct HealthStandHourAggregator {
    static func stoodHours(for samples: [HKCategorySample], in window: HealthSleepSampleAggregator.Interval) -> Double {
        let calendar = Calendar.current
        let stoodHourKeys = samples.compactMap { sample -> Date? in
            guard sample.value == HKCategoryValueAppleStandHour.stood.rawValue,
                  HealthSleepSampleAggregator.clippedInterval(start: sample.startDate, end: sample.endDate, to: window) != nil
            else {
                return nil
            }
            return calendar.dateInterval(of: .hour, for: sample.startDate)?.start
        }

        return Double(Set(stoodHourKeys).count)
    }
}

enum HealthReauthorizeOutcome: Equatable {
    case prompted
    case openSystemSettings
}

// MARK: - HealthRepository

/// 健康数据仓库
/// 使用 @MainActor 保证所有操作在主线程执行
@MainActor
class HealthRepository: ObservableObject {

    // MARK: - Singleton

    static let shared = HealthRepository()

    // MARK: - Published Properties

    /// 是否已授权
    @Published var isAuthorized: Bool = false

    /// 是否已请求过权限（持久化，App 重启后仍记住）
    @Published var hasRequestedPermission: Bool = UserDefaults.standard.bool(forKey: "HealthKit.hasRequestedPermission") {
        didSet { UserDefaults.standard.set(hasRequestedPermission, forKey: "HealthKit.hasRequestedPermission") }
    }

    /// 今日步数
    @Published var todaySteps: Double = 0

    /// 今日睡眠时长（小时）
    @Published var todaySleep: Double = 0

    /// 「今日」的昨晚睡眠（按睡眠结束日归属，方案第三步统一口径）。
    /// nil = 今天与近 7 天都没有可用的主睡眠记录（≠ 0 小时睡眠）。
    @Published var lastNightSleep: HealthNightSleepRecord?

    /// 今日归属的当日总睡眠时长（含主睡眠与小睡，按记录结束日归属；仅当最新记录结束日为今天时有值）。
    var todayEndDayTotalSleepHours: Double? {
        guard let record = lastNightSleep,
              Calendar.current.isDateInToday(record.endDate) else { return nil }
        return record.totalAsleepHours
    }

    /// 今日站立时长（小时）
    @Published var todayStandHours: Double = 0

    /// 今日活动分钟（无 Apple Watch 时作为站立替代指标）
    @Published var todayActiveMinutes: Double = 0

    /// 今日运动总分钟（运动会话折叠）
    @Published var todayWorkoutMinutes: Double = 0

    /// 各指标可用状态
    @Published var stepsAvailability: HealthMetricAvailability = .noData
    @Published var sleepAvailability: HealthMetricAvailability = .noData
    @Published var standAvailability: HealthMetricAvailability = .noData
    @Published var activeMinutesAvailability: HealthMetricAvailability = .noData
    @Published var workoutAvailability: HealthMetricAvailability = .noData

    /// Apple Health 数据源状态
    @Published var dataSourceState: HealthDataSourceState = .notRequested

    /// 错误信息
    @Published var errorMessage: String?

    // MARK: - Properties

    /// HealthKit 存储
    private let healthStore = HKHealthStore()

    /// 是否使用模拟数据（模拟器环境）
    private let useMockData: Bool

    /// 身体负荷 2.0：60 天历史 HRV + 原始睡着态单飞缓存（仅含 todayStart 之前的历史数据）
    private struct BodyLoadBaselineCache: Sendable {
        let windowStart: Date
        let windowEnd: Date
        let cachedOnDay: Date
        let hrvSamples: [HealthVitalSample]
        let asleepIntervals: [BodyLoadTimeInterval]
    }
    private var bodyLoadBaselineCache: BodyLoadBaselineCache?
    private var bodyLoadBaselineInFlight: (windowStart: Date, windowEnd: Date, task: Task<BodyLoadBaselineCache, Never>)?

    // MARK: - Initialization

    private init() {
        // 模拟器无法访问 HealthKit，自动启用模拟数据（仅 Debug：Release 模拟器构建不得显示假数据）
        #if DEBUG && targetEnvironment(simulator)
        useMockData = true
        #else
        useMockData = false
        #endif

        if useMockData {
            isAuthorized = true
            hasRequestedPermission = true
            dataSourceState = .connected
            Task {
                await fetchTodayData()
            }
        } else if HKHealthStore.isHealthDataAvailable() {
            Task {
                await checkAuthorizationStatus()
            }
        } else {
            dataSourceState = .unavailable
        }
    }

    // MARK: - 权限管理

    nonisolated struct AuthorizationResolution: Equatable {
        let hasRequestedPermission: Bool
        let isAuthorized: Bool
        let dataSourceState: HealthDataSourceState
        let shouldFetch: Bool
    }

    nonisolated static func resolveAuthorizationRequestResult(
        success: Bool,
        hasError: Bool,
        wasRequested: Bool,
        hasAnyFetchedData: Bool,
        currentState: HealthDataSourceState
    ) -> AuthorizationResolution {
        if success && !hasError {
            return AuthorizationResolution(
                hasRequestedPermission: true,
                isAuthorized: true,
                dataSourceState: .connected,
                shouldFetch: true
            )
        }
        if hasAnyFetchedData {
            return AuthorizationResolution(
                hasRequestedPermission: wasRequested,
                isAuthorized: true,
                dataSourceState: currentState,
                shouldFetch: false
            )
        }
        return AuthorizationResolution(
            hasRequestedPermission: wasRequested,
            isAuthorized: false,
            dataSourceState: .denied,
            shouldFetch: false
        )
    }

    nonisolated static func resolveAuthorizationCheck(
        requestStatus: HKAuthorizationRequestStatus?,
        wasRequested: Bool,
        hasAnyFetchedData: Bool,
        currentState: HealthDataSourceState
    ) -> AuthorizationResolution {
        if requestStatus == .shouldRequest && !hasAnyFetchedData {
            return AuthorizationResolution(
                hasRequestedPermission: false,
                isAuthorized: false,
                dataSourceState: .notRequested,
                shouldFetch: false
            )
        }
        if wasRequested || hasAnyFetchedData {
            let nextState: HealthDataSourceState =
                (currentState == .notRequested || currentState == .denied) ? .connected : currentState
            return AuthorizationResolution(
                hasRequestedPermission: wasRequested,
                isAuthorized: true,
                dataSourceState: nextState,
                shouldFetch: false
            )
        }
        return AuthorizationResolution(
            hasRequestedPermission: false,
            isAuthorized: false,
            dataSourceState: .notRequested,
            shouldFetch: false
        )
    }

    private func applyAuthorizationResolution(_ resolved: AuthorizationResolution) {
        let becameAuthorized = !isAuthorized && resolved.isAuthorized
        if hasRequestedPermission != resolved.hasRequestedPermission {
            hasRequestedPermission = resolved.hasRequestedPermission
        }
        isAuthorized = resolved.isAuthorized
        dataSourceState = resolved.dataSourceState
        if becameAuthorized && !resolved.shouldFetch {
            NotificationCenter.default.post(name: .healthDataDidChange, object: nil)
        }
    }

    private func performHealthAuthorizationRequest() async -> AuthorizationResolution {
        let (success, error): (Bool, Error?) = await withCheckedContinuation { continuation in
            healthStore.requestAuthorization(toShare: nil, read: Set(readTypes)) { success, error in
                continuation.resume(returning: (success, error))
            }
        }
        let resolved = Self.resolveAuthorizationRequestResult(
            success: success,
            hasError: error != nil,
            wasRequested: hasRequestedPermission,
            hasAnyFetchedData: hasAnyFetchedData,
            currentState: dataSourceState
        )
        applyAuthorizationResolution(resolved)
        if resolved.shouldFetch {
            errorMessage = nil
        } else {
            errorMessage = error?.localizedDescription ?? String(localized: "未能发起 Apple Health 授权，请重试")
        }
        return resolved
    }

    /// 是否存在尚未向系统发起过授权请求的新增健康指标（仅用于判断是否需提示「部分连接」）
    private var hasPendingNewReadTypes: Bool = false

    /// 刷新授权状态：检测是否还有新增只读类型尚未向系统发起过授权请求
    private func refreshPendingNewReadTypes() async -> Bool {
        guard !useMockData, HKHealthStore.isHealthDataAvailable() else {
            hasPendingNewReadTypes = false
            return false
        }
        let status = try? await healthStore.statusForAuthorizationRequest(
            toShare: [],
            read: Set(readTypes)
        )
        let pending = (status == .shouldRequest)
        hasPendingNewReadTypes = pending
        return pending
    }

    /// 检查授权状态
    func checkAuthorizationStatus() async {
        if useMockData {
            isAuthorized = true
            hasRequestedPermission = true
            hasPendingNewReadTypes = false
            dataSourceState = .connected
            return
        }

        guard HKHealthStore.isHealthDataAvailable() else {
            isAuthorized = false
            hasPendingNewReadTypes = false
            dataSourceState = .unavailable
            return
        }

        let requestStatus: HKAuthorizationRequestStatus?
        if hasRequestedPermission && !hasAnyFetchedData {
            requestStatus = try? await healthStore.statusForAuthorizationRequest(
                toShare: [],
                read: Set(coreReadTypes)
            )
        } else {
            requestStatus = nil
        }

        let resolved = Self.resolveAuthorizationCheck(
            requestStatus: requestStatus,
            wasRequested: hasRequestedPermission,
            hasAnyFetchedData: hasAnyFetchedData,
            currentState: dataSourceState
        )
        applyAuthorizationResolution(resolved)

        // 若已完成基础授权，进一步核对是否因版本迭代新增了未请求过的指标
        if resolved.isAuthorized {
            let pending = await refreshPendingNewReadTypes()
            if pending {
                dataSourceState = .partiallyConnected
            } else if dataSourceState == .partiallyConnected {
                dataSourceState = .connected
            }
        }
    }

    /// 请求 HealthKit 授权
    func requestAuthorization() {
        // 模拟数据模式直接返回成功
        if useMockData {
            self.isAuthorized = true
            self.hasRequestedPermission = true
            self.dataSourceState = .connected
            Task {
                await fetchTodayData()
            }
            return
        }

        // 检查 HealthKit 是否可用
        guard HKHealthStore.isHealthDataAvailable() else {
            self.errorMessage = String(localized: "HealthKit 不可用")
            self.dataSourceState = .unavailable
            return
        }

        Task {
            let resolved = await performHealthAuthorizationRequest()
            if resolved.shouldFetch {
                await fetchTodayData()
            }
        }
    }

    /// 兜底重授权入口：若系统仍允许弹窗则拉起授权页，否则告知界面引导用户前往系统设置
    func requestOrCheckAuthorization() async -> HealthReauthorizeOutcome {
        if useMockData {
            isAuthorized = true
            hasRequestedPermission = true
            dataSourceState = .connected
            await fetchTodayData()
            return .prompted
        }

        guard HKHealthStore.isHealthDataAvailable() else {
            dataSourceState = .unavailable
            isAuthorized = false
            return .openSystemSettings
        }

        let status = try? await healthStore.statusForAuthorizationRequest(
            toShare: [],
            read: Set(readTypes)
        )
        if status == .unnecessary {
            return .openSystemSettings
        }

        let resolved = await performHealthAuthorizationRequest()
        if resolved.shouldFetch {
            _ = await refreshPendingNewReadTypes()
            await fetchTodayData()
        }
        return .prompted
    }

    /// 刷新授权和今日数据
    func refresh() async {
        await checkAuthorizationStatus()
        if isAuthorized || hasRequestedPermission || useMockData {
            await fetchTodayData()
        }
    }

    // MARK: - 获取今日数据

    /// 获取今日所有健康数据
    func fetchTodayData() async {
        if useMockData {
            await loadMockTodayData()
            // mock 与真实 HealthKit 同一还原入口（方案完成条件）
            lastNightSleep = await fetchLatestNightSleep()
            if let todayTotal = todayEndDayTotalSleepHours {
                todaySleep = todayTotal
                sleepAvailability = .available
            }
            NotificationCenter.default.post(name: .healthDataDidChange, object: nil)
            return
        }

        async let steps = fetchSteps(for: Date())
        async let stand = fetchStandTime(for: Date())
        async let activeMinutes = fetchActiveMinutes(for: Date())
        async let workoutSessions = fetchWorkoutSessionsStrict(for: Date())
        async let lastNight = fetchLatestNightSleep()

        let (stepsValue, standValue, activeMinutesValue, workoutOutcome, lastNightRecord) = await (steps, stand, activeMinutes, workoutSessions, lastNight)

        await MainActor.run {
            self.todaySteps = stepsValue
            self.todaySleep = (lastNightRecord.flatMap {
                Calendar.current.isDateInToday($0.endDate) ? $0.totalAsleepHours : nil
            }) ?? 0
            self.todayStandHours = standValue
            self.todayActiveMinutes = activeMinutesValue
            self.lastNightSleep = lastNightRecord
            if case .value(let sessions) = workoutOutcome {
                self.todayWorkoutMinutes = WorkoutSessionData.fold(sessions, on: Date()).totalMinutes
            }
            self.updateAvailabilityAfterFetch()
            NotificationCenter.default.post(name: .healthDataDidChange, object: nil)
        }
    }

    /// 「今日」的昨晚睡眠（健康分析方案第三步）：按结束日取今天的主睡眠；
    /// 今天没有则回看至多 7 天取最近一晚（带具体归属日展示）。
    private func fetchLatestNightSleep() async -> HealthNightSleepRecord? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let weekAgo = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        switch await fetchNightSleepRangeStrict(from: weekAgo, to: today) {
        case .value(let records):
            if let todays = records.first(where: { calendar.isDate($0.endDate, inSameDayAs: today) }) {
                return todays
            }
            return records.last
        case .noData, .waitingForUnlock, .unavailable:
            return nil
        }
    }

    // MARK: - 获取指定日期数据

    /// 获取指定日期的所有健康数据
    func fetchDayData(for date: Date) async -> HealthDayData {
        if useMockData {
            return mockDayData(for: date)
        }
        async let steps = fetchSteps(for: date)
        async let sleep = fetchSleep(for: date)
        async let stand = fetchStandTime(for: date)
        async let activeMinutes = fetchActiveMinutes(for: date)
        async let workoutSessions = fetchWorkoutSessionsStrict(for: date)

        let (stepsValue, sleepValue, standValue, activeMinutesValue, workoutOutcome) = await (steps, sleep, stand, activeMinutes, workoutSessions)

        var data = HealthDayData(
            steps: stepsValue,
            sleep: sleepValue,
            standHours: standValue,
            activeMinutes: activeMinutesValue
        )
        if case .value(let sessions) = workoutOutcome {
            data.workoutSessions = sessions
            data.workoutMinutes = WorkoutSessionData.fold(sessions, on: date).totalMinutes
        }
        return data
    }

    // MARK: - 获取历史数据

    /// 按记录结束日归属的每日总睡眠时长序列（主睡眠 + 可采信小睡/额外睡眠，不含来源冲突）。
    func fetchDailyTotalSleepRange(from start: Date, to end: Date) async -> [DailyHealthData] {
        guard case .value(let records) = await fetchNightSleepRangeStrict(from: start, to: end) else {
            return []
        }
        return records.compactMap { record in
            record.totalAsleepHours.map { DailyHealthData(date: record.endDate, value: $0) }
        }
    }

    /// 图表保留严格查询的无样本语义，不把未读取到的天转换成零值。
    /// 睡眠统一走按记录结束日归属的当日总睡眠（主睡眠 + 可采信小睡），保证首页与详情柱图同源同值。
    func fetchChartWeeklyData(for type: HealthMetricType, endingOn endDate: Date? = nil) async -> [DailyHealthData] {
        let end = Calendar.current.startOfDay(for: endDate ?? Date())
        let start = Calendar.current.date(byAdding: .day, value: -6, to: end) ?? end
        if type == .sleep {
            return await fetchDailyTotalSleepRange(from: start, to: end)
        }
        if case let .value(data) = await fetchDailyRangeStrict(for: type, from: start, to: end) { return data }
        return []
    }

    /// 获取 7 天历史数据（以指定日期为终点，默认到今天）
    func fetchWeeklyData(for type: HealthMetricType, endingOn endDate: Date? = nil) async -> [DailyHealthData] {
        if useMockData {
            return generateMockWeeklyData(for: type, endingOn: endDate ?? Date())
        }

        let calendar = Calendar.current
        let end = endDate ?? Date()
        guard let startDate = calendar.date(byAdding: .day, value: -6, to: end) else {
            return []
        }

        var results: [DailyHealthData] = []

        var currentDate = startDate
        while currentDate <= end {
            let value: Double

            switch type {
            case .steps:
                value = await fetchSteps(for: currentDate)
            case .sleep:
                value = await fetchSleep(for: currentDate)
            case .standHours:
                value = await fetchStandTime(for: currentDate)
            case .activeMinutes:
                value = await fetchActiveMinutes(for: currentDate)
            case .workout:
                value = await fetchWorkouts(for: currentDate).totalMinutes
            }

            results.append(DailyHealthData(date: currentDate, value: value))

            guard let nextDate = calendar.date(byAdding: .day, value: 1, to: currentDate) else { break }
            currentDate = nextDate
        }

        return results
    }

    // MARK: - 日期范围查询（AI 分析用）

    /// 获取指定日期范围的步数数据
    func fetchStepsRange(from start: Date, to end: Date) async -> [DailyHealthData] {
        await fetchRange(for: .steps, from: start, to: end)
    }

    /// 获取指定日期范围的睡眠数据
    func fetchSleepRange(from start: Date, to end: Date) async -> [DailyHealthData] {
        await fetchRange(for: .sleep, from: start, to: end)
    }

    /// 获取按起床日归属的一晚睡眠明细。使用“前一日中午到当日中午”窗口，
    /// 避免跨午夜睡眠被拆成两天；阶段缺失时保留 nil 供上层明确降级。
    func fetchSleepDetailRange(from start: Date, to end: Date) async -> [HealthSleepDetail] {
        if useMockData {
            let calendar = Calendar.current
            var records: [HealthSleepDetail] = []
            var wakeDay = calendar.startOfDay(for: start)
            let endDay = calendar.startOfDay(for: end)
            while wakeDay <= endDay {
                if let detail = Self.mockSleepDetail(forWakeDay: wakeDay) {
                    records.append(detail)
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: wakeDay) else { break }
                wakeDay = next
            }
            return records
        }
        let calendar = Calendar.current
        var records: [HealthSleepDetail] = []
        var wakeDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        while wakeDay <= endDay {
            if let detail = await fetchSleepDetail(forWakeDay: wakeDay), detail.totalHours > 0 {
                records.append(detail)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: wakeDay) else { break }
            wakeDay = next
        }
        return records
    }

    /// 获取指定日期范围的站立数据
    func fetchStandTimeRange(from start: Date, to end: Date) async -> [DailyHealthData] {
        await fetchRange(for: .standHours, from: start, to: end)
    }

    // MARK: - 按晚睡眠还原（健康分析方案 2026-11-17 第一步）
    //
    // 与既有入口的区别：归属按「最后一段可信睡着记录的结束时刻」落在哪一天，
    // 不按自然日零点、也不按中午锚点窗口截断。跨午夜、跨中午的整晚保留原时长；
    // 同晚多来源（如 Watch + AutoSleep）按还原器规则表裁决，无双算。
    // 自然日合计（fetchSleepStrict）与按晚明细（fetchSleepDetailRange）口径不变。

    /// 单结束日便捷入口。nil = 该结束日无任何睡眠记录（≠ 0 小时睡眠）。
    func fetchNightSleepStrict(forEndDay endDay: Date) async -> HoloHealthQueryOutcome<HealthNightSleepRecord?> {
        let outcome = await fetchNightSleepRangeStrict(from: endDay, to: endDay)
        return outcome.map { records in
            records.first { Calendar.current.isDate($0.endDate, inSameDayAs: endDay) }
        }
    }

    /// 按晚还原一个结束日范围的睡眠。读取窗口在请求范围前后各多读一天；
    /// 归属日落在请求范围内的睡眠段仍连接读取边界时补读（至多两次），
    /// 补读后仍无法确认的段标记「记录可能不完整」。
    func fetchNightSleepRangeStrict(from start: Date, to end: Date) async -> HoloHealthQueryOutcome<[HealthNightSleepRecord]> {
        guard let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            return .unavailable(.recoverable(String(localized: "睡眠类型不可用")))
        }
        let calendar = Calendar.current
        let reqStart = calendar.startOfDay(for: start)
        guard let reqEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) else {
            return .noData
        }
        if useMockData {
            // 模拟数据与真实 HealthKit 走同一个还原入口（方案完成条件）
            let samples = Self.mockNightSamples(from: reqStart, to: reqEnd)
            let readStart = calendar.date(byAdding: .day, value: -1, to: reqStart) ?? reqStart
            let readEnd = calendar.date(byAdding: .day, value: 1, to: reqEnd) ?? reqEnd
            let records = HealthNightSleepResolver.resolve(
                samples: samples,
                readWindow: HealthSleepSampleAggregator.Interval(start: readStart, end: readEnd),
                fallbackTimezoneID: TimeZone.current.identifier
            )
            return .value(records.filter { $0.endDate >= reqStart && $0.endDate < reqEnd })
        }

        // 读取窗口逐次加宽；边界补读上限两次
        var marginDays = 1
        let maxMargin = 3
        while true {
            let readStart = calendar.date(byAdding: .day, value: -marginDays, to: reqStart) ?? reqStart
            let readEnd = calendar.date(byAdding: .day, value: marginDays, to: reqEnd) ?? reqEnd
            let outcome = await fetchNightSamples(
                sleepType,
                window: HealthSleepSampleAggregator.Interval(start: readStart, end: readEnd)
            )
            switch outcome {
            case .value(let samples):
                let records = HealthNightSleepResolver.resolve(
                    samples: samples,
                    readWindow: HealthSleepSampleAggregator.Interval(start: readStart, end: readEnd),
                    fallbackTimezoneID: TimeZone.current.identifier
                )
                let inRange = records.filter { $0.endDate >= reqStart && $0.endDate < reqEnd }
                // 只有「请求范围内的记录仍连着读取边界」才值得补读；范围外的段不关心
                let needsMore = marginDays < maxMargin && inRange.contains { record in
                    let sessions = (record.mainSession.map { [$0] } ?? []) + record.extraSessions
                    return sessions.contains { $0.possiblyIncomplete }
                }
                if needsMore {
                    marginDays += 1
                    continue
                }
                return .value(inRange)
            case .noData:
                return .noData
            case .waitingForUnlock:
                return .waitingForUnlock
            case .unavailable(let error):
                return .unavailable(error)
            }
        }
    }

    /// 拉取读取窗口内重叠的睡眠样本并转成带来源的还原输入
    private func fetchNightSamples(
        _ sleepType: HKCategoryType,
        window: HealthSleepSampleAggregator.Interval
    ) async -> HoloHealthQueryOutcome<[HealthNightSample]> {
        let predicate = HKQuery.predicateForSamples(withStart: window.start, end: window.end, options: [])
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let failure: HoloHealthQueryOutcome<[HealthNightSample]> = HoloStrictHealthQueryService.failure(from: error) {
                    continuation.resume(returning: failure)
                    return
                }
                let categorySamples = (samples as? [HKCategorySample]) ?? []
                let mapped = categorySamples.map { sample -> HealthNightSample in
                    let timezone = sample.metadata?[HKMetadataKeyTimeZone] as? TimeZone
                    return HealthNightSample(
                        value: sample.value,
                        start: sample.startDate,
                        end: sample.endDate,
                        sourceName: sample.sourceRevision.source.name,
                        sourceBundleID: sample.sourceRevision.source.bundleIdentifier,
                        deviceName: sample.device?.name,
                        timezoneID: timezone?.identifier
                    )
                }
                continuation.resume(returning: mapped.isEmpty ? .noData : .value(mapped))
            }
            healthStore.execute(query)
        }
    }

    /// mock 按晚样本（模拟器）：复用既有 mock 一晚形态（白天小睡 + 23:30 上床的
    /// 夜间主睡眠），补上来源信息，与真实样本走同一还原器。
    nonisolated private static func mockNightSamples(from reqStart: Date, to reqEnd: Date) -> [HealthNightSample] {
        let calendar = Calendar.current
        var samples: [HealthNightSample] = []
        var day = reqStart
        while day < reqEnd {
            for tuple in mockSleepRawSamples(forWakeDay: day) {
                samples.append(HealthNightSample(
                    value: tuple.value,
                    start: tuple.start,
                    end: tuple.end,
                    sourceName: "Watch",
                    sourceBundleID: "com.apple.health",
                    deviceName: "Apple Watch",
                    timezoneID: TimeZone.current.identifier
                ))
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return samples
    }

    /// 一晚的睡眠体征：按主睡眠可信睡着区间匹配心率/呼吸/HRV（方案第二步）。
    /// 区间外样本（日间呼吸、睡前 HRV、正午运动心率）不进入该晚统计。
    /// 静息心率保留独立日粒度（fetchVitalsRange 口径不变）。
    func fetchNightVitals(for session: HealthNightSession) async -> HoloHealthQueryOutcome<HealthNightVitals> {
        let trustedIntervals = session.timeline.compactMap { segment -> HealthSleepSampleAggregator.Interval? in
            switch segment.stage {
            case .asleepCore, .asleepDeep, .asleepREM, .asleepUnspecified:
                return HealthSleepSampleAggregator.Interval(start: segment.start, end: segment.end)
            default:
                return nil
            }
        }
        guard !trustedIntervals.isEmpty else {
            return .value(HealthNightVitals(
                heartRate: HealthNightMetricVitals(samples: [], median: nil),
                respiratory: HealthNightMetricVitals(samples: [], median: nil),
                heartRateVariability: HealthNightMetricVitals(samples: [], median: nil)
            ))
        }
        if useMockData {
            return .value(Self.mockNightVitals(for: session, trusted: trustedIntervals))
        }
        let span = HealthSleepSampleAggregator.Interval(start: session.start, end: session.sessionEnd)
        async let heartRaw = fetchQuantitySamples(.heartRate, unit: HKUnit.count().unitDivided(by: .minute()), in: span)
        async let respiratoryRaw = fetchQuantitySamples(.respiratoryRate, unit: HKUnit.count().unitDivided(by: .minute()), in: span)
        async let hrvRaw = fetchQuantitySamples(.heartRateVariabilitySDNN, unit: HKUnit.secondUnit(with: .milli), in: span)
        let (heartOutcome, respiratoryOutcome, hrvOutcome) = await (heartRaw, respiratoryRaw, hrvRaw)

        // 每项独立判定：无样本/不可用按空样本处理，不拖垮其他项；锁屏整体等待
        var anyLocked = false
        func resolve(_ outcome: HoloHealthQueryOutcome<[HealthVitalSample]>, isHRV: Bool) -> HealthNightMetricVitals {
            switch outcome {
            case .value(let raw):
                return HealthNightVitalsMatcher.match(raw: raw, trustedIntervals: trustedIntervals, isHRV: isHRV)
            case .noData, .unavailable:
                return HealthNightVitalsMatcher.match(raw: [], trustedIntervals: trustedIntervals, isHRV: isHRV)
            case .waitingForUnlock:
                anyLocked = true
                return HealthNightVitalsMatcher.match(raw: [], trustedIntervals: trustedIntervals, isHRV: isHRV)
            }
        }
        let heart = resolve(heartOutcome, isHRV: false)
        let respiratory = resolve(respiratoryOutcome, isHRV: false)
        let hrv = resolve(hrvOutcome, isHRV: true)
        if anyLocked { return .waitingForUnlock }
        return .value(HealthNightVitals(heartRate: heart, respiratory: respiratory, heartRateVariability: hrv))
    }

    /// 时间跨度内的量化样本 → 采样点
    private func fetchQuantitySamples(
        _ identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        in span: HealthSleepSampleAggregator.Interval
    ) async -> HoloHealthQueryOutcome<[HealthVitalSample]> {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else {
            return .unavailable(.recoverable(String(localized: "体征类型不可用")))
        }
        let predicate = HKQuery.predicateForSamples(withStart: span.start, end: span.end, options: [])
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, error in
                if let failure: HoloHealthQueryOutcome<[HealthVitalSample]> = HoloStrictHealthQueryService.failure(from: error) {
                    continuation.resume(returning: failure)
                    return
                }
                let points = ((samples as? [HKQuantitySample]) ?? []).map {
                    HealthVitalSample(date: $0.startDate, value: $0.quantity.doubleValue(for: unit))
                }
                continuation.resume(returning: .value(points))
            }
            healthStore.execute(query)
        }
    }

    /// mock 睡眠体征：夜间均匀心率/呼吸 + 前后两半各一 HRV，另混入区间外样本
    /// （白天呼吸、睡前 HRV）验证匹配剔除；与真实样本走同一匹配器。
    nonisolated private static func mockNightVitals(
        for session: HealthNightSession, trusted: [HealthSleepSampleAggregator.Interval]
    ) -> HealthNightVitals {
        let intervals = trusted.sorted { $0.start < $1.start }
        func point(in interval: HealthSleepSampleAggregator.Interval, fraction: Double, value: Double) -> HealthVitalSample {
            HealthVitalSample(
                date: interval.start.addingTimeInterval(interval.end.timeIntervalSince(interval.start) * fraction),
                value: value
            )
        }
        let first = intervals.first!
        let last = intervals.last!
        var heart: [HealthVitalSample] = []
        var respiratory: [HealthVitalSample] = []
        for interval in intervals {
            for fraction in [0.15, 0.45, 0.75] {
                heart.append(point(in: interval, fraction: fraction, value: 56 + Double.random(in: -2...2)))
                respiratory.append(point(in: interval, fraction: fraction, value: 14 + Double.random(in: -0.5...0.5)))
            }
        }
        // HRV：前后两半各一个（满足 ≥2 且两半有样本的门槛）
        var hrv = [
            point(in: first, fraction: 0.3, value: 42),
            point(in: last, fraction: 0.7, value: 38)
        ]
        // 混入区间外样本（睡前心率、白天呼吸、睡前 HRV）：匹配器必须剔除，不影响该晚统计
        heart.append(HealthVitalSample(date: session.start.addingTimeInterval(-2 * 3600), value: 71))
        respiratory.append(HealthVitalSample(date: first.start.addingTimeInterval(-3 * 3600), value: 16))
        hrv.append(HealthVitalSample(date: session.start.addingTimeInterval(-90 * 60), value: 65))
        return HealthNightVitals(
            heartRate: HealthNightVitalsMatcher.match(raw: heart, trustedIntervals: intervals, isHRV: false),
            respiratory: HealthNightVitalsMatcher.match(raw: respiratory, trustedIntervals: intervals, isHRV: false),
            heartRateVariability: HealthNightVitalsMatcher.match(raw: hrv, trustedIntervals: intervals, isHRV: true)
        )
    }

    /// 获取指定日期范围的活动分钟数据
    func fetchActiveMinutesRange(from start: Date, to end: Date) async -> [DailyHealthData] {
        await fetchRange(for: .activeMinutes, from: start, to: end)
    }

    /// 通用范围查询
    private func fetchRange(for type: HealthMetricType, from start: Date, to end: Date) async -> [DailyHealthData] {
        if useMockData {
            return generateMockRangeData(for: type, from: start, to: end)
        }

        let calendar = Calendar.current
        var results: [DailyHealthData] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)

        while current <= endDay {
            let value: Double
            switch type {
            case .steps: value = await fetchSteps(for: current)
            case .sleep: value = await fetchSleep(for: current)
            case .standHours: value = await fetchStandTime(for: current)
            case .activeMinutes: value = await fetchActiveMinutes(for: current)
            case .workout: value = await fetchWorkouts(for: current).totalMinutes
            }
            results.append(DailyHealthData(date: current, value: value))
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return results
    }

    // MARK: - 私有方法 - 真实数据获取

    /// 获取指定日期的步数（best-effort：UI 语义不变，错误回落 0）
    private func fetchSteps(for date: Date) async -> Double {
        switch await fetchStepsStrict(for: date) {
        case .value(let value): return value
        case .noData, .waitingForUnlock, .unavailable: return 0
        }
    }

    /// 严格版步数查询（§7.1）：读取 HK 回调 error，锁屏返回 waitingForUnlock，不得伪装 0。
    private func fetchStepsStrict(for date: Date) async -> HoloHealthQueryOutcome<Double> {
        guard let stepType = HKObjectType.quantityType(forIdentifier: .stepCount) else {
            return .unavailable(.recoverable(String(localized: "步数类型不可用")))
        }
        return await fetchQuantitySumStrict(quantityType: stepType, unit: .count(), date: date)
    }

    /// 获取指定日期的睡眠时长（小时）（best-effort：UI 语义不变，错误回落 0）
    private func fetchSleep(for date: Date) async -> Double {
        switch await fetchSleepStrict(for: date) {
        case .value(let value): return value
        case .noData, .waitingForUnlock, .unavailable: return 0
        }
    }

    /// 严格版睡眠查询（§7.1）：读取 HK 回调 error；空样本 → noData，不得伪装 0。
    private func fetchSleepStrict(for date: Date) async -> HoloHealthQueryOutcome<Double> {
        guard let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            return .unavailable(.recoverable(String(localized: "睡眠类型不可用")))
        }

        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
            return .noData
        }

        let predicate = HKQuery.predicateForSamples(
            withStart: startOfDay,
            end: endOfDay,
            options: []
        )
        let dayWindow = HealthSleepSampleAggregator.Interval(start: startOfDay, end: endOfDay)
        let sleepStages: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue
        ]

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let failure: HoloHealthQueryOutcome<Double> = HoloStrictHealthQueryService.failure(from: error) {
                    continuation.resume(returning: failure)
                    return
                }
                let categorySamples = (samples as? [HKCategorySample]) ?? []
                let intervals = categorySamples.compactMap { sample -> HealthSleepSampleAggregator.Interval? in
                    guard sleepStages.contains(sample.value) else { return nil }
                    return HealthSleepSampleAggregator.clippedInterval(
                        start: sample.startDate,
                        end: sample.endDate,
                        to: dayWindow
                    )
                }
                guard !intervals.isEmpty else {
                    continuation.resume(returning: .noData)
                    return
                }
                continuation.resume(returning: .value(HealthSleepSampleAggregator.totalHours(for: intervals)))
            }
            healthStore.execute(query)
        }
    }

    /// 按起床日归属的一晚睡眠明细（best-effort：错误回落 nil）
    private func fetchSleepDetail(forWakeDay wakeDay: Date) async -> HealthSleepDetail? {
        switch await fetchSleepDetailStrict(forWakeDay: wakeDay) {
        case .value(let detail): return detail
        case .noData, .waitingForUnlock, .unavailable: return nil
        }
    }

    /// 一晚的睡眠时间轴（二期页面渲染用，best-effort：错误回落 nil）。
    /// 复用归晚窗口（前一日中午到当日中午），样本经 TimelineBuilder 归并。
    func fetchSleepTimeline(forWakeDay wakeDay: Date) async -> HealthSleepTimeline? {
        if useMockData {
            return Self.mockSleepTimeline(forWakeDay: wakeDay)
        }
        guard let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            return nil
        }
        let calendar = Calendar.current
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: wakeDay),
              let start = calendar.date(byAdding: .day, value: -1, to: noon) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: noon, options: [])
        let window = HealthSleepSampleAggregator.Interval(start: start, end: noon)

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: sleepType, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
                let raw = ((samples as? [HKCategorySample]) ?? []).compactMap { sample -> (value: Int, start: Date, end: Date)? in
                    guard let clipped = HealthSleepSampleAggregator.clippedInterval(
                        start: sample.startDate, end: sample.endDate, to: window
                    ) else { return nil }
                    return (sample.value, clipped.start, clipped.end)
                }
                // 小睡与夜间主睡眠切分（小睡不入时间轴，时间轴只画主睡眠）
                let mainSamples = HealthSleepSessionSplitter.split(samples: raw)?.mainSamples ?? []
                continuation.resume(returning: HealthSleepTimelineBuilder.build(wakeDay: wakeDay, samples: mainSamples))
            }
            healthStore.execute(query)
        }
    }

    /// 由一晚窗口内的原始样本构建睡眠明细。
    /// 口径：总量（totalHours/core/deep/rem/awake/inBed）= 全窗口含小睡，与顶部
    /// 「睡眠阶段」总量卡一致；作息与结构特征（入睡/起床/夜醒/REM 段数/深睡集中/
    /// 入睡耗时）= 主睡眠（HealthSleepSessionSplitter 切分）。真机严格查询与模拟器
    /// mock 共用此构建器，保证两路口径一致。返回 nil = 窗口内没有睡着段。
    nonisolated static func makeSleepDetail(wakeDay: Date, rawSamples: [(value: Int, start: Date, end: Date)]) -> HealthSleepDetail? {
        guard let split = HealthSleepSessionSplitter.split(samples: rawSamples) else { return nil }
        let main = split.mainSamples

        let coreValue = HKCategoryValueSleepAnalysis.asleepCore.rawValue
        let deepValue = HKCategoryValueSleepAnalysis.asleepDeep.rawValue
        let remValue = HKCategoryValueSleepAnalysis.asleepREM.rawValue
        let unspecifiedValue = HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue
        let awakeValue = HKCategoryValueSleepAnalysis.awake.rawValue
        let inBedValue = HKCategoryValueSleepAnalysis.inBed.rawValue
        func intervals(_ value: Int, in source: [(value: Int, start: Date, end: Date)]) -> [HealthSleepSampleAggregator.Interval] {
            source.compactMap { $0.value == value ? HealthSleepSampleAggregator.Interval(start: $0.start, end: $0.end) : nil }
        }

        // 主睡眠口径
        let core = intervals(coreValue, in: main)
        let deep = intervals(deepValue, in: main)
        let rem = intervals(remValue, in: main)
        let unspecified = intervals(unspecifiedValue, in: main)
        let awake = intervals(awakeValue, in: main)
        let inBed = intervals(inBedValue, in: main)
        let mainAsleep = core + deep + rem + unspecified
        guard !mainAsleep.isEmpty else { return nil }
        let structure = SleepStructureAnalyzer.features(
            SleepStructureAnalyzer.NightSegments(asleep: mainAsleep, core: core, deep: deep, rem: rem, inBed: inBed)
        )
        let bedtime = mainAsleep.map(\.start).min()
        let wakeTime = main.map(\.end).max()
        // 夜醒：主睡眠内清醒 ≥2 分钟；主睡着终点之后的清醒是「末次醒来（起床）」不计
        let interruptionCount = awake.filter {
            $0.end.timeIntervalSince($0.start) >= 120 && $0.start < split.mainAsleepEnd
        }.count

        // 全窗口总量口径（含小睡）
        let coreAll = intervals(coreValue, in: rawSamples)
        let deepAll = intervals(deepValue, in: rawSamples)
        let remAll = intervals(remValue, in: rawSamples)
        let asleepAll = coreAll + deepAll + remAll + intervals(unspecifiedValue, in: rawSamples)
        let awakeAll = intervals(awakeValue, in: rawSamples)
        let inBedAll = intervals(inBedValue, in: rawSamples)
        let windowBedtime = (asleepAll + awakeAll + inBedAll).map(\.start).min()
        let windowWakeTime = (asleepAll + awakeAll + inBedAll).map(\.end).max()

        return HealthSleepDetail(
            date: wakeDay,
            totalHours: HealthSleepSampleAggregator.totalHours(for: asleepAll),
            coreHours: coreAll.isEmpty ? nil : HealthSleepSampleAggregator.totalHours(for: coreAll),
            deepHours: deepAll.isEmpty ? nil : HealthSleepSampleAggregator.totalHours(for: deepAll),
            remHours: remAll.isEmpty ? nil : HealthSleepSampleAggregator.totalHours(for: remAll),
            awakeHours: awakeAll.isEmpty ? nil : HealthSleepSampleAggregator.totalHours(for: awakeAll),
            inBedHours: inBedAll.isEmpty ? windowBedtime.flatMap { bed in windowWakeTime.map { $0.timeIntervalSince(bed) / 3600 } } : HealthSleepSampleAggregator.totalHours(for: inBedAll),
            bedtime: bedtime, wakeTime: wakeTime,
            interruptionCount: awake.isEmpty ? nil : interruptionCount,
            remEpisodes: structure.remEpisodes,
            remLatencyMinutes: structure.remLatencyMinutes,
            deepFrontLoadPercent: structure.deepFrontLoadPercent,
            sleepOnsetLatencyMinutes: structure.sleepOnsetLatencyMinutes,
            napCount: split.napCount > 0 ? split.napCount : nil,
            napHours: split.napTotalSeconds > 0 ? split.napTotalSeconds / 3600 : nil
        )
    }

    /// 一晚模式化 mock 原始样本（模拟器）：白天 13:00 小睡 + 23:30 上床的夜间主睡眠
    /// （4 段 REM、两次夜醒、上床酝酿与晨间赖床尾巴），走查小睡分离与时间轴全形态。
    nonisolated private static func mockSleepRawSamples(forWakeDay wakeDay: Date) -> [(value: Int, start: Date, end: Date)] {
        let calendar = Calendar.current
        guard let bedStart = calendar.date(bySettingHour: 23, minute: 30, second: 0, of: calendar.date(byAdding: .day, value: -1, to: wakeDay) ?? wakeDay) else {
            return []
        }
        func at(_ minutes: Double) -> Date { bedStart.addingTimeInterval(minutes * 60) }
        return [
            (value: HKCategoryValueSleepAnalysis.asleepCore.rawValue, start: at(-630), end: at(-550)),  // 白天小睡 13:00–14:20
            (value: HKCategoryValueSleepAnalysis.inBed.rawValue, start: at(0), end: at(17)),       // 上床
            (value: HKCategoryValueSleepAnalysis.asleepDeep.rawValue, start: at(17), end: at(61)),
            (value: HKCategoryValueSleepAnalysis.asleepCore.rawValue, start: at(61), end: at(105)),
            (value: HKCategoryValueSleepAnalysis.asleepDeep.rawValue, start: at(105), end: at(148)),
            (value: HKCategoryValueSleepAnalysis.asleepREM.rawValue, start: at(148), end: at(160)),
            (value: HKCategoryValueSleepAnalysis.awake.rawValue, start: at(160), end: at(172)),    // 夜醒
            (value: HKCategoryValueSleepAnalysis.asleepCore.rawValue, start: at(172), end: at(215)),
            (value: HKCategoryValueSleepAnalysis.asleepDeep.rawValue, start: at(215), end: at(236)),
            (value: HKCategoryValueSleepAnalysis.asleepREM.rawValue, start: at(236), end: at(258)),
            (value: HKCategoryValueSleepAnalysis.asleepCore.rawValue, start: at(258), end: at(340)),
            (value: HKCategoryValueSleepAnalysis.awake.rawValue, start: at(340), end: at(351)),    // 夜醒
            (value: HKCategoryValueSleepAnalysis.asleepREM.rawValue, start: at(351), end: at(385)),
            (value: HKCategoryValueSleepAnalysis.asleepCore.rawValue, start: at(385), end: at(413)),
            (value: HKCategoryValueSleepAnalysis.asleepREM.rawValue, start: at(413), end: at(441)),
            (value: HKCategoryValueSleepAnalysis.asleepCore.rawValue, start: at(441), end: at(467)),
            (value: HKCategoryValueSleepAnalysis.awake.rawValue, start: at(467), end: at(479)),    // 末次醒来
            (value: HKCategoryValueSleepAnalysis.inBed.rawValue, start: at(479), end: at(525))     // 赖床
        ]
    }

    /// mock 睡眠时间轴：与真机同一管线（Splitter 切主睡眠 → Builder 归并）。
    nonisolated private static func mockSleepTimeline(forWakeDay wakeDay: Date) -> HealthSleepTimeline? {
        guard let split = HealthSleepSessionSplitter.split(samples: mockSleepRawSamples(forWakeDay: wakeDay)) else { return nil }
        return HealthSleepTimelineBuilder.build(wakeDay: wakeDay, samples: split.mainSamples)
    }

    /// mock 睡眠明细：与真机同一构建器（makeSleepDetail），保证口径一致。
    nonisolated private static func mockSleepDetail(forWakeDay wakeDay: Date) -> HealthSleepDetail? {
        makeSleepDetail(wakeDay: wakeDay, rawSamples: mockSleepRawSamples(forWakeDay: wakeDay))
    }

    /// 严格版睡眠明细查询（§7.1）：读取 HK 回调 error；无睡眠样本 → noData。
    private func fetchSleepDetailStrict(forWakeDay wakeDay: Date) async -> HoloHealthQueryOutcome<HealthSleepDetail> {
        guard let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            return .unavailable(.recoverable(String(localized: "睡眠类型不可用")))
        }
        let calendar = Calendar.current
        guard let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: wakeDay),
              let start = calendar.date(byAdding: .day, value: -1, to: noon) else { return .noData }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: noon, options: [])
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: sleepType, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, error in
                if let failure: HoloHealthQueryOutcome<HealthSleepDetail> = HoloStrictHealthQueryService.failure(from: error) {
                    continuation.resume(returning: failure)
                    return
                }
                let samples = (samples as? [HKCategorySample]) ?? []
                let window = HealthSleepSampleAggregator.Interval(start: start, end: noon)
                let rawSamples: [(value: Int, start: Date, end: Date)] = samples.compactMap { sample in
                    guard let clipped = HealthSleepSampleAggregator.clippedInterval(
                        start: sample.startDate, end: sample.endDate, to: window
                    ) else { return nil }
                    return (sample.value, clipped.start, clipped.end)
                }
                guard let detail = HealthRepository.makeSleepDetail(wakeDay: wakeDay, rawSamples: rawSamples) else {
                    continuation.resume(returning: .noData)
                    return
                }
                continuation.resume(returning: .value(detail))
            }
            healthStore.execute(query)
        }
    }

    /// 获取指定日期的站立小时数（best-effort：UI 语义不变，错误回落 0）
    private func fetchStandTime(for date: Date) async -> Double {
        switch await fetchStandTimeStrict(for: date) {
        case .value(let value): return value
        case .noData, .waitingForUnlock, .unavailable: return 0
        }
    }

    /// 严格版站立查询（§7.1）：读取 HK 回调 error；空样本 → noData。
    private func fetchStandTimeStrict(for date: Date) async -> HoloHealthQueryOutcome<Double> {
        guard let standType = HKObjectType.categoryType(forIdentifier: .appleStandHour) else {
            return .unavailable(.recoverable(String(localized: "站立类型不可用")))
        }

        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
            return .noData
        }

        let predicate = HKQuery.predicateForSamples(
            withStart: startOfDay,
            end: endOfDay,
            options: .strictStartDate
        )
        let dayWindow = HealthSleepSampleAggregator.Interval(start: startOfDay, end: endOfDay)

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: standType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let failure: HoloHealthQueryOutcome<Double> = HoloStrictHealthQueryService.failure(from: error) {
                    continuation.resume(returning: failure)
                    return
                }
                let categorySamples = (samples as? [HKCategorySample]) ?? []
                guard !categorySamples.isEmpty else {
                    continuation.resume(returning: .noData)
                    return
                }
                let standHours = HealthStandHourAggregator.stoodHours(
                    for: categorySamples,
                    in: dayWindow
                )
                continuation.resume(returning: .value(Double(standHours)))
            }
            healthStore.execute(query)
        }
    }

    /// 获取指定日期的活动分钟（用于无 Apple Watch 时替代站立环）（best-effort：错误回落 0）
    private func fetchActiveMinutes(for date: Date) async -> Double {
        switch await fetchActiveMinutesStrict(for: date) {
        case .value(let value): return value
        case .noData, .waitingForUnlock, .unavailable: return 0
        }
    }

    /// 严格版活动分钟查询（§7.1）：读取 HK 回调 error，锁屏返回 waitingForUnlock。
    private func fetchActiveMinutesStrict(for date: Date) async -> HoloHealthQueryOutcome<Double> {
        guard let exerciseType = HKObjectType.quantityType(forIdentifier: .appleExerciseTime) else {
            return .unavailable(.recoverable(String(localized: "活动分钟类型不可用")))
        }
        return await fetchQuantitySumStrict(quantityType: exerciseType, unit: .minute(), date: date)
    }

    // MARK: - 页面渲染数据（二期：单日小时步数 / 体征）

    /// 单日 24 小时步数桶（best-effort：无样本/错误回落 nil）。
    func fetchHourlySteps(for date: Date) async -> HourlyStepsData? {
        switch await fetchHourlyStepsRangeStrict(from: date, to: date) {
        case .value(let days): return days.first
        case .noData, .waitingForUnlock, .unavailable: return nil
        }
    }

    /// 每日体征（best-effort：字段 nil = 当日无该项样本）。需 Apple Watch 产生数据。
    func fetchVitalsRange(from start: Date, to end: Date) async -> [DailyVitals] {
        if useMockData {
            return Self.mockVitalsRange(from: start, to: end)
        }
        let calendar = Calendar.current
        var results: [DailyVitals] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        while current <= endDay {
            // async let 并发闭包按值捕获当日，避免引用可变 var（Swift 6 数据隔离报错）
            let day = current
            async let resting = fetchDiscreteVitalSample(.restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute()), date: day, pick: .latest)
            async let hrv = fetchDiscreteVitalSample(.heartRateVariability, unit: HKUnit.secondUnit(with: .milli), date: day, pick: .mean)
            async let respiratory = fetchDiscreteVitalSample(.respiratoryRate, unit: HKUnit.count().unitDivided(by: .minute()), date: day, pick: .mean)
            let (restingValue, hrvValue, respiratoryValue) = await (resting, hrv, respiratory)
            results.append(DailyVitals(
                date: day,
                restingHeartRate: restingValue,
                heartRateVariability: hrvValue,
                respiratoryRate: respiratoryValue
            ))
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return results
    }

    private enum VitalsKind {
        case restingHeartRate
        case heartRateVariability
        case respiratoryRate

        var quantityType: HKQuantityType? {
            switch self {
            case .restingHeartRate:
                return HKObjectType.quantityType(forIdentifier: .restingHeartRate)
            case .heartRateVariability:
                return HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN)
            case .respiratoryRate:
                return HKObjectType.quantityType(forIdentifier: .respiratoryRate)
            }
        }
    }

    private enum VitalsAggregation {
        /// 当日最新一条（静息心率一天一两条，取最新）
        case latest
        /// 当日均值（HRV/呼吸频率夜间多条）
        case mean
    }

    /// 供 AI 日聚合快照使用的身体与体征日摘要（体重/体脂/静息心率/HRV）。
    /// 4 路并发范围查询 + 内存按自然日聚合，仅返回至少有一项指标非空的日期。
    struct DailyBodyAndVitals: Sendable {
        let date: Date
        let weightKg: Double?
        let bodyFatPercent: Double?
        let restingHeartRate: Double?
        let hrvMs: Double?
    }

    func fetchDailyBodyAndVitalsRange(from start: Date, to end: Date) async -> [DailyBodyAndVitals] {
        guard !useMockData, HKHealthStore.isHealthDataAvailable() else { return [] }
        let calendar = Calendar.current
        let startDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        guard startDay <= endDay,
              let exclusiveEnd = calendar.date(byAdding: .day, value: 1, to: endDay) else {
            return []
        }

        async let weights = fetchDailyDiscreteQuantityMap(
            identifier: .bodyMass,
            unit: .gramUnit(with: .kilo),
            from: startDay,
            to: exclusiveEnd,
            pick: .latest
        )
        async let bodyFats = fetchDailyDiscreteQuantityMap(
            identifier: .bodyFatPercentage,
            unit: .percent(),
            from: startDay,
            to: exclusiveEnd,
            pick: .latest,
            multiplier: 100
        )
        async let restingHRs = fetchDailyDiscreteQuantityMap(
            identifier: .restingHeartRate,
            unit: HKUnit.count().unitDivided(by: .minute()),
            from: startDay,
            to: exclusiveEnd,
            pick: .latest
        )
        async let hrvs = fetchDailyDiscreteQuantityMap(
            identifier: .heartRateVariabilitySDNN,
            unit: HKUnit.secondUnit(with: .milli),
            from: startDay,
            to: exclusiveEnd,
            pick: .mean
        )

        let (weightMap, fatMap, rhrMap, hrvMap) = await (weights, bodyFats, restingHRs, hrvs)
        let allDays = Set(weightMap.keys)
            .union(fatMap.keys)
            .union(rhrMap.keys)
            .union(hrvMap.keys)
            .sorted()

        return allDays.map { day in
            DailyBodyAndVitals(
                date: day,
                weightKg: weightMap[day],
                bodyFatPercent: fatMap[day],
                restingHeartRate: rhrMap[day],
                hrvMs: hrvMap[day]
            )
        }
    }

    private func fetchDailyDiscreteQuantityMap(
        identifier: HKQuantityTypeIdentifier,
        unit: HKUnit,
        from start: Date,
        to exclusiveEnd: Date,
        pick: VitalsAggregation,
        multiplier: Double = 1
    ) async -> [Date: Double] {
        guard let quantityType = HKQuantityType.quantityType(forIdentifier: identifier) else { return [:] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: exclusiveEnd, options: .strictStartDate)
        let calendar = Calendar.current

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: quantityType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]
            ) { _, samples, _ in
                guard let quantitySamples = samples as? [HKQuantitySample], !quantitySamples.isEmpty else {
                    continuation.resume(returning: [:])
                    return
                }
                var buckets: [Date: [Double]] = [:]
                for sample in quantitySamples {
                    let day = calendar.startOfDay(for: sample.endDate)
                    let value = sample.quantity.doubleValue(for: unit) * multiplier
                    guard value.isFinite, value > 0 else { continue }
                    buckets[day, default: []].append(value)
                }
                let aggregated = buckets.compactMapValues { values -> Double? in
                    guard !values.isEmpty else { return nil }
                    switch pick {
                    case .latest:
                        return values.first
                    case .mean:
                        return values.reduce(0, +) / Double(values.count)
                    }
                }
                continuation.resume(returning: aggregated)
            }
            healthStore.execute(query)
        }
    }

    /// 离散体征样本的单日聚合（best-effort：无样本回落 nil）。
    private func fetchDiscreteVitalSample(
        _ kind: VitalsKind,
        unit: HKUnit,
        date: Date,
        pick: VitalsAggregation
    ) async -> Double? {
        guard let quantityType = kind.quantityType else { return nil }
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: startOfDay, end: endOfDay, options: .strictStartDate)

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: quantityType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]
            ) { _, samples, _ in
                let quantities = ((samples as? [HKQuantitySample]) ?? []).map {
                    $0.quantity.doubleValue(for: unit)
                }
                guard !quantities.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                switch pick {
                case .latest:
                    continuation.resume(returning: quantities.first)
                case .mean:
                    continuation.resume(returning: quantities.reduce(0, +) / Double(quantities.count))
                }
            }
            healthStore.execute(query)
        }
    }

    /// mock：静息心率 55-60 缓升、HRV 40-52 缓降、呼吸频率 14.5-15.5（模拟器走查用）。
    nonisolated private static func mockVitalsRange(from start: Date, to end: Date) -> [DailyVitals] {
        let calendar = Calendar.current
        var results: [DailyVitals] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        while current <= endDay {
            let dayOffset = calendar.dateComponents([.day], from: start, to: current).day ?? 0
            let resting = 55 + Double(dayOffset % 5) * 0.8
            let hrv = 50 - Double(dayOffset % 7) * 1.4
            let respiratory = 14.6 + Double(dayOffset % 4) * 0.25
            results.append(DailyVitals(
                date: current,
                restingHeartRate: resting,
                heartRateVariability: hrv,
                respiratoryRate: respiratory
            ))
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return results
    }

    // MARK: - 小时级步数与能量/距离查询（一期细粒度数据）

    /// 获取日期范围内每日 24 小时步数桶（严格协议：锁屏/权限错误显式传播）。
    /// 小时粒度聚合，供久坐节律与活动分布分析；无样本天桶值为 0。
    func fetchHourlyStepsRangeStrict(from start: Date, to end: Date) async -> HoloHealthQueryOutcome<[HourlyStepsData]> {
        if useMockData {
            let calendar = Calendar.current
            var results: [HourlyStepsData] = []
            var current = calendar.startOfDay(for: start)
            let endDay = calendar.startOfDay(for: end)
            while current <= endDay {
                results.append(HourlyStepsData(date: current, hourly: Self.mockHourlyPattern))
                guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
                current = next
            }
            return results.isEmpty ? .noData : .value(results)
        }
        guard let stepType = HKObjectType.quantityType(forIdentifier: .stepCount) else {
            return .unavailable(.recoverable(String(localized: "步数类型不可用")))
        }
        let calendar = Calendar.current
        let rangeStart = calendar.startOfDay(for: start)
        guard let rangeEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) else {
            return .noData
        }
        let predicate = HKQuery.predicateForSamples(withStart: rangeStart, end: rangeEnd, options: .strictStartDate)

        return await withCheckedContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: stepType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum,
                anchorDate: rangeStart,
                intervalComponents: DateComponents(hour: 1)
            )
            query.initialResultsHandler = { _, collection, error in
                if let failure: HoloHealthQueryOutcome<[HourlyStepsData]> = HoloStrictHealthQueryService.failure(from: error) {
                    continuation.resume(returning: failure)
                    return
                }
                guard let collection else {
                    continuation.resume(returning: .noData)
                    return
                }
                var results: [HourlyStepsData] = []
                var hasAnySample = false
                var day = rangeStart
                while day < rangeEnd {
                    guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                    var hourly: [Double] = []
                    collection.enumerateStatistics(from: day, to: dayEnd) { statistics, _ in
                        if let sum = statistics.sumQuantity() {
                            hasAnySample = true
                            hourly.append(sum.doubleValue(for: .count()))
                        } else {
                            hourly.append(0)
                        }
                    }
                    if hourly.count < 24 {
                        hourly = Array((hourly + Array(repeating: 0, count: 24)).prefix(24))
                    }
                    results.append(HourlyStepsData(date: day, hourly: hourly))
                    day = dayEnd
                }
                continuation.resume(returning: hasAnySample ? .value(results) : .noData)
            }
            healthStore.execute(query)
        }
    }

    /// 获取日期范围每日活动能量（千卡，严格协议）。
    /// 有 Apple Watch 时为实测；无 Watch 时 iPhone 推算，误差大——消费方应看趋势。
    func fetchEnergyRangeStrict(from start: Date, to end: Date) async -> HoloHealthQueryOutcome<[DailyHealthData]> {
        guard let energyType = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) else {
            return .unavailable(.recoverable(String(localized: "活动能量类型不可用")))
        }
        if useMockData {
            return .value(Self.mockDailyRange(from: start, to: end, range: 220...560))
        }
        return await fetchQuantityDailyRangeStrict(quantityType: energyType, unit: .kilocalorie(), from: start, to: end)
    }

    /// 获取日期范围每日步行+跑步距离（公里，严格协议）。
    func fetchDistanceRangeStrict(from start: Date, to end: Date) async -> HoloHealthQueryOutcome<[DailyHealthData]> {
        guard let distanceType = HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning) else {
            return .unavailable(.recoverable(String(localized: "步行距离类型不可用")))
        }
        if useMockData {
            return .value(Self.mockDailyRange(from: start, to: end, range: 1.5...9.0))
        }
        return await fetchQuantityDailyRangeStrict(
            quantityType: distanceType,
            unit: HKUnit.meterUnit(with: .kilo),
            from: start,
            to: end
        )
    }

    /// 通用单日累计量严格查询（§7.1）：HKStatisticsQuery cumulativeSum。
    private func fetchQuantitySumStrict(
        quantityType: HKQuantityType,
        unit: HKUnit,
        date: Date
    ) async -> HoloHealthQueryOutcome<Double> {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
            return .noData
        }
        let predicate = HKQuery.predicateForSamples(withStart: startOfDay, end: endOfDay, options: .strictStartDate)
        return await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(
                quantityType: quantityType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum
            ) { _, result, error in
                if let failure: HoloHealthQueryOutcome<Double> = HoloStrictHealthQueryService.failure(from: error) {
                    continuation.resume(returning: failure)
                    return
                }
                guard let result else {
                    continuation.resume(returning: .noData)
                    return
                }
                continuation.resume(returning: .value(result.sumQuantity()?.doubleValue(for: unit) ?? 0))
            }
            healthStore.execute(query)
        }
    }

    /// 通用逐日累计量范围严格查询：逐天 fold，无样本天不计入。
    private func fetchQuantityDailyRangeStrict(
        quantityType: HKQuantityType,
        unit: HKUnit,
        from start: Date,
        to end: Date
    ) async -> HoloHealthQueryOutcome<[DailyHealthData]> {
        let calendar = Calendar.current
        var daily: [HoloHealthQueryOutcome<DailyHealthData>] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        while current <= endDay {
            let outcome = await fetchQuantitySumStrict(quantityType: quantityType, unit: unit, date: current)
            daily.append(outcome.map { DailyHealthData(date: current, value: $0) })
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return HoloStrictHealthQueryService.fold(daily)
    }

    /// mock：有早晚高峰与午后低谷的一天（模拟器无 HealthKit）。
    nonisolated private static let mockHourlyPattern: [Double] = [
        0, 0, 0, 0, 0, 12, 140, 820, 1310, 540, 980, 810,
        360, 70, 0, 0, 90, 180, 1450, 1720, 1090, 460, 90, 0
    ]

    private static func mockDailyRange(from start: Date, to end: Date, range: ClosedRange<Double>) -> [DailyHealthData] {
        let calendar = Calendar.current
        var results: [DailyHealthData] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)
        while current <= endDay {
            results.append(DailyHealthData(date: current, value: Double.random(in: range)))
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return results
    }

    // MARK: - 运动会话（HKWorkout，会话级）

    /// 获取指定日期的运动会话列表（best-effort：错误回落空数组）
    func fetchWorkoutSessions(for date: Date) async -> [WorkoutSessionData] {
        if useMockData {
            return Self.mockWorkoutSessions(for: date)
        }
        switch await fetchWorkoutSessionsStrict(for: date) {
        case .value(let sessions): return sessions
        case .noData, .waitingForUnlock, .unavailable: return []
        }
    }

    /// 获取指定日期范围的运动会话列表（AI 快照/会话级行构造用，best-effort）
    func fetchWorkoutSessionsRange(from start: Date, to end: Date) async -> [WorkoutSessionData] {
        let calendar = Calendar.current
        var sessions: [WorkoutSessionData] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)

        while current <= endDay {
            if useMockData {
                sessions += Self.mockWorkoutSessions(for: current)
            } else if case .value(let list) = await fetchWorkoutSessionsStrict(for: current) {
                sessions += list
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return sessions
    }

    /// 一次运动的心率明细（懒加载：仅单次运动详情弹层触发）。
    /// 区间分析所需最大心率来自 HealthKit 生日（220−年龄），读不到回退 190 并标注估算。
    func fetchWorkoutHeartDetail(session: WorkoutSessionData) async -> WorkoutHeartDetail? {
        let maxHeartRate = Self.workoutMaxHeartRate(birthComponents: try? healthStore.dateOfBirthComponents())
        if useMockData {
            return Self.mockWorkoutHeartDetail(for: session, maxHeartRate: maxHeartRate)
        }
        guard let heartType = HKObjectType.quantityType(forIdentifier: .heartRate) else {
            return nil
        }
        let predicate = HKQuery.predicateForSamples(withStart: session.start, end: session.end, options: .strictStartDate)

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: heartType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                // 心率明细是尽力而为的展示数据：锁屏/查询失败按无心率处理（会话列表本身已由严格查询保障）
                let failure: HoloHealthQueryOutcome<WorkoutHeartDetail>? = HoloStrictHealthQueryService.failure(from: error)
                if failure != nil {
                    continuation.resume(returning: nil)
                    return
                }
                let unit = HKUnit.count().unitDivided(by: HKUnit.minute())
                let points = (samples as? [HKQuantitySample])?
                    .sorted { $0.startDate < $1.startDate }
                    .map { WorkoutHeartRatePoint(date: $0.startDate, bpm: $0.quantity.doubleValue(for: unit)) }
                    ?? []
                guard !points.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: WorkoutHeartDetail(
                    points: points,
                    zoneMinutes: WorkoutHeartZoneAnalyzer.zoneMinutes(points: points, maxHeartRate: maxHeartRate.value),
                    maxHeartRateUsed: maxHeartRate.value,
                    isEstimatedMaxHeartRate: maxHeartRate.isEstimated
                ))
            }
            healthStore.execute(query)
        }
    }

    /// 生日特征 → 估算最大心率（220−年龄；生日缺失/年龄越界回退 190 并标记估算）
    nonisolated static func workoutMaxHeartRate(birthComponents: DateComponents?) -> (value: Double, isEstimated: Bool) {
        WorkoutHeartZoneAnalyzer.estimatedMaxHeartRate(birthComponents: birthComponents)
    }

    /// HKWorkout → 会话模型映射。nonisolated：HKWorkout 属性读取线程安全，可在查询回调线程调用。
    nonisolated static func session(from workout: HKWorkout) -> WorkoutSessionData {
        let bpmUnit = HKUnit.count().unitDivided(by: HKUnit.minute())
        let heartStats = workout.statistics(for: HKQuantityType(.heartRate))
        return WorkoutSessionData(
            id: workout.uuid,
            start: workout.startDate,
            end: workout.endDate,
            activityTypeRaw: workout.workoutActivityType.rawValue,
            typeName: Self.workoutActivityTypeName(workout.workoutActivityType),
            distanceMeters: workout.totalDistance?.doubleValue(for: .meter()),
            kilocalories: workout.totalEnergyBurned?.doubleValue(for: .kilocalorie()),
            averageHeartRate: heartStats?.averageQuantity()?.doubleValue(for: bpmUnit),
            maxHeartRate: heartStats?.maximumQuantity()?.doubleValue(for: bpmUnit),
            sourceName: workout.sourceRevision.source.name
        )
    }

    /// 获取指定日期范围的每日运动会话聚合（AI 分析用；由会话列表折叠，口径与会话级一致）
    func fetchWorkoutsRange(from start: Date, to end: Date) async -> [DailyWorkoutData] {
        if useMockData {
            return Self.generateMockWorkoutRange(from: start, to: end)
        }

        let calendar = Calendar.current
        var results: [DailyWorkoutData] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)

        while current <= endDay {
            let data = await fetchWorkouts(for: current)
            results.append(data)
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return results
    }

    /// 获取指定日期的运动会话聚合（时长/次数/主要类型）（best-effort：错误回落 0）
    private func fetchWorkouts(for date: Date) async -> DailyWorkoutData {
        switch await fetchWorkoutsStrict(for: date) {
        case .value(let data): return data
        case .noData, .waitingForUnlock, .unavailable:
            return DailyWorkoutData(date: date, totalMinutes: 0, sessionCount: 0, topType: nil)
        }
    }

    /// 严格版日聚合：由会话级查询折叠而来。
    private func fetchWorkoutsStrict(for date: Date) async -> HoloHealthQueryOutcome<DailyWorkoutData> {
        switch await fetchWorkoutSessionsStrict(for: date) {
        case .value(let sessions):
            return .value(WorkoutSessionData.fold(sessions, on: date))
        case .noData:
            return .noData
        case .waitingForUnlock:
            return .waitingForUnlock
        case .unavailable(let error):
            return .unavailable(error)
        }
    }

    /// 严格版会话级查询（§7.1）：读取 HK 回调 error；无会话 → noData。
    /// 单次保留 HKWorkout 全部会话明细（起止/距离/能量/心率 statistics/来源）。
    private func fetchWorkoutSessionsStrict(for date: Date) async -> HoloHealthQueryOutcome<[WorkoutSessionData]> {
        let workoutType = HKObjectType.workoutType()

        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: date)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
            return .noData
        }

        let predicate = HKQuery.predicateForSamples(withStart: startOfDay, end: endOfDay, options: .strictStartDate)

        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: workoutType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                if let failure: HoloHealthQueryOutcome<[WorkoutSessionData]> = HoloStrictHealthQueryService.failure(from: error) {
                    continuation.resume(returning: failure)
                    return
                }
                let workouts = (samples as? [HKWorkout]) ?? []
                guard !workouts.isEmpty else {
                    continuation.resume(returning: .noData)
                    return
                }
                continuation.resume(returning: .value(workouts.map(Self.session(from:))))
            }
            healthStore.execute(query)
        }
    }

    // MARK: - Agent 严格范围查询（§7.1，P0-4）

    /// 严格版每日指标范围查询：任一天锁屏 → 整体 waitingForUnlock（不得伪装 0/空）；
    /// 无样本天不计入（覆盖天数自然反映真实可读范围）。UI best-effort 方法语义不变。
    func fetchDailyRangeStrict(for type: HealthMetricType, from start: Date, to end: Date) async -> HoloHealthQueryOutcome<[DailyHealthData]> {
        if useMockData {
            let mock = generateMockRangeData(for: type, from: start, to: end)
            return mock.isEmpty ? .noData : .value(mock)
        }

        let calendar = Calendar.current
        var daily: [HoloHealthQueryOutcome<DailyHealthData>] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)

        while current <= endDay {
            let outcome: HoloHealthQueryOutcome<Double>
            switch type {
            case .steps: outcome = await fetchStepsStrict(for: current)
            case .sleep: outcome = await fetchSleepStrict(for: current)
            case .standHours: outcome = await fetchStandTimeStrict(for: current)
            case .activeMinutes: outcome = await fetchActiveMinutesStrict(for: current)
            case .workout: outcome = await fetchWorkoutsStrict(for: current).map(\.totalMinutes)
            }
            daily.append(outcome.map { value in DailyHealthData(date: current, value: value) })
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return HoloStrictHealthQueryService.fold(daily)
    }

    /// 严格版睡眠明细范围查询：锁屏 → waitingForUnlock；无睡眠样本天不计入。
    func fetchSleepDetailRangeStrict(from start: Date, to end: Date) async -> HoloHealthQueryOutcome<[HealthSleepDetail]> {
        if useMockData {
            let calendar = Calendar.current
            var mock: [HealthSleepDetail] = []
            var wakeDay = calendar.startOfDay(for: start)
            let endDay = calendar.startOfDay(for: end)
            while wakeDay <= endDay {
                if let detail = Self.mockSleepDetail(forWakeDay: wakeDay) {
                    mock.append(detail)
                }
                guard let next = calendar.date(byAdding: .day, value: 1, to: wakeDay) else { break }
                wakeDay = next
            }
            return mock.isEmpty ? .noData : .value(mock)
        }

        let calendar = Calendar.current
        var daily: [HoloHealthQueryOutcome<HealthSleepDetail>] = []
        var wakeDay = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)

        while wakeDay <= endDay {
            daily.append(await fetchSleepDetailStrict(forWakeDay: wakeDay))
            guard let next = calendar.date(byAdding: .day, value: 1, to: wakeDay) else { break }
            wakeDay = next
        }
        return HoloStrictHealthQueryService.fold(daily)
    }

    /// 严格版运动会话范围查询：锁屏 → waitingForUnlock；无会话天不计入。
    func fetchWorkoutsRangeStrict(from start: Date, to end: Date) async -> HoloHealthQueryOutcome<[DailyWorkoutData]> {
        if useMockData {
            let mock = Self.generateMockWorkoutRange(from: start, to: end)
            return mock.isEmpty ? .noData : .value(mock)
        }

        let calendar = Calendar.current
        var daily: [HoloHealthQueryOutcome<DailyWorkoutData>] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)

        while current <= endDay {
            daily.append(await fetchWorkoutsStrict(for: current))
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return HoloStrictHealthQueryService.fold(daily)
    }

    /// HKWorkoutActivityType → 中文名（覆盖常见类型，未知统一「运动」）。
    /// nonisolated：纯映射无 actor 状态依赖。
    nonisolated static func workoutActivityTypeName(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "跑步"
        case .walking: return "步行"
        case .cycling: return "骑行"
        case .swimming: return "游泳"
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "力量训练"
        case .coreTraining: return "核心训练"
        case .yoga: return "瑜伽"
        case .pilates: return "普拉提"
        case .flexibility: return "拉伸"
        case .highIntensityIntervalTraining: return "HIIT"
        case .hiking: return "徒步"
        case .elliptical: return "椭圆机"
        case .rowing: return "划船"
        case .stairClimbing: return "爬楼梯"
        case .dance: return "舞蹈"
        case .martialArts: return "武术"
        case .basketball: return "篮球"
        case .soccer: return "足球"
        case .badminton: return "羽毛球"
        case .tennis: return "网球"
        case .tableTennis: return "乒乓球"
        default: return "运动"
        }
    }

    /// 生成模拟运动范围数据（模拟器无 HealthKit；由会话级 mock 折叠，口径与真实查询一致）
    private static func generateMockWorkoutRange(from start: Date, to end: Date) -> [DailyWorkoutData] {
        let calendar = Calendar.current
        var results: [DailyWorkoutData] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)

        while current <= endDay {
            results.append(WorkoutSessionData.fold(mockWorkoutSessions(for: current), on: current))
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return results
    }

    // MARK: - 模拟运动会话（模拟器无 HealthKit，按日种子化保证同日稳定）

    /// 常见运动类型池（raw = HKWorkoutActivityType.rawValue）
    nonisolated private static let mockWorkoutTypePool: [(raw: UInt, name: String, hasDistance: Bool)] = [
        (HKWorkoutActivityType.running.rawValue, "跑步", true),
        (HKWorkoutActivityType.walking.rawValue, "步行", true),
        (HKWorkoutActivityType.cycling.rawValue, "骑行", true),
        (HKWorkoutActivityType.traditionalStrengthTraining.rawValue, "力量训练", false),
        (HKWorkoutActivityType.yoga.rawValue, "瑜伽", false),
        (HKWorkoutActivityType.swimming.rawValue, "游泳", true)
    ]

    /// 某日的模拟运动会话（以日期为种子：同一天多次调用结果一致，跨天自然变化）
    nonisolated static func mockWorkoutSessions(for date: Date) -> [WorkoutSessionData] {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: date)
        var rng = SeededRandomNumberGenerator(seed: UInt64(bitPattern: Int64(day.timeIntervalSince1970)))

        guard rng.next(0...10) > 3 else { return [] } // 约 6/11 的天有运动
        let sessionCount = rng.next(1...2)
        var sessions: [WorkoutSessionData] = []
        for _ in 0..<sessionCount {
            let type = mockWorkoutTypePool[rng.next(0..<mockWorkoutTypePool.count)]
            let startHour = rng.next(7...20)
            let startMinute = rng.next(0...50)
            let minutes = Double(rng.next(25...70))
            let start = day.addingTimeInterval(TimeInterval(startHour * 3600 + startMinute * 60))
            let averageHeartRate = Double(rng.next(115...160))
            sessions.append(WorkoutSessionData(
                id: UUID(),
                start: start,
                end: start.addingTimeInterval(minutes * 60),
                activityTypeRaw: type.raw,
                typeName: type.name,
                distanceMeters: type.hasDistance ? Double(rng.next(20...90)) * 100 : nil,
                kilocalories: Double(rng.next(150...480)),
                averageHeartRate: averageHeartRate,
                maxHeartRate: averageHeartRate + Double(rng.next(15...35)),
                sourceName: "Apple Watch"
            ))
        }
        return sessions.sorted { $0.start < $1.start }
    }

    /// 模拟心率曲线：热身 → 顶峰 → 放松三段式（每 60 秒一个样本点）
    nonisolated static func mockWorkoutHeartDetail(
        for session: WorkoutSessionData,
        maxHeartRate: (value: Double, isEstimated: Bool)
    ) -> WorkoutHeartDetail {
        let totalMinutes = max(session.minutes, 5)
        let average = session.averageHeartRate ?? 135
        let points = stride(from: 0.0, through: totalMinutes, by: 1.0).map { minute -> WorkoutHeartRatePoint in
            let progress = minute / totalMinutes
            // 三段式：前 20% 爬坡、中段峰值平台、后 30% 放松
            let curve: Double
            switch progress {
            case ..<0.2: curve = 0.6 + progress / 0.2 * 0.35
            case 0.2..<0.7: curve = 0.95
            default: curve = 0.95 - (progress - 0.7) / 0.3 * 0.4
            }
            return WorkoutHeartRatePoint(date: session.start.addingTimeInterval(minute * 60), bpm: average * curve)
        }
        return WorkoutHeartDetail(
            points: points,
            zoneMinutes: WorkoutHeartZoneAnalyzer.zoneMinutes(points: points, maxHeartRate: maxHeartRate.value),
            maxHeartRateUsed: maxHeartRate.value,
            isEstimatedMaxHeartRate: maxHeartRate.isEstimated
        )
    }

    // MARK: - 私有方法 - 模拟数据

    /// 加载模拟今日数据
    private func loadMockTodayData() async {
        let sessions = Self.mockWorkoutSessions(for: Date())
        let metrics = Self.mockDailyMetrics(for: Date())
        await MainActor.run {
            self.todaySteps = metrics.steps
            self.todaySleep = metrics.sleep
            self.todayStandHours = metrics.stand
            self.todayActiveMinutes = metrics.active
            self.todayWorkoutMinutes = WorkoutSessionData.fold(sessions, on: Date()).totalMinutes
            self.stepsAvailability = .available
            self.sleepAvailability = .available
            self.standAvailability = .available
            self.activeMinutesAvailability = .available
            self.workoutAvailability = self.todayWorkoutMinutes > 0 ? .available : .noData
            self.dataSourceState = .connected
        }
    }

    /// 模拟单日数据：四指标与运动会话都按日种子化（同一天跨启动稳定，QA 可复现、截图可比）
    private func mockDayData(for date: Date) -> HealthDayData {
        let metrics = Self.mockDailyMetrics(for: date)
        var data = HealthDayData()
        data.steps = metrics.steps
        data.sleep = metrics.sleep
        data.standHours = metrics.stand
        data.activeMinutes = metrics.active
        data.workoutSessions = Self.mockWorkoutSessions(for: date)
        data.workoutMinutes = WorkoutSessionData.fold(data.workoutSessions, on: date).totalMinutes
        return data
    }

    /// 按日种子化的四指标模拟值（步数/睡眠/站立/活动）
    nonisolated static func mockDailyMetrics(for date: Date) -> (steps: Double, sleep: Double, stand: Double, active: Double) {
        var rng = SeededRandomNumberGenerator(seed: UInt64(bitPattern: Int64(Calendar.current.startOfDay(for: date).timeIntervalSince1970)) &+ 0x9E3779B1)
        let steps = Double(rng.next(5000...12000))
        let stand = Double(rng.next(8...14))
        let active = Double(rng.next(18...55))
        let sleep = screenshotCuratedSleep(for: date)
            ?? Double(rng.next(5...9)) + Double(rng.next(0...9)) / 10.0
        return (steps, sleep, stand, active)
    }

    /// 「intro-week」截图剧本的睡眠策展：本周平均 6.0h，上周 7.4h，支撑“这一周晚睡”的叙事。
    /// 仅在 App Store 截图模式 + intro-week 剧本下生效，其余场景不改变按日种子化的随机行为。
    nonisolated private static func screenshotCuratedSleep(for date: Date) -> Double? {
        #if DEBUG && targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        guard env["HOLO_APP_STORE_SCREENSHOT_MODE"] == "1",
              env["HOLO_APP_STORE_SCREENSHOT_STORY"] == "intro-week" else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        switch formatter.string(from: date) {
        case "2026-09-14": return 7.2
        case "2026-09-15": return 7.6
        case "2026-09-16": return 7.3
        case "2026-09-17": return 7.5
        case "2026-09-18": return 7.4
        case "2026-09-19": return 7.1
        case "2026-09-20": return 7.7
        case "2026-09-21": return 5.6
        case "2026-09-22": return 6.1
        case "2026-09-23": return 6.4
        case "2026-09-24": return 5.3
        case "2026-09-25": return 6.0
        case "2026-09-26": return 6.3
        case "2026-09-27": return 6.5
        default: return nil
        }
        #else
        return nil
        #endif
    }

    /// 生成模拟周数据
    private func generateMockWeeklyData(for type: HealthMetricType, endingOn endDate: Date = Date()) -> [DailyHealthData] {
        let calendar = Calendar.current

        return (0..<7).reversed().compactMap { offset -> DailyHealthData? in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: endDate) else {
                return nil
            }

            let value: Double
            switch type {
            case .steps:
                value = Self.mockDailyMetrics(for: date).steps
            case .sleep:
                value = Self.mockDailyMetrics(for: date).sleep
            case .standHours:
                value = Self.mockDailyMetrics(for: date).stand
            case .activeMinutes:
                value = Self.mockDailyMetrics(for: date).active
            case .workout:
                value = WorkoutSessionData.fold(Self.mockWorkoutSessions(for: date), on: date).totalMinutes
            }

            return DailyHealthData(date: date, value: value)
        }
    }

    /// 生成模拟日期范围数据
    private func generateMockRangeData(for type: HealthMetricType, from start: Date, to end: Date) -> [DailyHealthData] {
        let calendar = Calendar.current
        var results: [DailyHealthData] = []
        var current = calendar.startOfDay(for: start)
        let endDay = calendar.startOfDay(for: end)

        while current <= endDay {
            let value: Double
            switch type {
            case .steps: value = Self.mockDailyMetrics(for: current).steps
            case .sleep: value = Self.mockDailyMetrics(for: current).sleep
            case .standHours: value = Self.mockDailyMetrics(for: current).stand
            case .activeMinutes: value = Self.mockDailyMetrics(for: current).active
            case .workout: value = WorkoutSessionData.fold(Self.mockWorkoutSessions(for: current), on: current).totalMinutes
            }
            results.append(DailyHealthData(date: current, value: value))
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }
        return results
    }

    /// 核心只读类型，用于核对系统是否登记过基础健康权限，避免因版本新增冷门指标而把老用户退回引导页
    private var coreReadTypes: [HKObjectType] {
        [
            HKObjectType.quantityType(forIdentifier: .stepCount),
            HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
            HKObjectType.workoutType()
        ].compactMap { $0 }
    }

    private var readTypes: [HKObjectType] {
        [
            HKObjectType.quantityType(forIdentifier: .stepCount),
            HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
            HKObjectType.categoryType(forIdentifier: .appleStandHour),
            HKObjectType.quantityType(forIdentifier: .appleExerciseTime),
            HKObjectType.quantityType(forIdentifier: .activeEnergyBurned),
            HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning),
            HKObjectType.quantityType(forIdentifier: .bodyMass),
            HKObjectType.quantityType(forIdentifier: .bodyFatPercentage),
            // 二期体征三项（需 Apple Watch 产生数据）
            HKObjectType.quantityType(forIdentifier: .restingHeartRate),
            HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN),
            HKObjectType.quantityType(forIdentifier: .respiratoryRate),
            // 运动会话级分析：心率样本（曲线/区间）与生日（估算最大心率分区）
            HKObjectType.quantityType(forIdentifier: .heartRate),
            HKObjectType.characteristicType(forIdentifier: .dateOfBirth),
            HKObjectType.workoutType()
        ].compactMap { $0 }
    }

    private var hasAnyFetchedData: Bool {
        todaySteps > 0 || todaySleep > 0 || (lastNightSleep?.totalAsleepHours ?? 0) > 0 || todayStandHours > 0 || todayActiveMinutes > 0 || todayWorkoutMinutes > 0
    }

    /// 根据当日指标可用性与系统新增权限状态，决定数据源状态。
    /// 苹果隐私机制下 App 无法区分「未授权」与「已授权但今日暂无数据」，因此不能用当日某项为 0 推断「部分连接」；
    /// 仅当系统明确存在尚未请求过的新增读取类型（hasPendingNewReadTypes）时才展示 .partiallyConnected。
    nonisolated static func resolveDataSourceStateAfterFetch(
        hasRequestedPermission: Bool,
        hasPendingNewReadTypes: Bool,
        hasAnyAvailableMetric: Bool,
        currentState: HealthDataSourceState
    ) -> HealthDataSourceState {
        if hasPendingNewReadTypes && (hasRequestedPermission || hasAnyAvailableMetric) {
            return .partiallyConnected
        }
        if hasAnyAvailableMetric || hasRequestedPermission {
            return .connected
        }
        return currentState
    }

    private func updateAvailabilityAfterFetch() {
        stepsAvailability = todaySteps > 0 ? .available : .noData
        sleepAvailability = todaySleep > 0 ? .available : .noData
        activeMinutesAvailability = todayActiveMinutes > 0 ? .available : .noData
        // 当日没有运动是正常状态，不参与数据覆盖判定
        workoutAvailability = todayWorkoutMinutes > 0 ? .available : .noData

        if todayStandHours > 0 {
            standAvailability = .available
        } else if todayActiveMinutes > 0 {
            standAvailability = .unsupported
        } else {
            standAvailability = .noData
        }

        let hasAnyAvailable =
            stepsAvailability == .available
            || sleepAvailability == .available
            || standAvailability == .available
            || standAvailability == .unsupported
            || workoutAvailability == .available

        let nextState = Self.resolveDataSourceStateAfterFetch(
            hasRequestedPermission: hasRequestedPermission,
            hasPendingNewReadTypes: hasPendingNewReadTypes,
            hasAnyAvailableMetric: hasAnyAvailable,
            currentState: dataSourceState
        )
        dataSourceState = nextState
        if nextState == .connected || nextState == .partiallyConnected {
            isAuthorized = true
        }
    }

    var dashboardSnapshot: HealthDashboardSnapshot {
        // 睡眠环走按记录结束日归属的当日总睡眠（主睡眠 + 可采信小睡/额外睡眠），与首页/详情/7天趋势同源
        let totalSleepHours = lastNightSleep?.totalAsleepHours
        return HealthDashboardSnapshot(
            steps: HealthMetricSnapshot(
                type: .steps,
                value: todaySteps,
                availability: stepsAvailability
            ),
            sleep: HealthMetricSnapshot(
                type: .sleep,
                value: totalSleepHours ?? 0,
                availability: totalSleepHours != nil ? .available : .noData
            ),
            workout: HealthMetricSnapshot(
                type: .workout,
                value: todayWorkoutMinutes,
                availability: workoutAvailability
            ),
            standOrActivity: HealthDashboardSnapshot.standOrActivitySnapshot(
                standHours: todayStandHours,
                activeMinutes: todayActiveMinutes,
                standAvailability: standAvailability
            ),
            dataSourceState: dataSourceState
        )
    }

    // MARK: - 目标健康指标

    func fetchGoalMetric(kind: GoalHealthMetricKind, since start: Date, before cutoff: Date, firstSample: Bool = false) async -> HoloHealthQueryOutcome<GoalHealthSample> {
        guard useMockData || HKHealthStore.isHealthDataAvailable() else {
            return .unavailable(.recoverable(String(localized: "这台设备无法读取苹果健康")))
        }
        switch kind {
        case .sleepHours, .sleepAverage:
            return await fetchGoalSleep(kind: kind, before: cutoff)
        case .bodyMass, .bodyFatPercentage:
            guard !useMockData else { return .noData }
            let isWeight = kind == .bodyMass
            let identifier: HKQuantityTypeIdentifier = isWeight ? .bodyMass : .bodyFatPercentage
            let unit: HKUnit = isWeight ? .gramUnit(with: .kilo) : .percent()
            return await fetchGoalQuantity(identifier, unit: unit, from: firstSample ? start : nil, before: cutoff, firstSample: firstSample)
                .map { GoalHealthSample(value: $0.value * (isWeight ? 1 : 100), date: $0.date) }
        case .workoutMinutes:
            return await fetchGoalWorkoutMinutes(from: start, before: cutoff)
        case .stepCount, .distanceWalkingRunning, .activeEnergyBurned:
            if useMockData {
                let type: HealthMetricType = kind == .stepCount ? .steps : .activeMinutes
                guard kind == .stepCount || kind == .activeEnergyBurned else { return .noData }
                if kind == .activeEnergyBurned {
                    return await fetchEnergyRangeStrict(from: start, to: cutoff).map {
                        GoalHealthSample(value: $0.reduce(0) { $0 + $1.value }, date: nil)
                    }
                }
                return await fetchDailyRangeStrict(for: type, from: start, to: cutoff).map {
                    GoalHealthSample(value: $0.reduce(0) { $0 + $1.value }, date: nil)
                }
            }
            switch kind {
            case .stepCount: return await fetchGoalQuantity(.stepCount, unit: .count(), from: start, before: cutoff)
            case .distanceWalkingRunning: return await fetchGoalQuantity(.distanceWalkingRunning, unit: .meterUnit(with: .kilo), from: start, before: cutoff)
            default: return await fetchGoalQuantity(.activeEnergyBurned, unit: .kilocalorie(), from: start, before: cutoff)
            }
        }
    }

    private func fetchGoalSleep(kind: GoalHealthMetricKind, before cutoff: Date) async -> HoloHealthQueryOutcome<GoalHealthSample> {
        let calendar = Calendar.current
        let count = kind == .sleepAverage ? 7 : 1
        let endDay = calendar.startOfDay(for: cutoff)
        guard let startDay = calendar.date(byAdding: .day, value: 1 - count, to: endDay) else { return .noData }
        switch await fetchNightSleepRangeStrict(from: startDay, to: endDay) {
        case .value(let nights):
            let completed: [(hours: Double, latestEnd: Date)] = nights.compactMap { record in
                let valid = record.confirmedSessions.filter {
                    $0.asleepEnd < cutoff && $0.asleepHours > 0 && !$0.excludedFromTrends && !$0.possiblyIncomplete
                }
                guard let latestEnd = valid.map(\.asleepEnd).max() else { return nil }
                let totalHours = valid.reduce(0.0) { $0 + $1.asleepHours }
                return (hours: totalHours, latestEnd: latestEnd)
            }
            guard let latest = completed.map(\.latestEnd).max() else { return .noData }
            return .value(GoalHealthSample(
                value: completed.reduce(0.0) { $0 + $1.hours } / Double(completed.count),
                date: latest,
                coveredNights: count == 7 ? completed.count : nil
            ))
        case .noData: return .noData
        case .waitingForUnlock: return .waitingForUnlock
        case .unavailable(let error): return .unavailable(error)
        }
    }

    private func fetchGoalQuantity(
        _ identifier: HKQuantityTypeIdentifier, unit: HKUnit, from start: Date?, before cutoff: Date, firstSample: Bool = false
    ) async -> HoloHealthQueryOutcome<GoalHealthSample> {
        guard let type = HKQuantityType.quantityType(forIdentifier: identifier) else { return .noData }
        if let start, start >= cutoff { return .noData }
        let datePredicate = HKQuery.predicateForSamples(
            withStart: start, end: cutoff, options: start == nil ? .strictEndDate : [.strictStartDate, .strictEndDate]
        )
        return await withCheckedContinuation { continuation in
            if start != nil && !firstSample {
                let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: datePredicate, options: .cumulativeSum) { _, result, error in
                    if let failure: HoloHealthQueryOutcome<GoalHealthSample> = HoloStrictHealthQueryService.failure(from: error) {
                        continuation.resume(returning: failure)
                    } else if let quantity = result?.sumQuantity() {
                        continuation.resume(returning: .value(GoalHealthSample(value: quantity.doubleValue(for: unit), date: nil)))
                    } else {
                        continuation.resume(returning: .noData)
                    }
                }
                healthStore.execute(query)
            } else {
                let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: firstSample)
                let query = HKSampleQuery(sampleType: type, predicate: datePredicate, limit: 1, sortDescriptors: [sort]) { _, samples, error in
                    if let failure: HoloHealthQueryOutcome<GoalHealthSample> = HoloStrictHealthQueryService.failure(from: error) {
                        continuation.resume(returning: failure)
                    } else if let sample = samples?.first as? HKQuantitySample {
                        continuation.resume(returning: .value(GoalHealthSample(value: sample.quantity.doubleValue(for: unit), date: sample.endDate)))
                    } else {
                        continuation.resume(returning: .noData)
                    }
                }
                healthStore.execute(query)
            }
        }
    }

    private func fetchGoalWorkoutMinutes(from start: Date, before cutoff: Date) async -> HoloHealthQueryOutcome<GoalHealthSample> {
        guard start < cutoff else { return .noData }
        if useMockData {
            let sessions = await fetchWorkoutSessionsRange(from: start, to: cutoff)
            let included = sessions.filter { $0.start >= start && $0.end < cutoff }
            guard let latest = included.map(\.end).max() else { return .noData }
            return .value(GoalHealthSample(value: included.reduce(0) { $0 + $1.minutes }, date: latest))
        }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: cutoff, options: [.strictStartDate, .strictEndDate])
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: .workoutType(), predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, error in
                if let failure: HoloHealthQueryOutcome<GoalHealthSample> = HoloStrictHealthQueryService.failure(from: error) {
                    continuation.resume(returning: failure)
                } else {
                    let workouts = (samples as? [HKWorkout]) ?? []
                    if let latest = workouts.map(\.endDate).max() {
                        let minutes = workouts.reduce(0) { $0 + $1.endDate.timeIntervalSince($1.startDate) / 60 }
                        continuation.resume(returning: .value(GoalHealthSample(value: minutes, date: latest)))
                    } else {
                        continuation.resume(returning: .noData)
                    }
                }
            }
            healthStore.execute(query)
        }
    }

    // MARK: - 身体负荷（方向 A · 刻度留痕 · 算法 2.0）

    /// 获取指定日期的「身体负荷」快照：
    /// 2.0 升级：全量睡眠排除（含回笼觉/午睡/跨日早睡）+ 2 分钟去重步数去噪 +
    /// 跨午夜运动与动态冷静期 + 60 天单飞历史基线精确分轨 + 双信号联合评分。
    func fetchBodyLoadSnapshot(
        for date: Date,
        nightRecord: HealthNightSleepRecord?,
        workouts: [WorkoutSessionData],
        vitals30Days: [DailyVitals]
    ) async -> BodyLoadDaySnapshot {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)
        let mainSession = nightRecord?.mainSession
        let extraSessions = nightRecord?.extraSessions ?? []
        let isToday = calendar.isDateInToday(dayStart)

        if useMockData {
            var nightVitals: HealthNightVitals?
            if let mainSession, case .value(let vitals) = await fetchNightVitals(for: mainSession) {
                nightVitals = vitals
            }
            let mock = Self.mockBodyLoadInputs(for: dayStart, calendar: calendar)
            let effectiveWorkouts = mock.workouts ?? workouts
            return HealthBodyLoadAnalyzer.analyze(
                date: dayStart,
                sleepSession: mainSession,
                extraSleepSessions: extraSessions,
                nightVitals: nightVitals,
                daytimeHRVSamples: mock.hrv,
                daytimeHeartRates: mock.heartRates,
                workoutSessions: effectiveWorkouts,
                baselineDailyVitals: vitals30Days,
                isToday: isToday,
                calendar: calendar
            )
        }

        let todayStart = calendar.startOfDay(for: Date())
        let neededHistoryStart = calendar.date(byAdding: .day, value: -HealthThresholds.vitalsWindowDays, to: dayStart) ?? dayStart
        let span = HealthSleepSampleAggregator.Interval(start: dayStart, end: dayEnd)

        async let hrvOutcome = fetchQuantitySamples(
            .heartRateVariabilitySDNN,
            unit: HKUnit.secondUnit(with: .milli),
            in: span
        )
        async let hrOutcome = fetchQuantitySamples(
            .heartRate,
            unit: HKUnit.count().unitDivided(by: .minute()),
            in: span
        )
        async let stepBucketsTask = fetchDeduplicatedStepBuckets(from: dayStart, to: dayEnd)
        async let rawAsleepTask = fetchRawAsleepIntervals(from: dayStart, to: dayEnd)
        async let midnightWorkoutsTask = fetchWorkoutsOverlapping(
            from: dayStart.addingTimeInterval(-3600),
            to: dayStart
        )
        async let baselineHistoryTask = fetchBodyLoadBaselineHistory(
            neededStart: neededHistoryStart,
            todayStart: todayStart,
            calendar: calendar
        )

        let nightVitals: HealthNightVitals?
        if let mainSession, case .value(let resolved) = await fetchNightVitals(for: mainSession) {
            nightVitals = resolved
        } else {
            nightVitals = nil
        }

        let (resolvedHRV, resolvedHR, stepBuckets, rawAsleep, midnightWorkouts, baselineHistory) = await (
            hrvOutcome,
            hrOutcome,
            stepBucketsTask,
            rawAsleepTask,
            midnightWorkoutsTask,
            baselineHistoryTask
        )

        let hrvSamples: [HealthVitalSample] = {
            if case .value(let items) = resolvedHRV { return items }
            return []
        }()
        let hrSamples: [HealthVitalSample] = {
            if case .value(let items) = resolvedHR { return items }
            return []
        }()

        // 合并当日运动与跨午夜运动（按 id 去重）
        var mergedWorkouts = workouts
        let existingIDs = Set(workouts.map(\.id))
        for session in midnightWorkouts where !existingIDs.contains(session.id) {
            mergedWorkouts.append(session)
        }

        return HealthBodyLoadAnalyzer.analyze(
            date: dayStart,
            sleepSession: mainSession,
            extraSleepSessions: extraSessions,
            rawAsleepIntervals: rawAsleep,
            nightVitals: nightVitals,
            daytimeHRVSamples: hrvSamples,
            daytimeHeartRates: hrSamples,
            stepBuckets: stepBuckets,
            workoutSessions: mergedWorkouts,
            baselineDailyVitals: vitals30Days,
            historicalHRVSamples: baselineHistory.hrvSamples,
            historicalAsleepIntervals: baselineHistory.asleepIntervals,
            isToday: isToday,
            calendar: calendar
        )
    }

    /// 60 天历史 HRV + 原始睡着态单飞缓存（windowEnd 严格取 todayStart，防当天实时采样污染历史基线）
    private func fetchBodyLoadBaselineHistory(
        neededStart: Date,
        todayStart: Date,
        calendar: Calendar
    ) async -> BodyLoadBaselineCache {
        if let cached = bodyLoadBaselineCache,
           cached.cachedOnDay == todayStart,
           cached.windowStart <= neededStart,
           cached.windowEnd >= todayStart {
            return cached
        }

        if let inFlight = bodyLoadBaselineInFlight,
           inFlight.windowStart <= neededStart,
           inFlight.windowEnd >= todayStart {
            return await inFlight.task.value
        }

        let defaultStart = calendar.date(byAdding: .day, value: -60, to: todayStart) ?? todayStart
        let extendedNeeded = calendar.date(byAdding: .day, value: -30, to: neededStart) ?? neededStart
        let fetchStart = min(defaultStart, extendedNeeded)
        let fetchEnd = todayStart

        let task = Task<BodyLoadBaselineCache, Never> { [weak self] in
            guard let self else {
                return BodyLoadBaselineCache(
                    windowStart: fetchStart,
                    windowEnd: fetchEnd,
                    cachedOnDay: todayStart,
                    hrvSamples: [],
                    asleepIntervals: []
                )
            }
            let span = HealthSleepSampleAggregator.Interval(start: fetchStart, end: fetchEnd)
            async let hrvOutcome = self.fetchQuantitySamples(
                .heartRateVariabilitySDNN,
                unit: HKUnit.secondUnit(with: .milli),
                in: span
            )
            async let asleepIntervals = self.fetchRawAsleepIntervals(from: fetchStart, to: fetchEnd)

            let (resolvedHRV, resolvedAsleep) = await (hrvOutcome, asleepIntervals)
            let samples: [HealthVitalSample] = {
                if case .value(let items) = resolvedHRV { return items }
                return []
            }()
            return BodyLoadBaselineCache(
                windowStart: fetchStart,
                windowEnd: fetchEnd,
                cachedOnDay: todayStart,
                hrvSamples: samples,
                asleepIntervals: resolvedAsleep
            )
        }

        bodyLoadBaselineInFlight = (fetchStart, fetchEnd, task)
        let result = await task.value
        bodyLoadBaselineCache = result
        if bodyLoadBaselineInFlight?.windowStart == fetchStart && bodyLoadBaselineInFlight?.windowEnd == fetchEnd {
            bodyLoadBaselineInFlight = nil
        }
        return result
    }

    /// 拉取时间区间内真实「睡着态」归并区间（严格剔除 inBed 与 awake，防躺床刷手机误杀）
    private func fetchRawAsleepIntervals(from start: Date, to end: Date) async -> [BodyLoadTimeInterval] {
        guard end > start,
              let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else {
            return []
        }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let raw: [BodyLoadTimeInterval] = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, samples, error in
                guard error == nil, let categorySamples = samples as? [HKCategorySample] else {
                    continuation.resume(returning: [])
                    return
                }
                let intervals = categorySamples.compactMap { sample -> BodyLoadTimeInterval? in
                    guard Self.isAsleepCategoryValue(sample.value), sample.endDate > sample.startDate else {
                        return nil
                    }
                    return BodyLoadTimeInterval(start: sample.startDate, end: sample.endDate)
                }
                continuation.resume(returning: intervals)
            }
            healthStore.execute(query)
        }
        return HealthBodyLoadAnalyzer.mergeIntervals(raw, mergeGap: 15 * 60)
    }

    private nonisolated static func isAsleepCategoryValue(_ rawValue: Int) -> Bool {
        guard let value = HKCategoryValueSleepAnalysis(rawValue: rawValue) else { return false }
        switch value {
        case .asleepUnspecified, .asleepCore, .asleepDeep, .asleepREM:
            return true
        case .inBed, .awake:
            return false
        @unknown default:
            return false
        }
    }

    /// 使用 HKStatisticsCollectionQuery(.cumulativeSum) 获取 2 分钟原生去重步数桶（杜绝 Watch+iPhone 双源翻倍）
    private func fetchDeduplicatedStepBuckets(from dayStart: Date, to dayEnd: Date) async -> [BodyLoadStepBucket] {
        guard dayEnd > dayStart,
              let stepType = HKObjectType.quantityType(forIdentifier: .stepCount) else {
            return []
        }
        let predicate = HKQuery.predicateForSamples(withStart: dayStart, end: dayEnd, options: .strictStartDate)
        return await withCheckedContinuation { continuation in
            let query = HKStatisticsCollectionQuery(
                quantityType: stepType,
                quantitySamplePredicate: predicate,
                options: .cumulativeSum,
                anchorDate: dayStart,
                intervalComponents: DateComponents(minute: 2)
            )
            query.initialResultsHandler = { _, results, error in
                guard error == nil, let results else {
                    continuation.resume(returning: [])
                    return
                }
                var buckets: [BodyLoadStepBucket] = []
                let enumEnd = dayEnd.addingTimeInterval(-1)
                guard enumEnd >= dayStart else {
                    continuation.resume(returning: [])
                    return
                }
                results.enumerateStatistics(from: dayStart, to: enumEnd) { stats, _ in
                    guard stats.startDate >= dayStart, stats.startDate < dayEnd else { return }
                    let count = stats.sumQuantity()?.doubleValue(for: .count()) ?? 0
                    if count > 0 {
                        buckets.append(BodyLoadStepBucket(start: stats.startDate, end: stats.endDate, steps: count))
                    }
                }
                continuation.resume(returning: buckets)
            }
            healthStore.execute(query)
        }
    }

    /// 补查与给定区间有交集的运动记录（用于捕获昨晚跨零点运动及其次日凌晨冷静期）
    private func fetchWorkoutsOverlapping(from start: Date, to end: Date) async -> [WorkoutSessionData] {
        guard end > start else { return [] }
        let workoutType = HKObjectType.workoutType()
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: workoutType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, samples, error in
                guard error == nil, let workouts = samples as? [HKWorkout] else {
                    continuation.resume(returning: [])
                    return
                }
                continuation.resume(returning: workouts.map(Self.session(from:)))
            }
            healthStore.execute(query)
        }
    }

    /// 模拟器确定性身体负荷采样（与真实分析器共用同一套逻辑，按日期稳定演示紧绷/放松/稀疏三种日常态）。
    nonisolated private static func mockBodyLoadInputs(
        for dayStart: Date,
        calendar: Calendar
    ) -> (hrv: [HealthVitalSample], heartRates: [HealthVitalSample], workouts: [WorkoutSessionData]?) {
        let todayStart = calendar.startOfDay(for: Date())
        let daysAgo = calendar.dateComponents([.day], from: dayStart, to: todayStart).day ?? 0
        func at(_ hour: Int, _ minute: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: dayStart)
                ?? dayStart.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
        }

        let pattern = ((daysAgo % 3) + 3) % 3
        switch pattern {
        case 0:
            // 今天：上午平稳、午间步行排除、15:20 与 16:45 两次紧绷、晚间回落
            let walk = WorkoutSessionData(
                id: UUID(),
                start: at(12, 24),
                end: at(13, 12),
                activityTypeRaw: HKWorkoutActivityType.walking.rawValue,
                typeName: "步行",
                distanceMeters: 2800,
                kilocalories: 135,
                averageHeartRate: 108,
                maxHeartRate: 122,
                sourceName: "Apple Watch"
            )
            return (
                hrv: [
                    HealthVitalSample(date: at(8, 30), value: 49),
                    HealthVitalSample(date: at(11, 12), value: 46),
                    HealthVitalSample(date: at(15, 20), value: 35),
                    HealthVitalSample(date: at(16, 45), value: 29),
                    HealthVitalSample(date: at(19, 24), value: 47)
                ],
                heartRates: [
                    HealthVitalSample(date: at(8, 30), value: 60),
                    HealthVitalSample(date: at(15, 20), value: 74),
                    HealthVitalSample(date: at(16, 45), value: 78)
                ],
                workouts: [walk]
            )
        case 1:
            // 昨天：充沛恢复 + 全天放松/平稳
            let run = WorkoutSessionData(
                id: UUID(),
                start: at(16, 0),
                end: at(16, 38),
                activityTypeRaw: HKWorkoutActivityType.running.rawValue,
                typeName: "跑步",
                distanceMeters: 6200,
                kilocalories: 390,
                averageHeartRate: 148,
                maxHeartRate: 168,
                sourceName: "Apple Watch"
            )
            return (
                hrv: [
                    HealthVitalSample(date: at(8, 12), value: 60),
                    HealthVitalSample(date: at(10, 48), value: 57),
                    HealthVitalSample(date: at(14, 10), value: 50),
                    HealthVitalSample(date: at(17, 30), value: 56),
                    HealthVitalSample(date: at(21, 0), value: 59)
                ],
                heartRates: [
                    HealthVitalSample(date: at(8, 12), value: 56),
                    HealthVitalSample(date: at(14, 10), value: 62)
                ],
                workouts: [run]
            )
        default:
            // 前天：仅 2 次采样（验证空白留白）
            return (
                hrv: [
                    HealthVitalSample(date: at(9, 36), value: 52),
                    HealthVitalSample(date: at(19, 48), value: 47)
                ],
                heartRates: [],
                workouts: []
            )
        }
    }

}

// MARK: - Notification

extension Notification.Name {
    static let healthDataDidChange = Notification.Name("healthDataDidChange")
}

// MARK: - HealthError

/// 健康数据错误
enum HealthError: LocalizedError {
    case healthKitNotAvailable
    case authorizationDenied
    case dataNotAvailable

    var errorDescription: String? {
        switch self {
        case .healthKitNotAvailable:
            return String(localized: "健康功能暂不支持 iPad 和 Mac")
        case .authorizationDenied:
            return String(localized: "未获得健康数据访问权限")
        case .dataNotAvailable:
            return String(localized: "健康数据不可用")
        }
    }
}
