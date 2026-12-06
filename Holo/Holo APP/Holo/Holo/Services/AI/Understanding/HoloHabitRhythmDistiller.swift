//
//  HoloHabitRhythmDistiller.swift
//  Holo
//
//  共享理解底座 Phase 1：习惯节律、补签防误判与确定性数值结论提取器（纯 Swift）。
//
//  设计原则：
//  - 补签/跨天补录保留在完成率与数值统计中，但严格从「稳定时段」推断中剔除。
//  - 近 30 天实时有效样本 >= 5 且单一四段集中度 >= 65% 才标记稳定时段，否则保持不固定。
//  - 测量差值、累计日典型量（中位数）、周频滞后与坏习惯昨日超限全部在本机确定性算好。
//

import Foundation

nonisolated enum HabitTimeBand: String, Codable, Sendable, Equatable, CaseIterable {
    case morning = "晨间"
    case middayAfternoon = "午间下午"
    case evening = "晚间"
    case lateNight = "深夜"

    static func band(forHour hour: Int) -> HabitTimeBand {
        switch hour {
        case 5..<11: return .morning
        case 11..<17: return .middayAfternoon
        case 17..<23: return .evening
        default: return .lateNight
        }
    }
}

nonisolated struct HabitRhythmProfile: Codable, Sendable, Equatable {
    var habitID: String
    var habitName: String
    var isNumeric: Bool
    var isMeasurement: Bool
    var isBadHabit: Bool
    var frequency: String
    var unit: String?
    var targetValue: Double?
    var targetCount: Int?
    var realtimeSampleCount30d: Int
    var excludedRetroactiveCount30d: Int
    var reliableWindow: HabitTimeBand?
    var reliableWindowRatio: Double?
    var typicalDailyValue: Double?
    var completedToday: Bool
    var todayNumericValue: Double?
    var weekToDateCount: Int
    var weeklyLagSignal: Bool
    var yesterdayBadHabitOverLimit: Bool
    var measurementTrendDirection: String?
    var deterministicConclusion: String?
}

nonisolated struct HabitRhythmDistillResult: Sendable, Equatable {
    var profiles: [HabitRhythmProfile]
    var localSlots: [String: String]
}

nonisolated enum HoloHabitRhythmDistiller {

    static func distill(
        _ inputs: [HabitFeatureInput],
        now: Date,
        calendar: Calendar = .current
    ) -> HabitRhythmDistillResult {
        var grouped: [String: [HabitFeatureInput]] = [:]
        var orderedIDs: [String] = []

        for item in inputs where !item.isPaused {
            if grouped[item.habitID] == nil {
                orderedIDs.append(item.habitID)
            }
            grouped[item.habitID, default: []].append(item)
        }

        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)
        let cutoff30 = calendar.date(byAdding: .day, value: -30, to: now) ?? now.addingTimeInterval(-30 * 86_400)
        let weekStart = startOfWeekMondayFirst(for: now, calendar: calendar)
        let weekday = calendar.component(.weekday, from: now)
        // 周四(5)、周五(6)、周六(7)、周日(1) 视作本周后半程。
        let isLateInWeek = (weekday == 5 || weekday == 6 || weekday == 7 || weekday == 1)

        var profiles: [HabitRhythmProfile] = []
        var localSlots: [String: String] = [:]

        for habitID in orderedIDs {
            guard let records = grouped[habitID], let sample = records.first else { continue }
            let name = String(sample.habitName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
            guard !name.isEmpty else { continue }

            let isMeasurement = sample.isNumeric && sample.aggregationTypeRaw == 1
            let unit = sample.unit?.trimmingCharacters(in: .whitespacesAndNewlines)

            // 1) 近 30 天实时时段统计（严格剔除补签与跨天补录）
            var bandCounts: [HabitTimeBand: Int] = [:]
            var realtimeCount30d = 0
            var excludedRetroCount30d = 0

            for record in records {
                let isValidEvent = sample.isNumeric ? (record.numericValue != nil) : record.isCompleted
                guard isValidEvent, record.date >= cutoff30, record.date <= now else { continue }

                if isBackfilledRecord(record, calendar: calendar) {
                    excludedRetroCount30d += 1
                    continue
                }
                realtimeCount30d += 1
                let hour = calendar.component(.hour, from: record.date)
                let band = HabitTimeBand.band(forHour: hour)
                bandCounts[band, default: 0] += 1
            }

            var reliableWindow: HabitTimeBand?
            var reliableRatio: Double?
            if realtimeCount30d >= 5,
               let top = bandCounts.max(by: { $0.value < $1.value }) {
                let ratio = round2(Double(top.value) / Double(realtimeCount30d))
                if ratio >= 0.65 {
                    reliableWindow = top.key
                    reliableRatio = ratio
                }
            }

            // 2) 今日完成态 & 本周进展
            var completedToday = false
            var todayNumericSum = 0.0
            var hasTodayNumeric = false
            var latestTodayMeasurement: (date: Date, value: Double)?

            var weekDays = Set<Date>()
            var weekActionCount = 0

            var yesterdayNumericSum = 0.0
            var yesterdayCheckinCount = 0
            var dailyNumericTotals30d: [Date: Double] = [:]

            for record in records where record.date <= now {
                let recordDay = calendar.startOfDay(for: record.date)
                let isValidEvent = sample.isNumeric ? (record.numericValue != nil) : record.isCompleted
                guard isValidEvent else { continue }

                if recordDay == todayStart {
                    completedToday = true
                    if let val = record.numericValue {
                        todayNumericSum += val
                        hasTodayNumeric = true
                        if latestTodayMeasurement == nil || record.date > (latestTodayMeasurement?.date ?? .distantPast) {
                            latestTodayMeasurement = (record.date, val)
                        }
                    }
                } else if recordDay == yesterdayStart {
                    if let val = record.numericValue {
                        yesterdayNumericSum += val
                    }
                    if record.isCompleted || (sample.isNumeric && record.numericValue != nil) {
                        yesterdayCheckinCount += 1
                    }
                }

                if recordDay >= weekStart && recordDay <= todayStart {
                    weekDays.insert(recordDay)
                    weekActionCount += 1
                }

                if sample.isNumeric && !isMeasurement,
                   record.date >= cutoff30,
                   let val = record.numericValue {
                    dailyNumericTotals30d[recordDay, default: 0] += val
                }
            }

            let todayNumericValue: Double? = isMeasurement
                ? latestTodayMeasurement.map { round2($0.value) }
                : (hasTodayNumeric ? round2(todayNumericSum) : nil)

            let weekToDateCount = max(weekDays.count, weekActionCount)
            let requiredWeeklyCount = max(1, sample.targetCount ?? 1)
            let weeklyLagSignal = (sample.frequencyRaw == "weekly")
                && isLateInWeek
                && (weekToDateCount < requiredWeeklyCount)

            // 3) 累计型数值习惯的 30 天典型日量（中位数）
            let typicalDailyValue: Double?
            if sample.isNumeric && !isMeasurement && !dailyNumericTotals30d.isEmpty {
                typicalDailyValue = round2(median(Array(dailyNumericTotals30d.values)))
            } else {
                typicalDailyValue = nil
            }

            // 4) 坏习惯昨日超限判定
            let yesterdayBadHabitOverLimit: Bool
            if sample.isBadHabit {
                if let targetVal = sample.targetValue, targetVal > 0 {
                    yesterdayBadHabitOverLimit = yesterdayNumericSum > targetVal
                } else if let targetCnt = sample.targetCount, targetCnt > 0 {
                    yesterdayBadHabitOverLimit = yesterdayCheckinCount > targetCnt
                } else {
                    yesterdayBadHabitOverLimit = yesterdayCheckinCount > 0 || yesterdayNumericSum > 0
                }
            } else {
                yesterdayBadHabitOverLimit = false
            }

            // 5) 测量型数值变化（如体重）与确定性结论 / 本地槽位
            var measurementDirection: String?
            var conclusion: String?

            if isMeasurement {
                let sortedMeasurements = records
                    .filter { $0.date <= now && $0.numericValue != nil }
                    .sorted { $0.date < $1.date }
                if let latest = sortedMeasurements.last, let latestVal = latest.numericValue {
                    let roundedLatest = round2(latestVal)
                    localSlots["habit.\(habitID).latest"] = formatNumber(roundedLatest, unit: unit)

                    let previous = sortedMeasurements.count >= 2 ? sortedMeasurements[sortedMeasurements.count - 2] : nil
                    let deltaPrev = previous?.numericValue.map { round2(latestVal - $0) }
                    if let deltaPrev {
                        localSlots["habit.\(habitID).delta_prev"] = formatSignedNumber(abs(deltaPrev), unit: unit)
                    }

                    // 近 3~14 天基线均值（用于判断短中期趋势方向）
                    let baseEnd = calendar.date(byAdding: .day, value: -3, to: latest.date) ?? latest.date.addingTimeInterval(-3 * 86_400)
                    let baseStart = calendar.date(byAdding: .day, value: -14, to: latest.date) ?? latest.date.addingTimeInterval(-14 * 86_400)
                    let baselineVals = sortedMeasurements
                        .filter { $0.date >= baseStart && $0.date <= baseEnd }
                        .compactMap(\.numericValue)
                    let delta7d: Double? = baselineVals.isEmpty
                        ? nil
                        : round2(latestVal - (baselineVals.reduce(0, +) / Double(baselineVals.count)))
                    if let delta7d {
                        localSlots["habit.\(habitID).delta_7d"] = formatSignedNumber(abs(delta7d), unit: unit)
                    }

                    let refDelta = delta7d ?? deltaPrev ?? 0
                    if abs(refDelta) < 0.05 {
                        measurementDirection = "flat"
                    } else if refDelta > 0 {
                        measurementDirection = "up"
                    } else {
                        measurementDirection = "down"
                    }

                    if let deltaPrev {
                        let prevPhrase: String
                        if abs(deltaPrev) < 0.05 {
                            prevPhrase = "较上次基本持平"
                        } else if deltaPrev < 0 {
                            prevPhrase = "较上次下降 \(formatNumber(abs(deltaPrev), unit: unit))"
                        } else {
                            prevPhrase = "较上次上升 \(formatNumber(deltaPrev, unit: unit))"
                        }
                        if let delta7d, abs(delta7d) >= 0.05 {
                            let trendPhrase = delta7d < 0 ? "近7天整体下行" : "近7天略微上行"
                            conclusion = "\(prevPhrase)，\(trendPhrase)"
                        } else {
                            conclusion = prevPhrase
                        }
                    }
                }
            } else {
                if let typical = typicalDailyValue {
                    localSlots["habit.\(habitID).typical"] = formatNumber(typical, unit: unit)
                }
                if let todayVal = todayNumericValue {
                    localSlots["habit.\(habitID).today_value"] = formatNumber(todayVal, unit: unit)
                }
                if let targetVal = sample.targetValue {
                    localSlots["habit.\(habitID).target"] = formatNumber(round2(targetVal), unit: unit)
                }
                if let targetCnt = sample.targetCount {
                    localSlots["habit.\(habitID).target_count"] = "\(targetCnt)"
                }
                if yesterdayNumericSum > 0 {
                    localSlots["habit.\(habitID).yesterday_value"] = formatNumber(round2(yesterdayNumericSum), unit: unit)
                } else if yesterdayCheckinCount > 0 {
                    localSlots["habit.\(habitID).yesterday_count"] = "\(yesterdayCheckinCount)"
                }

                if yesterdayBadHabitOverLimit {
                    conclusion = "昨日超出设定上限"
                } else if weeklyLagSignal {
                    conclusion = "本周进度落后，尚未达成周目标"
                }
            }

            profiles.append(HabitRhythmProfile(
                habitID: habitID,
                habitName: name,
                isNumeric: sample.isNumeric,
                isMeasurement: isMeasurement,
                isBadHabit: sample.isBadHabit,
                frequency: sample.frequencyRaw,
                unit: unit,
                targetValue: sample.targetValue,
                targetCount: sample.targetCount,
                realtimeSampleCount30d: realtimeCount30d,
                excludedRetroactiveCount30d: excludedRetroCount30d,
                reliableWindow: reliableWindow,
                reliableWindowRatio: reliableRatio,
                typicalDailyValue: typicalDailyValue,
                completedToday: completedToday,
                todayNumericValue: todayNumericValue,
                weekToDateCount: weekToDateCount,
                weeklyLagSignal: weeklyLagSignal,
                yesterdayBadHabitOverLimit: yesterdayBadHabitOverLimit,
                measurementTrendDirection: measurementDirection,
                deterministicConclusion: conclusion
            ))
        }

        return HabitRhythmDistillResult(profiles: profiles, localSlots: localSlots)
    }

    // MARK: - Helpers

    private static func isBackfilledRecord(_ record: HabitFeatureInput, calendar: Calendar) -> Bool {
        if record.isRetroactive { return true }
        guard let createdAt = record.createdAt else { return false }
        return !calendar.isDate(createdAt, inSameDayAs: record.date)
    }

    private static func startOfWeekMondayFirst(for date: Date, calendar: Calendar) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: dayStart)
        // Sunday=1 -> offset -6; Monday=2 -> offset 0; Saturday=7 -> offset -5
        let daysFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysFromMonday, to: dayStart) ?? dayStart
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let count = sorted.count
        guard count > 0 else { return 0 }
        if count % 2 == 1 {
            return sorted[count / 2]
        } else {
            return (sorted[count / 2 - 1] + sorted[count / 2]) / 2.0
        }
    }

    private static func round2(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    private static func formatNumber(_ value: Double, unit: String?) -> String {
        let base: String
        let roundedInt = value.rounded()
        if abs(value - roundedInt) < 0.005 {
            base = "\(Int(roundedInt))"
        } else if abs(value * 10 - (value * 10).rounded()) < 0.05 {
            base = String(format: "%.1f", value)
        } else {
            base = String(format: "%.2f", value)
        }
        if let unit, !unit.isEmpty {
            return "\(base) \(unit)"
        }
        return base
    }

    private static func formatSignedNumber(_ value: Double, unit: String?) -> String {
        formatNumber(value, unit: unit)
    }
}
