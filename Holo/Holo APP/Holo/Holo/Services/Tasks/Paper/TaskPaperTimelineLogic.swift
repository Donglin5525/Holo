//
//  TaskPaperTimelineLogic.swift
//  Holo
//
//  纸感单日时间轴纯逻辑：结论句、空档计算、下一件识别、时长格式化。
//  全部注入 now 与 calendar，零全局时钟读取。
//

import Foundation

nonisolated struct TaskPaperTimelineBlock: Equatable, Sendable {
    let id: UUID
    let title: String
    let start: Date
    let end: Date
    let isCompleted: Bool
}

nonisolated struct TaskPaperTimelineGap: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case between
        case evening
        case quietDay
        case after
    }

    let start: Date
    let end: Date
    let kind: Kind
    let text: String
    let isPast: Bool
    let showsPickHint: Bool

    var id: String {
        "\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))"
    }
}

nonisolated enum TaskPaperTimelineLogic {

    static func hero(
        blocks: [TaskPaperTimelineBlock],
        now: Date,
        calendar: Calendar
    ) -> [TaskPaperHeroSegment] {
        guard !blocks.isEmpty else {
            return [.plain(String(localized: "今天还没有安排时间。"))]
        }

        let openBlocks = blocks.filter { !$0.isCompleted }.sorted { $0.start < $1.start }

        if blocks.count == 1, let only = openBlocks.first, only.start > now {
            let clock = formatClock(only.start, calendar: calendar)
            return [.plain(String(localized: "今天很空，只有 \(clock) 一件事。"))]
        }

        if let current = openBlocks.first(where: { $0.start <= now && now < $0.end }) {
            let title = truncateTitle(current.title, limit: 14)
            let endClock = formatClock(current.end, calendar: calendar)
            return [.plain(String(localized: "正在进行：「\(title)」，到 \(endClock)。"))]
        }

        if let next = openBlocks.first(where: { $0.start > now }) {
            let diffMinutes = Int(next.start.timeIntervalSince(now) / 60)
            if diffMinutes < 1 {
                return [.plain(String(localized: "下一件马上开始。"))]
            }
            let clock = formatClock(next.start, calendar: calendar)
            let duration = formatDuration(minutes: diffMinutes)
            return [
                .plain(String(localized: "下一件在 \(clock)，还有 ")),
                .emphasis(duration),
                .plain(String(localized: "。"))
            ]
        }

        return [.plain(String(localized: "今天的安排都过去了。"))]
    }

    static func nextBlockID(
        blocks: [TaskPaperTimelineBlock],
        now: Date
    ) -> UUID? {
        blocks
            .filter { !$0.isCompleted && $0.start > now }
            .sorted { $0.start < $1.start }
            .first?.id
    }

    static func gaps(
        blocks: [TaskPaperTimelineBlock],
        day: Date,
        isToday: Bool,
        unplannedCount: Int,
        now: Date,
        calendar: Calendar
    ) -> [TaskPaperTimelineGap] {
        let dayStart = calendar.startOfDay(for: day)
        let sorted = blocks.sorted { $0.start < $1.start }

        let defaultStartHour = 8
        let defaultEndHour = 22
        let earliestHour: Int = {
            guard let first = sorted.first else { return defaultStartHour }
            let h = calendar.component(.hour, from: first.start)
            return min(defaultStartHour, max(0, h - 1))
        }()
        let latestHour: Int = {
            guard let last = sorted.last else { return defaultEndHour }
            let endMinutes = calendar.dateComponents([.minute], from: dayStart, to: last.end).minute ?? (defaultEndHour * 60)
            let endHour = Int(ceil(Double(endMinutes) / 60.0))
            return max(defaultEndHour, min(24, endHour + 1))
        }()

        let windowStart = dateByAddingHours(earliestHour, to: dayStart, calendar: calendar)
        let windowEnd = dateByAddingHours(latestHour, to: dayStart, calendar: calendar)

        if sorted.isEmpty {
            return [makeGap(
                start: windowStart,
                end: windowEnd,
                kind: .quietDay,
                fixedText: String(localized: "这一天还很安静"),
                isToday: isToday,
                unplannedCount: unplannedCount,
                now: now
            )].compactMap { $0 }
        }

        // 合并重叠块
        var merged: [(start: Date, end: Date)] = []
        for block in sorted {
            let s = max(block.start, dayStart)
            let e = min(block.end, dateByAddingHours(24, to: dayStart, calendar: calendar))
            guard e > s else { continue }
            if let last = merged.last, s <= last.end {
                merged[merged.count - 1].end = max(last.end, e)
            } else {
                merged.append((s, e))
            }
        }

        guard !merged.isEmpty else { return [] }
        var result: [TaskPaperTimelineGap] = []

        if merged.count == 1 {
            let only = merged[0]
            if let before = makeGap(
                start: windowStart,
                end: only.start,
                kind: .quietDay,
                fixedText: String(localized: "这一天还很安静"),
                isToday: isToday,
                unplannedCount: unplannedCount,
                now: now
            ) {
                result.append(before)
            }
            if let after = makeGap(
                start: only.end,
                end: windowEnd,
                kind: .after,
                fixedText: String(localized: "之后也是"),
                isToday: isToday,
                unplannedCount: unplannedCount,
                now: now
            ) {
                result.append(after)
            }
            return result
        }

        // ≥ 2 个块：首块之前不输出；块间输出 between；末块之后按起点是否 ≥ 16:00 决定 evening 或 between
        for idx in 0..<(merged.count - 1) {
            let gapStart = merged[idx].end
            let gapEnd = merged[idx + 1].start
            if let gap = makeGap(
                start: gapStart,
                end: gapEnd,
                kind: .between,
                fixedText: nil,
                isToday: isToday,
                unplannedCount: unplannedCount,
                now: now
            ) {
                result.append(gap)
            }
        }

        let afterStart = merged[merged.count - 1].end
        let eveningThreshold = dateByAddingHours(16, to: dayStart, calendar: calendar)
        if afterStart >= eveningThreshold {
            if let evening = makeGap(
                start: afterStart,
                end: windowEnd,
                kind: .evening,
                fixedText: String(localized: "晚上都空着"),
                isToday: isToday,
                unplannedCount: unplannedCount,
                now: now
            ) {
                result.append(evening)
            }
        } else {
            if let tail = makeGap(
                start: afterStart,
                end: windowEnd,
                kind: .between,
                fixedText: nil,
                isToday: isToday,
                unplannedCount: unplannedCount,
                now: now
            ) {
                result.append(tail)
            }
        }

        return result
    }

    private static func makeGap(
        start: Date,
        end: Date,
        kind: TaskPaperTimelineGap.Kind,
        fixedText: String?,
        isToday: Bool,
        unplannedCount: Int,
        now: Date
    ) -> TaskPaperTimelineGap? {
        let totalMinutes = Int(end.timeIntervalSince(start) / 60)
        guard totalMinutes >= 60 else { return nil }

        var isPast = false
        var effectiveMinutes = totalMinutes

        if isToday {
            if end <= now {
                isPast = true
            } else if start < now && now < end {
                let roundedNow = ceilToFiveMinutes(now)
                let remaining = Int(end.timeIntervalSince(roundedNow) / 60)
                if remaining < 60 {
                    isPast = true
                } else {
                    effectiveMinutes = remaining
                }
            }
        }

        let text: String
        if let fixedText {
            text = fixedText
        } else {
            text = String(localized: "空档 \(formatDuration(minutes: effectiveMinutes))")
        }

        let showsPickHint = !isPast && unplannedCount >= 1
        return TaskPaperTimelineGap(
            start: start,
            end: end,
            kind: kind,
            text: text,
            isPast: isPast,
            showsPickHint: showsPickHint
        )
    }

    static func ceilToFiveMinutes(_ date: Date) -> Date {
        let seconds = date.timeIntervalSinceReferenceDate
        let step: TimeInterval = 5 * 60
        let ceiled = ceil(seconds / step) * step
        return Date(timeIntervalSinceReferenceDate: ceiled)
    }

    static func formatDuration(minutes: Int) -> String {
        let clamped = max(0, minutes)
        let hours = clamped / 60
        let mins = clamped % 60
        if hours > 0 && mins > 0 {
            return String(localized: "\(hours) 小时 \(mins) 分")
        }
        if hours > 0 {
            return String(localized: "\(hours) 小时")
        }
        return String(localized: "\(mins) 分")
    }

    private static func dateByAddingHours(_ hours: Int, to dayStart: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .hour, value: hours, to: dayStart) ?? dayStart.addingTimeInterval(TimeInterval(hours * 3600))
    }

    private static func formatClock(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func truncateTitle(_ title: String, limit: Int) -> String {
        guard title.count > limit else { return title }
        return String(title.prefix(limit)) + "…"
    }
}
