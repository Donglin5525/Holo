//
//  HoloLifeFeatureDistiller.swift
//  Holo
//
//  Phase 1：端侧全模块特征蒸馏器（纯 Swift，零 App 依赖）。
//
//  职责：把七个模块（财务/健康/习惯/想法/任务/目标/档案）的原始记录，在本机蒸馏成
//  一份紧凑、脱敏、高信息密度的 CrossDomainFeaturePacket JSON，供云端 Flash 模型
//  在单次调用中同时看到全局画面，产出动态用户画像与跨模块洞察。
//
//  铁律：
//  - 纯统计/算术/打卡计数只作底层原料，不直接写成面向用户的记忆句子。
//  - 严格保留数据覆盖率（coverage），区分「行为下降」与「HealthKit 无读数/未佩戴」。
//  - 过滤代办/报销消费，排除默认午夜补账时间，防止时段误判。
//

import Foundation

// MARK: - 输入结构体（七域原始只读投影）

nonisolated struct FinanceFeatureInput: Sendable, Equatable {
    var id: String
    var note: String?
    var categoryName: String?
    var occurredAt: Date
    var isMidnightDefault: Bool
    var amount: Double? = nil
    var isFixedOrRecurring: Bool = false
    var tags: [String] = []
    var isIncome: Bool = false

    init(
        id: String,
        note: String?,
        categoryName: String?,
        occurredAt: Date,
        isMidnightDefault: Bool,
        amount: Double? = nil,
        isFixedOrRecurring: Bool = false,
        tags: [String] = [],
        isIncome: Bool = false
    ) {
        self.id = id
        self.note = note
        self.categoryName = categoryName
        self.occurredAt = occurredAt
        self.isMidnightDefault = isMidnightDefault
        self.amount = amount
        self.isFixedOrRecurring = isFixedOrRecurring
        self.tags = tags
        self.isIncome = isIncome
    }
}

nonisolated struct FinanceMacroInput: Sendable, Equatable {
    var overBudgetCategories: [String] = []
    var recent30dExpenseChangePct: Int? = nil
}

nonisolated struct SleepRoutineReviewInput: Sendable, Equatable {
    struct Change: Sendable, Equatable {
        /// duration | onset | recordEnd
        var metric: String
        /// 变化量（分钟；正 = 变晚/变长，负 = 变早/变短）
        var deltaMinutes: Int
        var recentMedian: Double
        var referenceMedian: Double
        var sustained: Bool
    }

    var recentNightsTotal: Int
    var durationMedianHours: Double?
    var typicalOnsetHHMM: String?
    var typicalWakeHHMM: String?
    var changes: [Change]
}

nonisolated struct BodyLoadFeatureSummary: Codable, Sendable, Equatable {
    var tier: String
    var morningRecovery: String
    var recentCalibrations: [String]
}

nonisolated struct HealthSleepFeatureInput: Sendable, Equatable {
    var wakeDate: Date
    var totalHours: Double
    var bedtime: Date?
    var wakeTime: Date?
}

nonisolated struct HealthDailyMetricInput: Sendable, Equatable {
    var date: Date
    var value: Double
}

nonisolated struct HabitFeatureInput: Sendable, Equatable {
    var habitID: String
    var habitName: String
    var isNumeric: Bool
    var unit: String?
    var isPaused: Bool
    var date: Date
    var isCompleted: Bool
    var numericValue: Double?
    var createdAt: Date? = nil
    var isRetroactive: Bool = false
    var isBadHabit: Bool = false
    var frequencyRaw: String = "daily"
    var targetValue: Double? = nil
    var targetCount: Int? = nil
    var aggregationTypeRaw: Int16 = 0

    init(
        habitID: String,
        habitName: String,
        isNumeric: Bool,
        unit: String?,
        isPaused: Bool,
        date: Date,
        isCompleted: Bool,
        numericValue: Double?,
        createdAt: Date? = nil,
        isRetroactive: Bool = false,
        isBadHabit: Bool = false,
        frequencyRaw: String = "daily",
        targetValue: Double? = nil,
        targetCount: Int? = nil,
        aggregationTypeRaw: Int16 = 0
    ) {
        self.habitID = habitID
        self.habitName = habitName
        self.isNumeric = isNumeric
        self.unit = unit
        self.isPaused = isPaused
        self.date = date
        self.isCompleted = isCompleted
        self.numericValue = numericValue
        self.createdAt = createdAt
        self.isRetroactive = isRetroactive
        self.isBadHabit = isBadHabit
        self.frequencyRaw = frequencyRaw
        self.targetValue = targetValue
        self.targetCount = targetCount
        self.aggregationTypeRaw = aggregationTypeRaw
    }
}

nonisolated struct ThoughtFeatureInput: Sendable, Equatable {
    var id: String
    var text: String
    var createdAt: Date
}

nonisolated struct TaskFeatureInput: Sendable, Equatable {
    var title: String
    var isCompleted: Bool
    var updatedAt: Date
    var dueDate: Date? = nil
    var completedAt: Date? = nil
    var postponedCount: Int = 0
    var listName: String? = nil

    init(
        title: String,
        isCompleted: Bool,
        updatedAt: Date,
        dueDate: Date? = nil,
        completedAt: Date? = nil,
        postponedCount: Int = 0,
        listName: String? = nil
    ) {
        self.title = title
        self.isCompleted = isCompleted
        self.updatedAt = updatedAt
        self.dueDate = dueDate
        self.completedAt = completedAt
        self.postponedCount = postponedCount
        self.listName = listName
    }
}

nonisolated struct GoalFeatureInput: Sendable, Equatable {
    var title: String
    var status: String
    var desiredOutcome: String?
    var progressPercent: Int? = nil
    var daysSinceUpdate: Int? = nil
    var deadlineDaysLeft: Int? = nil

    init(
        title: String,
        status: String,
        desiredOutcome: String?,
        progressPercent: Int? = nil,
        daysSinceUpdate: Int? = nil,
        deadlineDaysLeft: Int? = nil
    ) {
        self.title = title
        self.status = status
        self.desiredOutcome = desiredOutcome
        self.progressPercent = progressPercent
        self.daysSinceUpdate = daysSinceUpdate
        self.deadlineDaysLeft = deadlineDaysLeft
    }
}

// MARK: - 输出结构体（CrossDomainFeaturePacket）

nonisolated enum FeatureCoverage: String, Codable, Sendable, Equatable {
    case good      // 覆盖率 >= 60%
    case partial   // 覆盖率 20% ~ 59%
    case none      // 覆盖率 < 20% 或 0 天（原因未知：可能未佩戴或未授权）
}

nonisolated struct TimeOfDayCounts: Codable, Sendable, Equatable {
    var morning: Int = 0     // 05:00 - 10:59
    var afternoon: Int = 0   // 11:00 - 16:59
    var evening: Int = 0     // 17:00 - 22:59
    var night: Int = 0       // 23:00 - 04:59

    enum CodingKeys: String, CodingKey {
        case morning = "上午"
        case afternoon = "下午"
        case evening = "晚间"
        case night = "深夜"
    }

    var totalTimed: Int { morning + afternoon + evening + night }
}

nonisolated struct FinanceConceptFeature: Codable, Sendable, Equatable {
    var concept: String
    var count: Int
    var spanDays: Int
    var recent30dCount: Int
    var timeOfDay: TimeOfDayCounts?
    var dominantBand: String?
}

nonisolated struct FinanceFeatureSummary: Codable, Sendable, Equatable {
    var windowDays: Int
    var totalTransactions: Int
    var excludedProxyOrOrgCount: Int
    var recurringConcepts: [FinanceConceptFeature]
    var overBudgetCategories: [String]? = nil
    var recent30dExpenseChangePct: Int? = nil
    var incomeTxCount30d: Int? = nil
}

nonisolated struct SleepFeatureSummary: Codable, Sendable, Equatable {
    var coverage: FeatureCoverage
    var recentDaysWithData: Int
    var recentWindowDays: Int
    var recentAvgHours: Double?
    var baselineAvgHours: Double?
    var durationDeltaMinutes: Int?
    var recentAvgBedtimeHHMM: String?
    var baselineAvgBedtimeHHMM: String?
    /// 正值表示近期入睡更晚（单位：分钟）。
    var bedtimeShiftMinutes: Int?
    /// 近期入睡 >= 23:30 的占比（0.0 ~ 1.0）。
    var lateSleepRatio: Double?
    /// 近期总时长 < 7.0h 的占比（0.0 ~ 1.0）。
    var shortSleepRatio: Double?
}

nonisolated struct ActivityFeatureSummary: Codable, Sendable, Equatable {
    var coverage: FeatureCoverage
    var recentDaysWithData: Int
    var recentWindowDays: Int
    var recentAvgSteps: Int?
    var baselineAvgSteps: Int?
    var stepsChangePercent: Int?
    var recentAvgActiveMinutes: Int?
    var baselineAvgActiveMinutes: Int?
    var activeMinutesChangePercent: Int?
}

nonisolated struct HealthFeatureSummary: Codable, Sendable, Equatable {
    var sleep: SleepFeatureSummary
    var activity: ActivityFeatureSummary
    var bodyLoad: BodyLoadFeatureSummary? = nil
}

nonisolated struct CheckinHabitTrend: Codable, Sendable, Equatable {
    var name: String
    var recent21dCount: Int
    var baseline21dCount: Int
    var total90dCount: Int
    var direction: String // up | down | flat
    var isBadHabit: Bool?

    init(
        name: String,
        recent21dCount: Int,
        baseline21dCount: Int,
        total90dCount: Int,
        direction: String,
        isBadHabit: Bool? = nil
    ) {
        self.name = name
        self.recent21dCount = recent21dCount
        self.baseline21dCount = baseline21dCount
        self.total90dCount = total90dCount
        self.direction = direction
        self.isBadHabit = isBadHabit
    }
}

nonisolated struct NumericHabitTrend: Codable, Sendable, Equatable {
    var name: String
    var unit: String?
    var sampleCount: Int
    var spanDays: Int
    var earliestAvg: Double
    var recentAvg: Double
    var delta: Double
    var direction: String // up | down | flat
}

nonisolated struct HabitRhythmHighlight: Codable, Sendable, Equatable {
    var name: String
    var reliableWindow: String?
    var weeklyLagSignal: Bool
    var yesterdayBadHabitOverLimit: Bool
    var isBadHabit: Bool
}

nonisolated struct HabitFeatureSummary: Codable, Sendable, Equatable {
    var checkins: [CheckinHabitTrend]
    var numerics: [NumericHabitTrend]
    var rhythmHighlights: [HabitRhythmHighlight]? = nil
}

nonisolated struct TaskFeatureSummary: Codable, Sendable, Equatable {
    var completed30dCount: Int
    var openOverdueCount: Int
    var repeatedlyPostponed: [String]
    var topOverdueList: String?
}

nonisolated struct ThoughtExcerptFeature: Codable, Sendable, Equatable {
    var daysAgo: Int
    var excerpt: String
}

nonisolated struct GoalFeatureItem: Codable, Sendable, Equatable {
    var title: String
    var status: String
    var desiredOutcome: String?
    var progressPercent: Int? = nil
    var daysSinceUpdate: Int? = nil
    var deadlineDaysLeft: Int? = nil
}

nonisolated struct CrossDomainAnomalySignal: Codable, Sendable, Equatable {
    var code: String
    var domain: String
    var summary: String
}

nonisolated struct CrossDomainFeaturePacket: Codable, Sendable, Equatable {
    var schemaVersion: Int
    var generatedAtISO: String
    var finance: FinanceFeatureSummary
    var health: HealthFeatureSummary
    var habits: HabitFeatureSummary
    var thoughts: [ThoughtExcerptFeature]
    var recentTasks: [String]
    var taskSummary: TaskFeatureSummary? = nil
    var activeGoals: [GoalFeatureItem]
    var profileSummary: String?
    /// 用户此前亲手确认过的有价值旧记忆（已自动过滤浅层算术/模板复述），供新版画像融合升级为 confirmed 节点。
    var confirmedLegacyMemories: [String]
    var anomalies: [CrossDomainAnomalySignal]

    func encodeCompactJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 粗略 token 估算（中文约 1.5 字/token，ASCII 约 4 字符/token）。
    var estimatedTokens: Int {
        guard let json = encodeCompactJSON() else { return 0 }
        var asciiCount = 0
        var nonAsciiCount = 0
        for scalar in json.unicodeScalars {
            if scalar.isASCII {
                asciiCount += 1
            } else {
                nonAsciiCount += 1
            }
        }
        return (asciiCount / 4) + Int(Double(nonAsciiCount) / 1.4)
    }
}

// MARK: - 蒸馏器（纯函数）

nonisolated enum HoloLifeFeatureDistiller {

    static let financeWindowDays = 180
    static let healthRecentDays = 14
    static let healthBaselineDays = 60
    static let habitRecentDays = 21

    private static let genericStopWords: Set<String> = [
        "消费", "支出", "付款", "支付", "微信", "支付宝", "转账",
        "其他", "杂项", "商品", "购物", "买东西", "日常"
    ]

    static func distill(
        now: Date,
        calendar: Calendar = .current,
        finance: [FinanceFeatureInput],
        sleep: [HealthSleepFeatureInput],
        steps: [HealthDailyMetricInput],
        activeMinutes: [HealthDailyMetricInput],
        habits: [HabitFeatureInput],
        thoughts: [ThoughtFeatureInput],
        tasks: [TaskFeatureInput],
        goals: [GoalFeatureInput],
        profileMarkdown: String?,
        confirmedLegacyMemories: [String] = [],
        financeMacro: FinanceMacroInput? = nil,
        sleepRoutineReview: SleepRoutineReviewInput? = nil,
        bodyLoad: BodyLoadFeatureSummary? = nil
    ) -> CrossDomainFeaturePacket {
        var anomalies: [CrossDomainAnomalySignal] = []

        let financeSummary = distillFinance(
            finance,
            macro: financeMacro,
            now: now,
            calendar: calendar,
            anomalies: &anomalies
        )
        let sleepSummary = distillSleep(
            sleep,
            routineReview: sleepRoutineReview,
            now: now,
            calendar: calendar,
            anomalies: &anomalies
        )
        let activitySummary = distillActivity(
            steps: steps,
            activeMinutes: activeMinutes,
            now: now,
            anomalies: &anomalies
        )
        if let bodyLoad {
            if bodyLoad.tier == "high" || bodyLoad.tier == "tense" || bodyLoad.morningRecovery == "weak" {
                let cal = bodyLoad.recentCalibrations.isEmpty ? "" : "（体感：\(bodyLoad.recentCalibrations.joined(separator: "/"))）"
                anomalies.append(CrossDomainAnomalySignal(
                    code: "body_load_elevated",
                    domain: "health",
                    summary: "身体负荷偏高或晨起恢复偏弱\(cal)"
                ))
            }
        }
        let habitSummary = distillHabits(habits, now: now, calendar: calendar, anomalies: &anomalies)
        let thoughtExcerpts = distillThoughts(thoughts, now: now)
        let (taskTitles, taskSummary) = distillTasks(tasks, now: now, anomalies: &anomalies)
        let goalItems = distillGoals(goals)
        let compactProfile = distillProfile(profileMarkdown)
        let cleanLegacy = distillLegacyConfirmed(confirmedLegacyMemories)

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        return CrossDomainFeaturePacket(
            schemaVersion: 1,
            generatedAtISO: isoFormatter.string(from: now),
            finance: financeSummary,
            health: HealthFeatureSummary(sleep: sleepSummary, activity: activitySummary, bodyLoad: bodyLoad),
            habits: habitSummary,
            thoughts: thoughtExcerpts,
            recentTasks: taskTitles,
            taskSummary: taskSummary,
            activeGoals: goalItems,
            profileSummary: compactProfile,
            confirmedLegacyMemories: cleanLegacy,
            anomalies: anomalies
        )
    }

    /// 判断一条旧记忆是否属于浅层算术或模板复述（不应作为高价值语义记忆展示或原样继承）。
    static func isLegacyShallowTemplate(_ text: String) -> Bool {
        let markers = ["平均每隔", "习惯进行中", "期间有反复", "天一笔"]
        return markers.contains { text.contains($0) }
    }

    private static func distillLegacyConfirmed(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, !isLegacyShallowTemplate(trimmed) else { continue }
            let clipped = String(trimmed.prefix(60))
            if seen.insert(clipped).inserted {
                result.append(clipped)
                if result.count >= 15 { break }
            }
        }
        return result
    }

    // MARK: - 1. 财务蒸馏

    private static func distillFinance(
        _ inputs: [FinanceFeatureInput],
        macro: FinanceMacroInput?,
        now: Date,
        calendar: Calendar,
        anomalies: inout [CrossDomainAnomalySignal]
    ) -> FinanceFeatureSummary {
        let cutoff30 = now.addingTimeInterval(-30 * 86_400)
        let incomeTxCount30d = inputs.filter { $0.isIncome && $0.occurredAt >= cutoff30 }.count
        let expenses = inputs.filter { !$0.isIncome }
        let classifications = HoloExpenseRigidityClassifier.classify(expenses, now: now, calendar: calendar)
        var excludedProxy = 0
        var grouped: [String: [FinanceFeatureInput]] = [:]

        for item in expenses {
            let trimmedNote = item.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rigidity = classifications[item.id] ?? .discretionary
            switch rigidity {
            case .proxyOrOrg:
                excludedProxy += 1
                continue
            case .rigid:
                // 刚性固定账单（房租/水电/分期/跨月周期账单）隔离，不进入可控重复消费特征簇。
                continue
            case .discretionary:
                break
            }
            // 优先吸收用户显式打标（财务标签与消费对象），其次回退到备注与类目。
            let explicitTags = item.tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count >= 2 && !genericStopWords.contains($0) }
            if !explicitTags.isEmpty {
                for tag in explicitTags.prefix(2) {
                    grouped[String(tag.prefix(16)), default: []].append(item)
                }
            } else if let concept = extractFinanceConcept(note: trimmedNote, category: item.categoryName) {
                grouped[concept, default: []].append(item)
            }
        }

        if let macro, !macro.overBudgetCategories.isEmpty {
            anomalies.append(CrossDomainAnomalySignal(
                code: "finance_over_budget",
                domain: "finance",
                summary: "预算超支类目：\(macro.overBudgetCategories.prefix(3).joined(separator: "、"))"
            ))
        }
        if let pct = macro?.recent30dExpenseChangePct, abs(pct) >= 25 {
            anomalies.append(CrossDomainAnomalySignal(
                code: pct > 0 ? "finance_spend_up" : "finance_spend_down",
                domain: "finance",
                summary: "近30天可控支出较上月变化\(pct > 0 ? "+" : "")\(pct)%"
            ))
        }

        var concepts: [FinanceConceptFeature] = []
        for (concept, items) in grouped {
            // 至少出现 2 次才进入重复消费语义簇，避免一次性噪声占满上下文。
            guard items.count >= 2 else { continue }
            let dates = items.map(\.occurredAt).sorted()
            let spanDays: Int
            if let first = dates.first, let last = dates.last {
                spanDays = max(0, Int(last.timeIntervalSince(first) / 86_400))
            } else {
                spanDays = 0
            }
            let recent30 = items.filter { $0.occurredAt >= cutoff30 }.count

            var tod = TimeOfDayCounts()
            for item in items where !item.isMidnightDefault {
                let hour = calendar.component(.hour, from: item.occurredAt)
                switch hour {
                case 5..<11: tod.morning += 1
                case 11..<17: tod.afternoon += 1
                case 17..<23: tod.evening += 1
                default: tod.night += 1
                }
            }
            let dominant = dominantTimeBand(tod)
            concepts.append(FinanceConceptFeature(
                concept: concept,
                count: items.count,
                spanDays: spanDays,
                recent30dCount: recent30,
                timeOfDay: tod.totalTimed > 0 ? tod : nil,
                dominantBand: dominant
            ))
        }

        // 优先保留高频 & 近期活跃概念，上限 20 个，控制 token 体积。
        concepts.sort { lhs, rhs in
            if lhs.recent30dCount != rhs.recent30dCount {
                return lhs.recent30dCount > rhs.recent30dCount
            }
            if lhs.count != rhs.count {
                return lhs.count > rhs.count
            }
            return lhs.concept < rhs.concept
        }

        return FinanceFeatureSummary(
            windowDays: financeWindowDays,
            totalTransactions: expenses.count,
            excludedProxyOrOrgCount: excludedProxy,
            recurringConcepts: Array(concepts.prefix(20)),
            overBudgetCategories: (macro?.overBudgetCategories.isEmpty == false) ? macro?.overBudgetCategories : nil,
            recent30dExpenseChangePct: macro?.recent30dExpenseChangePct,
            incomeTxCount30d: incomeTxCount30d > 0 ? incomeTxCount30d : nil
        )
    }

    private static func isProxyOrOrganization(_ note: String) -> Bool {
        HoloExpenseRigidityClassifier.isProxyOrOrganization(note)
    }

    /// 优先用简洁备注（保留「猫粮」「咖啡」等两字核心概念）；无备注时回退到具体子类目。
    private static func extractFinanceConcept(note: String, category: String?) -> String? {
        if !note.isEmpty {
            let cleaned = normalizeConcept(note)
            if cleaned.count >= 2 && !genericStopWords.contains(cleaned) {
                return String(cleaned.prefix(16))
            }
        }
        if let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines),
           cat.count >= 2,
           !genericStopWords.contains(cat) {
            return String(cat.prefix(16))
        }
        return nil
    }

    private static func normalizeConcept(_ raw: String) -> String {
        let separators = CharacterSet(charactersIn: " ，,。；;、/\\|-—()（）[]【】")
        let tokens = raw.components(separatedBy: separators).filter { !$0.isEmpty }
        guard let first = tokens.first else { return raw }
        return first
    }

    private static func dominantTimeBand(_ tod: TimeOfDayCounts) -> String? {
        guard tod.totalTimed >= 3 else { return nil }
        let pairs: [(String, Int)] = [
            ("上午", tod.morning),
            ("下午", tod.afternoon),
            ("晚间", tod.evening),
            ("深夜", tod.night)
        ]
        guard let top = pairs.max(by: { $0.1 < $1.1 }),
              Double(top.1) / Double(tod.totalTimed) >= 0.5 else {
            return nil
        }
        return top.0
    }

    // MARK: - 2. 健康睡眠蒸馏

    private static func distillSleep(
        _ inputs: [HealthSleepFeatureInput],
        routineReview: SleepRoutineReviewInput?,
        now: Date,
        calendar: Calendar,
        anomalies: inout [CrossDomainAnomalySignal]
    ) -> SleepFeatureSummary {
        // 优先使用健康模块同源「作息回顾（14 天中位数 vs 28 天个人基线 + 适应性阈值 + 区分工作日/周末）」，
        // 彻底废除写死 7 小时 / 23:30 的通用阈值。
        if let review = routineReview {
            let coverage = coverageLevel(daysWithData: review.recentNightsTotal, windowDays: healthRecentDays)
            var durationDelta: Int? = nil
            var bedtimeShift: Int? = nil
            var baselineHours: Double? = nil

            for change in review.changes {
                switch change.metric {
                case "duration":
                    durationDelta = change.deltaMinutes
                    baselineHours = round1(change.referenceMedian)
                    let isShorter = change.deltaMinutes < 0
                    anomalies.append(CrossDomainAnomalySignal(
                        code: isShorter ? "sleep_duration_shorter" : "sleep_duration_longer",
                        domain: "health",
                        summary: "近两周主睡眠中位数较个人常态\(isShorter ? "减少" : "增加")\(abs(change.deltaMinutes))分钟（均\(round1(change.recentMedian))小时）"
                    ))
                case "onset":
                    bedtimeShift = change.deltaMinutes
                    let isLater = change.deltaMinutes > 0
                    anomalies.append(CrossDomainAnomalySignal(
                        code: isLater ? "sleep_onset_later" : "sleep_onset_earlier",
                        domain: "health",
                        summary: "近两周典型入睡较个人常态\(isLater ? "推迟" : "提前")\(abs(change.deltaMinutes))分钟（常态\(review.typicalOnsetHHMM ?? "")）"
                    ))
                default:
                    break
                }
            }

            return SleepFeatureSummary(
                coverage: coverage,
                recentDaysWithData: review.recentNightsTotal,
                recentWindowDays: healthRecentDays,
                recentAvgHours: review.durationMedianHours.map(round1),
                baselineAvgHours: baselineHours,
                durationDeltaMinutes: durationDelta,
                recentAvgBedtimeHHMM: review.typicalOnsetHHMM,
                baselineAvgBedtimeHHMM: nil,
                bedtimeShiftMinutes: bedtimeShift,
                lateSleepRatio: nil,
                shortSleepRatio: nil
            )
        }

        let recentStart = now.addingTimeInterval(-TimeInterval(healthRecentDays) * 86_400)
        let baselineStart = now.addingTimeInterval(-TimeInterval(healthBaselineDays) * 86_400)

        let valid = inputs.filter { $0.totalHours > 0.5 && $0.totalHours <= 20 }
        let recent = valid.filter { $0.wakeDate >= recentStart && $0.wakeDate <= now }
        let baseline = valid.filter { $0.wakeDate >= baselineStart && $0.wakeDate < recentStart }

        let recentDays = Set(recent.map { calendar.startOfDay(for: $0.wakeDate) }).count
        let coverage = coverageLevel(daysWithData: recentDays, windowDays: healthRecentDays)

        guard coverage != .none, !recent.isEmpty else {
            return SleepFeatureSummary(
                coverage: .none,
                recentDaysWithData: recentDays,
                recentWindowDays: healthRecentDays,
                recentAvgHours: nil,
                baselineAvgHours: nil,
                durationDeltaMinutes: nil,
                recentAvgBedtimeHHMM: nil,
                baselineAvgBedtimeHHMM: nil,
                bedtimeShiftMinutes: nil,
                lateSleepRatio: nil,
                shortSleepRatio: nil
            )
        }

        let recentAvgH = round1(recent.map(\.totalHours).reduce(0, +) / Double(recent.count))
        let baselineAvgH: Double? = baseline.count >= 5
            ? round1(baseline.map(\.totalHours).reduce(0, +) / Double(baseline.count))
            : nil
        let durationDeltaMin: Int? = baselineAvgH.map { Int(((recentAvgH - $0) * 60).rounded()) }

        let recentBedMins = recent.compactMap { $0.bedtime.map { bedtimeMinutesSince1800($0, calendar: calendar) } }
        let baselineBedMins = baseline.compactMap { $0.bedtime.map { bedtimeMinutesSince1800($0, calendar: calendar) } }

        let recentAvgBed: Int? = recentBedMins.isEmpty ? nil : recentBedMins.reduce(0, +) / recentBedMins.count
        let baselineAvgBed: Int? = baselineBedMins.count >= 5 ? baselineBedMins.reduce(0, +) / baselineBedMins.count : nil
        let bedtimeShift: Int? = (recentAvgBed != nil && baselineAvgBed != nil)
            ? (recentAvgBed ?? 0) - (baselineAvgBed ?? 0)
            : nil

        let lateRatio: Double? = recentBedMins.isEmpty
            ? nil
            : round2(Double(recentBedMins.filter { $0 >= 330 }.count) / Double(recentBedMins.count))
        let shortRatio = round2(Double(recent.filter { $0.totalHours < 7.0 }.count) / Double(recent.count))

        // 兜底（仅纯单测未传 routineReview 时）：同样只报相对个人基线的显著偏移，不再用写死阈值。
        if let delta = durationDeltaMin, abs(delta) >= 30 {
            let isShorter = delta < 0
            anomalies.append(CrossDomainAnomalySignal(
                code: isShorter ? "sleep_duration_shorter" : "sleep_duration_longer",
                domain: "health",
                summary: "近\(healthRecentDays)天睡眠时长较个人基线\(isShorter ? "减少" : "增加")\(abs(delta))分钟（均\(recentAvgH)小时）"
            ))
        }
        if let shift = bedtimeShift, abs(shift) >= 30 {
            let isLater = shift > 0
            anomalies.append(CrossDomainAnomalySignal(
                code: isLater ? "sleep_onset_later" : "sleep_onset_earlier",
                domain: "health",
                summary: "近\(healthRecentDays)天入睡时间较个人基线\(isLater ? "推迟" : "提前")约\(abs(shift))分钟（均\(recentAvgBed.map(formatBedtime) ?? "")）"
            ))
        }

        return SleepFeatureSummary(
            coverage: coverage,
            recentDaysWithData: recentDays,
            recentWindowDays: healthRecentDays,
            recentAvgHours: recentAvgH,
            baselineAvgHours: baselineAvgH,
            durationDeltaMinutes: durationDeltaMin,
            recentAvgBedtimeHHMM: recentAvgBed.map(formatBedtime),
            baselineAvgBedtimeHHMM: baselineAvgBed.map(formatBedtime),
            bedtimeShiftMinutes: bedtimeShift,
            lateSleepRatio: lateRatio,
            shortSleepRatio: shortRatio
        )
    }

    /// 以 18:00 为 0 点计算入睡偏移分钟（解决 23:30 与 00:30 跨午夜平均失真问题）。
    static func bedtimeMinutesSince1800(_ date: Date, calendar: Calendar) -> Int {
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let totalFromMidnight = hour * 60 + minute
        if hour >= 18 {
            return totalFromMidnight - 18 * 60
        } else {
            return totalFromMidnight + 6 * 60
        }
    }

    static func formatBedtime(_ minutesSince1800: Int) -> String {
        let wrapped = ((minutesSince1800 + 18 * 60) % 1440 + 1440) % 1440
        let h = wrapped / 60
        let m = wrapped % 60
        return String(format: "%02d:%02d", h, m)
    }

    // MARK: - 3. 健康活动量蒸馏

    private static func distillActivity(
        steps: [HealthDailyMetricInput],
        activeMinutes: [HealthDailyMetricInput],
        now: Date,
        anomalies: inout [CrossDomainAnomalySignal]
    ) -> ActivityFeatureSummary {
        let recentStart = now.addingTimeInterval(-TimeInterval(healthRecentDays) * 86_400)
        let baselineStart = now.addingTimeInterval(-TimeInterval(healthBaselineDays) * 86_400)

        let recentSteps = steps.filter { $0.date >= recentStart && $0.date <= now && $0.value > 0 }
        let baselineSteps = steps.filter { $0.date >= baselineStart && $0.date < recentStart && $0.value > 0 }

        let recentActive = activeMinutes.filter { $0.date >= recentStart && $0.date <= now && $0.value > 0 }
        let baselineActive = activeMinutes.filter { $0.date >= baselineStart && $0.date < recentStart && $0.value > 0 }

        let daysWithData = max(recentSteps.count, recentActive.count)
        let coverage = coverageLevel(daysWithData: daysWithData, windowDays: healthRecentDays)

        guard coverage != .none else {
            return ActivityFeatureSummary(
                coverage: .none,
                recentDaysWithData: daysWithData,
                recentWindowDays: healthRecentDays,
                recentAvgSteps: nil,
                baselineAvgSteps: nil,
                stepsChangePercent: nil,
                recentAvgActiveMinutes: nil,
                baselineAvgActiveMinutes: nil,
                activeMinutesChangePercent: nil
            )
        }

        let avgRecentSteps: Int? = recentSteps.isEmpty ? nil : Int((recentSteps.map(\.value).reduce(0, +) / Double(recentSteps.count)).rounded())
        let avgBaselineSteps: Int? = baselineSteps.count >= 5 ? Int((baselineSteps.map(\.value).reduce(0, +) / Double(baselineSteps.count)).rounded()) : nil
        let stepsPct = percentChange(recent: avgRecentSteps.map(Double.init), baseline: avgBaselineSteps.map(Double.init))

        let avgRecentActive: Int? = recentActive.isEmpty ? nil : Int((recentActive.map(\.value).reduce(0, +) / Double(recentActive.count)).rounded())
        let avgBaselineActive: Int? = baselineActive.count >= 5 ? Int((baselineActive.map(\.value).reduce(0, +) / Double(baselineActive.count)).rounded()) : nil
        let activePct = percentChange(recent: avgRecentActive.map(Double.init), baseline: avgBaselineActive.map(Double.init))

        if let pct = activePct, pct <= -25 {
            anomalies.append(CrossDomainAnomalySignal(
                code: "activity_drop",
                domain: "health",
                summary: "近\(healthRecentDays)天日均活动时长较基线下降\(abs(pct))%"
            ))
        } else if let pct = stepsPct, pct <= -25 {
            anomalies.append(CrossDomainAnomalySignal(
                code: "activity_drop",
                domain: "health",
                summary: "近\(healthRecentDays)天日均步数较基线下降\(abs(pct))%"
            ))
        } else if let pct = activePct, pct >= 25 {
            anomalies.append(CrossDomainAnomalySignal(
                code: "activity_surge",
                domain: "health",
                summary: "近\(healthRecentDays)天日均活动时长较基线回升\(pct)%"
            ))
        } else if let pct = stepsPct, pct >= 25 {
            anomalies.append(CrossDomainAnomalySignal(
                code: "activity_surge",
                domain: "health",
                summary: "近\(healthRecentDays)天日均步数较基线回升\(pct)%"
            ))
        }

        return ActivityFeatureSummary(
            coverage: coverage,
            recentDaysWithData: daysWithData,
            recentWindowDays: healthRecentDays,
            recentAvgSteps: avgRecentSteps,
            baselineAvgSteps: avgBaselineSteps,
            stepsChangePercent: stepsPct,
            recentAvgActiveMinutes: avgRecentActive,
            baselineAvgActiveMinutes: avgBaselineActive,
            activeMinutesChangePercent: activePct
        )
    }

    // MARK: - 4. 习惯（打卡型 + 数值型）蒸馏

    private static func distillHabits(
        _ inputs: [HabitFeatureInput],
        now: Date,
        calendar: Calendar,
        anomalies: inout [CrossDomainAnomalySignal]
    ) -> HabitFeatureSummary {
        let recentStart = now.addingTimeInterval(-TimeInterval(habitRecentDays) * 86_400)
        let baselineStart = now.addingTimeInterval(-TimeInterval(habitRecentDays * 2) * 86_400)

        var grouped: [String: [HabitFeatureInput]] = [:]
        for item in inputs where !item.isPaused {
            grouped[item.habitID, default: []].append(item)
        }

        var checkins: [CheckinHabitTrend] = []
        var numerics: [NumericHabitTrend] = []

        for (_, records) in grouped {
            guard let sample = records.first else { continue }
            let name = String(sample.habitName.prefix(20))

            if sample.isNumeric {
                let valued = records
                    .filter { $0.numericValue != nil }
                    .sorted { $0.date < $1.date }
                guard valued.count >= 3 else { continue }
                let splitCount = max(1, min(3, valued.count / 3))
                let headVals = valued.prefix(splitCount).compactMap(\.numericValue)
                let tailVals = valued.suffix(splitCount).compactMap(\.numericValue)
                guard !headVals.isEmpty, !tailVals.isEmpty else { continue }

                let earliestAvg = round2(headVals.reduce(0, +) / Double(headVals.count))
                let recentAvg = round2(tailVals.reduce(0, +) / Double(tailVals.count))
                let delta = round2(recentAvg - earliestAvg)
                let spanDays: Int
                if let first = valued.first?.date, let last = valued.last?.date {
                    spanDays = max(0, Int(last.timeIntervalSince(first) / 86_400))
                } else {
                    spanDays = 0
                }
                let relative = abs(earliestAvg) > 0.0001 ? abs(delta) / abs(earliestAvg) : 0
                let direction: String
                if relative < 0.015 {
                    direction = "flat"
                } else {
                    direction = delta > 0 ? "up" : "down"
                }

                numerics.append(NumericHabitTrend(
                    name: name,
                    unit: sample.unit,
                    sampleCount: valued.count,
                    spanDays: spanDays,
                    earliestAvg: earliestAvg,
                    recentAvg: recentAvg,
                    delta: delta,
                    direction: direction
                ))

                if direction != "flat" {
                    let sign = delta > 0 ? "+" : ""
                    let unitText = sample.unit ?? ""
                    anomalies.append(CrossDomainAnomalySignal(
                        code: direction == "up" ? "numeric_habit_up" : "numeric_habit_down",
                        domain: "habit",
                        summary: "数值习惯「\(name)」近\(max(1, spanDays))天变化\(sign)\(delta)\(unitText)（\(earliestAvg)→\(recentAvg)\(unitText)）"
                    ))
                }
            } else {
                let completed = records.filter(\.isCompleted)
                guard !completed.isEmpty else { continue }
                let recentCount = completed.filter { $0.date >= recentStart && $0.date <= now }.count
                let baselineCount = completed.filter { $0.date >= baselineStart && $0.date < recentStart }.count
                let direction: String
                if baselineCount >= 3 && Double(recentCount) <= Double(baselineCount) * 0.6 {
                    direction = "down"
                } else if recentCount >= 3 && Double(recentCount) >= Double(max(1, baselineCount)) * 1.4 {
                    direction = "up"
                } else {
                    direction = "flat"
                }
                checkins.append(CheckinHabitTrend(
                    name: name,
                    recent21dCount: recentCount,
                    baseline21dCount: baselineCount,
                    total90dCount: completed.count,
                    direction: direction,
                    isBadHabit: sample.isBadHabit ? true : nil
                ))
                if direction == "down", !sample.isBadHabit {
                    anomalies.append(CrossDomainAnomalySignal(
                        code: "habit_drop",
                        domain: "habit",
                        summary: "习惯「\(name)」近\(habitRecentDays)天打卡回落（\(baselineCount)次→\(recentCount)次）"
                    ))
                }
            }
        }

        checkins.sort { ($0.total90dCount, $0.name) > ($1.total90dCount, $1.name) }
        numerics.sort { ($0.sampleCount, $0.name) > ($1.sampleCount, $1.name) }

        // 接入统一底座的习惯节律分析（剔除补签、识别稳定时段、周频滞后、坏习惯超限）
        let rhythm = HoloHabitRhythmDistiller.distill(inputs, now: now, calendar: calendar)
        var highlights: [HabitRhythmHighlight] = []
        for profile in rhythm.profiles {
            if profile.reliableWindow != nil || profile.weeklyLagSignal || profile.yesterdayBadHabitOverLimit {
                highlights.append(HabitRhythmHighlight(
                    name: profile.habitName,
                    reliableWindow: profile.reliableWindow?.rawValue,
                    weeklyLagSignal: profile.weeklyLagSignal,
                    yesterdayBadHabitOverLimit: profile.yesterdayBadHabitOverLimit,
                    isBadHabit: profile.isBadHabit
                ))
            }
            if profile.weeklyLagSignal && !profile.isBadHabit {
                anomalies.append(CrossDomainAnomalySignal(
                    code: "habit_weekly_lag",
                    domain: "habit",
                    summary: "周频习惯「\(profile.habitName)」本周进度落后于往常节奏"
                ))
            }
            if profile.yesterdayBadHabitOverLimit {
                anomalies.append(CrossDomainAnomalySignal(
                    code: "bad_habit_over_limit",
                    domain: "habit",
                    summary: "待控习惯「\(profile.habitName)」昨日出现超限记录"
                ))
            }
        }

        return HabitFeatureSummary(
            checkins: Array(checkins.prefix(12)),
            numerics: Array(numerics.prefix(8)),
            rhythmHighlights: highlights.isEmpty ? nil : Array(highlights.prefix(10))
        )
    }

    // MARK: - 5. 想法 / 任务 / 目标 / 档案蒸馏

    /// 取消关键词一刀切删想法：保留完整时间轴（daysAgo + 摘录），让 AI 自主语义区分单次偶发与跨天反复状态。
    private static func distillThoughts(_ inputs: [ThoughtFeatureInput], now: Date) -> [ThoughtExcerptFeature] {
        let sorted = inputs.sorted { $0.createdAt > $1.createdAt }
        return sorted.compactMap { item -> ThoughtExcerptFeature? in
            let trimmed = item.text
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let daysAgo = max(0, Int(now.timeIntervalSince(item.createdAt) / 86_400))
            return ThoughtExcerptFeature(daysAgo: daysAgo, excerpt: String(trimmed.prefix(80)))
        }.prefix(16).map { $0 }
    }

    private static func distillTasks(
        _ inputs: [TaskFeatureInput],
        now: Date,
        anomalies: inout [CrossDomainAnomalySignal]
    ) -> ([String], TaskFeatureSummary?) {
        let sorted = inputs.sorted { $0.updatedAt > $1.updatedAt }
        var seen = Set<String>()
        var titles: [String] = []
        var completedCount = 0
        var overdueCount = 0
        var overdueByList: [String: Int] = [:]
        var postponedTitles: [String] = []

        for task in sorted {
            let trimmed = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { continue }
            let clipped = String(trimmed.prefix(30))
            if seen.insert(clipped).inserted && titles.count < 12 {
                titles.append(clipped)
            }
            if task.isCompleted {
                completedCount += 1
            } else {
                if let due = task.dueDate, due < now {
                    overdueCount += 1
                    if let list = task.listName, !list.isEmpty {
                        overdueByList[list, default: 0] += 1
                    }
                }
                if task.postponedCount >= 2 && postponedTitles.count < 5 {
                    postponedTitles.append(clipped)
                }
            }
        }

        let topList = overdueByList.max(by: { $0.value < $1.value })?.key
        if overdueCount >= 3 || !postponedTitles.isEmpty {
            anomalies.append(CrossDomainAnomalySignal(
                code: "task_overdue_backlog",
                domain: "task",
                summary: "当前有\(overdueCount)项逾期任务，另有\(postponedTitles.count)项反复延期"
            ))
        }

        let summary: TaskFeatureSummary? = inputs.isEmpty ? nil : TaskFeatureSummary(
            completed30dCount: completedCount,
            openOverdueCount: overdueCount,
            repeatedlyPostponed: postponedTitles,
            topOverdueList: topList
        )
        return (titles, summary)
    }

    private static func distillGoals(_ inputs: [GoalFeatureInput]) -> [GoalFeatureItem] {
        inputs.prefix(6).compactMap { goal in
            let title = goal.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let outcome = goal.desiredOutcome?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return GoalFeatureItem(
                title: String(title.prefix(30)),
                status: goal.status,
                desiredOutcome: (outcome?.isEmpty == false) ? outcome.map { String($0.prefix(40)) } : nil,
                progressPercent: goal.progressPercent,
                daysSinceUpdate: goal.daysSinceUpdate,
                deadlineDaysLeft: goal.deadlineDaysLeft
            )
        }
    }

    private static func distillProfile(_ markdown: String?) -> String? {
        guard let raw = markdown?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        // 去掉空模板行（如「- 昵称：」后面没有值的行），只保留用户真实填写的内容。
        let meaningfulLines = raw.components(separatedBy: .newlines).filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, !t.hasPrefix("（") else { return false }
            if t.hasSuffix("：") || t.hasSuffix(":") { return false }
            return true
        }
        let joined = meaningfulLines.joined(separator: "\n")
        guard !joined.isEmpty else { return nil }
        return String(joined.prefix(600))
    }

    // MARK: - 通用数学工具

    private static func coverageLevel(daysWithData: Int, windowDays: Int) -> FeatureCoverage {
        guard windowDays > 0, daysWithData > 0 else { return .none }
        let ratio = Double(daysWithData) / Double(windowDays)
        if ratio >= 0.6 { return .good }
        if ratio >= 0.2 { return .partial }
        return .none
    }

    private static func percentChange(recent: Double?, baseline: Double?) -> Int? {
        guard let r = recent, let b = baseline, b > 0 else { return nil }
        return Int((((r - b) / b) * 100).rounded())
    }

    private static func round1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    private static func round2(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}
