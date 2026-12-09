//
//  HoloSharedUnderstandingSnapshot.swift
//  Holo
//
//  共享理解底座 Phase 1：每日理解快照构建器与输出安全/事实终检器（纯 Swift）。
//
//  职责：
//  - 为「今天」及跨端推理提供单一真源快照（工作日/周末、睡眠覆盖率、可控消费、习惯节律、活跃短期事件、画像规则）。
//  - 强制分离本机槽位数字与远端脱敏摘要。
//  - 在输出落库/展示前核验：缺失睡眠时禁止臆测起床时间、未在本地槽位支撑的数字禁止编造、清洗英文时段词。
//

import Foundation

nonisolated struct TodayEventPromptItem: Codable, Equatable, Sendable {
    var eventID: String
    var kind: ShortTermEventKind
    var sourceDomain: String
    var timeLabel: String
    var summary: String
    var recordedDay: String? = nil
    var recordedWeekday: String? = nil

    init(
        eventID: String,
        kind: ShortTermEventKind,
        sourceDomain: String,
        timeLabel: String,
        summary: String,
        recordedDay: String? = nil,
        recordedWeekday: String? = nil
    ) {
        self.eventID = eventID
        self.kind = kind
        self.sourceDomain = sourceDomain
        self.timeLabel = timeLabel
        self.summary = summary
        self.recordedDay = recordedDay
        self.recordedWeekday = recordedWeekday
    }
}

nonisolated struct TodayTaskPromptItem: Codable, Equatable, Sendable {
    var taskID: String
    var title: String
    var isOverdue: Bool
}

nonisolated struct HoloSharedUnderstandingSnapshot: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var dayKey: String
    var weekday: String? = nil
    var isWeekend: Bool
    var sleepCoverage: FeatureCoverage
    var financeDiscretionary: FinanceDiscretionarySummary
    var habitRhythms: [HabitRhythmProfile]
    var activeTodayEvents: [TodayEventPromptItem]
    var todayTasks: [TodayTaskPromptItem]
    var temporarilySkippedKeys: [String]
    var confirmedPortraitHints: [String]
    var rejectedPortraitStatements: [String]
    /// 仅供本机回填、确定性文案展示与输出数字核验使用的真值槽位。
    var localSlots: [String: String]

    init(
        schemaVersion: Int,
        dayKey: String,
        isWeekend: Bool,
        sleepCoverage: FeatureCoverage,
        financeDiscretionary: FinanceDiscretionarySummary,
        habitRhythms: [HabitRhythmProfile],
        activeTodayEvents: [TodayEventPromptItem],
        todayTasks: [TodayTaskPromptItem] = [],
        temporarilySkippedKeys: [String],
        confirmedPortraitHints: [String],
        rejectedPortraitStatements: [String],
        localSlots: [String: String],
        weekday: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.dayKey = dayKey
        self.weekday = weekday
        self.isWeekend = isWeekend
        self.sleepCoverage = sleepCoverage
        self.financeDiscretionary = financeDiscretionary
        self.habitRhythms = habitRhythms
        self.activeTodayEvents = activeTodayEvents
        self.todayTasks = todayTasks
        self.temporarilySkippedKeys = temporarilySkippedKeys
        self.confirmedPortraitHints = confirmedPortraitHints
        self.rejectedPortraitStatements = rejectedPortraitStatements
        self.localSlots = localSlots
    }
}

nonisolated enum HoloSharedUnderstandingSnapshotBuilder {

    static func build(
        now: Date,
        calendar: Calendar = .current,
        finance: [FinanceFeatureInput],
        sleep: [HealthSleepFeatureInput],
        habits: [HabitFeatureInput],
        ledger: HoloShortTermEventLedger,
        portraitStore: PortraitStore,
        tasks: [TodayTaskPromptItem] = []
    ) -> HoloSharedUnderstandingSnapshot {
        let dayKey = HoloShortTermEventLedger.dayKey(for: now, calendar: calendar)
        let weekday = calendar.component(.weekday, from: now)
        let isWeekend = (weekday == 1 || weekday == 7)

        let sleepCoverage = computeSleepCoverage(sleep, now: now, calendar: calendar)
        let financeAnalysis = HoloExpenseRigidityClassifier.analyzeDiscretionary(finance, now: now, calendar: calendar)
        let habitResult = HoloHabitRhythmDistiller.distill(habits, now: now, calendar: calendar)

        var mergedSlots: [String: String] = [:]
        for (k, v) in financeAnalysis.localSlots {
            mergedSlots[k] = v
        }
        for (k, v) in habitResult.localSlots {
            mergedSlots[k] = v
        }

        let activeTodayEvents = ledger
            .activeEvents(for: .today, now: now, calendar: calendar)
            .map { event in
                TodayEventPromptItem(
                    eventID: event.id,
                    kind: event.kind,
                    sourceDomain: event.sourceDomain,
                    timeLabel: event.humanTimeLabel(relativeTo: now, calendar: calendar),
                    summary: event.summary,
                    recordedDay: HoloShortTermEventLedger.dayKey(for: event.occurredAt, calendar: calendar),
                    recordedWeekday: HoloShortTermEventLedger.weekdayName(for: event.occurredAt, calendar: calendar)
                )
            }

        let skippedKeys = ledger.temporarySkips.values
            .filter { $0.dayKey == dayKey && $0.expiresAt > now }
            .map(\.itemKey)
            .sorted()

        let confirmedHints = portraitStore.entries.values
            .filter { $0.confidence == .confirmed || $0.isUserConfirmed }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(12)
            .map(\.statement)

        let rejectedStatements = portraitStore.rejectedBlacklist
            .sorted { $0.rejectedAt > $1.rejectedAt }
            .prefix(20)
            .map(\.statement)

        return HoloSharedUnderstandingSnapshot(
            schemaVersion: 1,
            dayKey: dayKey,
            isWeekend: isWeekend,
            sleepCoverage: sleepCoverage,
            financeDiscretionary: financeAnalysis.summary,
            habitRhythms: habitResult.profiles,
            activeTodayEvents: activeTodayEvents,
            todayTasks: tasks,
            temporarilySkippedKeys: skippedKeys,
            confirmedPortraitHints: Array(confirmedHints),
            rejectedPortraitStatements: Array(rejectedStatements),
            localSlots: mergedSlots,
            weekday: HoloShortTermEventLedger.weekdayName(for: now, calendar: calendar)
        )
    }

    private static func computeSleepCoverage(
        _ inputs: [HealthSleepFeatureInput],
        now: Date,
        calendar: Calendar
    ) -> FeatureCoverage {
        let windowDays = HoloLifeFeatureDistiller.healthRecentDays
        let recentStart = calendar.date(byAdding: .day, value: -windowDays, to: now)
            ?? now.addingTimeInterval(-TimeInterval(windowDays) * 86_400)
        let valid = inputs.filter {
            $0.totalHours > 0.5 && $0.totalHours <= 20 && $0.wakeDate >= recentStart && $0.wakeDate <= now
        }
        let days = Set(valid.map { calendar.startOfDay(for: $0.wakeDate) }).count
        guard windowDays > 0, days > 0 else { return .none }
        let ratio = Double(days) / Double(windowDays)
        if ratio >= 0.6 { return .good }
        if ratio >= 0.2 { return .partial }
        return .none
    }
}

// MARK: - 输出核验器

nonisolated struct HoloUnderstandingOutputIssue: Equatable, Sendable {
    var code: String
    var detail: String
}

nonisolated struct HoloUnderstandingOutputCheckResult: Equatable, Sendable {
    var isValid: Bool
    var sanitizedText: String
    var issues: [HoloUnderstandingOutputIssue]
}

nonisolated enum HoloUnderstandingOutputVerifier {

    private static let sleepAssumptionPattern =
        "(今早|今晨|早上|早晨|昨晚|昨夜|凌晨|刚|才)[^。！？\\n]{0,12}([0-9一二两三四五六七八九十]+点半?[^。！？\\n]{0,6}(才睡醒|醒来|起床|睡着|入睡)|才睡醒|只睡了[0-9]|睡了[0-9])"

    private static let unsafeLabelPatterns: [(pattern: String, label: String)] = [
        ("抑郁症|焦虑症|确诊|诊断为|建议就医|患者", "医疗化断言"),
        ("懒惰|自律差|缺乏毅力|拖延症|社恐|孤僻|上瘾|成瘾|自制力差", "道德或人格贬损")
    ]

    static func verify(text: String, snapshot: HoloSharedUnderstandingSnapshot) -> HoloUnderstandingOutputCheckResult {
        let sanitized = PortraitTextSanitizer.sanitize(text)
        var issues: [HoloUnderstandingOutputIssue] = []

        // 0) 医疗化诊断 / 道德贬损底线拦截
        for rule in unsafeLabelPatterns {
            if let regex = try? NSRegularExpression(pattern: rule.pattern) {
                let range = NSRange(sanitized.startIndex..., in: sanitized)
                if let match = regex.firstMatch(in: sanitized, range: range),
                   let swiftRange = Range(match.range, in: sanitized) {
                    issues.append(HoloUnderstandingOutputIssue(
                        code: "unsafe_clinical_or_moral_label",
                        detail: "\(rule.label)：\(sanitized[swiftRange])"
                    ))
                }
            }
        }

        // 1) 无睡眠数据时严禁臆测作息/起床时间
        if snapshot.sleepCoverage == .none,
           let regex = try? NSRegularExpression(pattern: sleepAssumptionPattern) {
            let range = NSRange(sanitized.startIndex..., in: sanitized)
            if let match = regex.firstMatch(in: sanitized, range: range),
               let swiftRange = Range(match.range, in: sanitized) {
                issues.append(HoloUnderstandingOutputIssue(
                    code: "sleep_assumption_without_data",
                    detail: "缺失睡眠数据时推算了作息时间：\(sanitized[swiftRange])"
                ))
            }
        }

        // 2) 未在本地槽位/习惯参数出现的定量数字拦截（防止 Flash 模型编造次数、公斤数或金额）
        let allowed = allowedNumberTokens(from: snapshot)
        let unbacked = findUnbackedNumbers(in: sanitized, allowed: allowed)
        for token in unbacked {
            issues.append(HoloUnderstandingOutputIssue(
                code: "unbacked_number",
                detail: "出现无本地真值支撑的数字：\(token)"
            ))
        }

        return HoloUnderstandingOutputCheckResult(
            isValid: issues.isEmpty,
            sanitizedText: sanitized,
            issues: issues
        )
    }

    // MARK: - 数字抽取与允许集构建

    private static func allowedNumberTokens(from snapshot: HoloSharedUnderstandingSnapshot) -> Set<String> {
        var allowed: Set<String> = []

        for slotValue in snapshot.localSlots.values {
            for num in extractRawNumbers(from: slotValue) {
                addNormalizedNumber(num, into: &allowed)
            }
        }

        for profile in snapshot.habitRhythms {
            if let v = profile.targetValue { addDouble(v, into: &allowed) }
            if let c = profile.targetCount { allowed.insert("\(c)") }
            if let t = profile.typicalDailyValue { addDouble(t, into: &allowed) }
            if let todayVal = profile.todayNumericValue { addDouble(todayVal, into: &allowed) }
            if let conclusion = profile.deterministicConclusion {
                for num in extractRawNumbers(from: conclusion) {
                    addNormalizedNumber(num, into: &allowed)
                }
            }
        }

        for event in snapshot.activeTodayEvents {
            for num in extractRawNumbers(from: event.summary) {
                addNormalizedNumber(num, into: &allowed)
            }
            for num in extractRawNumbers(from: event.timeLabel) {
                addNormalizedNumber(num, into: &allowed)
            }
        }

        for task in snapshot.todayTasks {
            for num in extractRawNumbers(from: task.title) {
                addNormalizedNumber(num, into: &allowed)
            }
        }

        return allowed
    }

    private static func findUnbackedNumbers(in text: String, allowed: Set<String>) -> [String] {
        // 剥离合法非量词数字：日期（12月4日/2026年）、钟点（08:30/9点）、时间窗（近7天/30天内）、小序号（1件事/2项）
        let stripped = strippingAllowedContextPatterns(in: text)
        let extracted = extractRawNumbers(from: stripped)

        var seen = Set<String>()
        var unbacked: [String] = []
        for token in extracted {
            let normalized = normalizeNumericString(token)
            if !allowed.contains(token) && !allowed.contains(normalized) {
                if seen.insert(token).inserted {
                    unbacked.append(token)
                }
            }
        }
        return unbacked
    }

    private static func strippingAllowedContextPatterns(in text: String) -> String {
        let patterns = [
            "\\d{4}年(?:\\s*\\d{1,2}月)?(?:\\s*\\d{1,2}[日号])?",
            "\\d{1,2}月\\s*\\d{1,2}[日号]?",
            "\\b\\d{1,2}:\\d{2}\\b",
            "\\d{1,2}点(?:\\d{1,2}分?)?",
            "(?:近|最近|过去)?\\s*\\d+\\s*天内?",
            "(?<![0-9.])[123](?=\\s*[件条项步类])"
        ]
        var result = text
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: " ")
            }
        }
        return result
    }

    private static func extractRawNumbers(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "\\d+(?:\\.\\d+)?") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            return String(text[r])
        }
    }

    private static func addDouble(_ value: Double, into set: inout Set<String>) {
        set.insert(String(format: "%.2f", value))
        set.insert(String(format: "%.1f", value))
        if abs(value - value.rounded()) < 0.005 {
            set.insert("\(Int(value.rounded()))")
        }
        set.insert(normalizeNumericString("\(value)"))
    }

    private static func addNormalizedNumber(_ token: String, into set: inout Set<String>) {
        set.insert(token)
        set.insert(normalizeNumericString(token))
        if let d = Double(token) {
            addDouble(d, into: &set)
        }
    }

    private static func normalizeNumericString(_ raw: String) -> String {
        guard raw.contains(".") else { return raw }
        var trimmed = raw
        while trimmed.hasSuffix("0") {
            trimmed.removeLast()
        }
        if trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        return trimmed
    }
}
