//
//  HoloTodayBriefClaims.swift
//  Holo
//
//  今日判断的「事实短句 ↔ 真实实体」绑定、过期判定与依据生成（2026-12-06 今天页重做 · 对抗评审 #1/#2）。
//
//  1. 模型只指出「哪句话讲的是哪个实体」（claims），依据文案一律由本地真值确定性生成；
//  2. 生成时校验（sanitize）：短句须逐字在正文中、实体须存在且仍待做、数字须属于该实体自己；
//  3. 渲染时解析（resolve）：用实时事实簿对照，事实已变（习惯已打卡/任务已不在）→ stale，不再当事实陈述。
//

import Foundation

nonisolated struct HoloTodayBriefFactBook: Sendable, Equatable {

    struct HabitFact: Sendable, Equatable {
        var name: String
        var completedToday: Bool
        var isBadHabit: Bool
        var weekToDateCount: Int?
        /// 该习惯自己的其他数字（典型值/目标值/目标次数），claim 里出现的数字只能来自这里或 weekToDateCount。
        var otherNumbers: [Int]
    }

    struct TaskFact: Sendable, Equatable {
        var title: String
        var isOverdue: Bool
    }

    struct EventFact: Sendable, Equatable {
        var summary: String
    }

    /// key 一律小写 ID。
    var habits: [String: HabitFact]
    var tasks: [String: TaskFact]
    var events: [String: EventFact]

    init(
        habits: [String: HabitFact] = [:],
        tasks: [String: TaskFact] = [:],
        events: [String: EventFact] = [:]
    ) {
        self.habits = habits
        self.tasks = tasks
        self.events = events
    }

    init(snapshot: HoloSharedUnderstandingSnapshot) {
        var habits: [String: HabitFact] = [:]
        for h in snapshot.habitRhythms {
            var numbers: [Int] = []
            if let v = h.typicalDailyValue { numbers.append(Int(v.rounded())) }
            if let v = h.targetValue { numbers.append(Int(v.rounded())) }
            if let v = h.targetCount { numbers.append(v) }
            habits[h.habitID.lowercased()] = HabitFact(
                name: h.habitName,
                completedToday: h.completedToday,
                isBadHabit: h.isBadHabit,
                weekToDateCount: h.weekToDateCount,
                otherNumbers: numbers
            )
        }
        var tasks: [String: TaskFact] = [:]
        for t in snapshot.todayTasks {
            tasks[t.taskID.lowercased()] = TaskFact(title: t.title, isOverdue: t.isOverdue)
        }
        var events: [String: EventFact] = [:]
        for e in snapshot.activeTodayEvents {
            events[e.eventID.lowercased()] = EventFact(summary: e.summary)
        }
        self.init(habits: habits, tasks: tasks, events: events)
    }
}

extension HoloTodayBriefFactBook {
    /// 渲染时的「实时事实簿」：只用于判断短句是否仍成立（习惯是否已打卡、任务是否还待办），
    /// 依据文字用生成时写入 claim 的那份，不在这里重算。
    init(todaySnapshot: HoloTodaySnapshot) {
        var habits: [String: HabitFact] = [:]
        for row in todaySnapshot.routine.allHabitRows {
            habits[row.id.uuidString.lowercased()] = HabitFact(
                name: row.name, completedToday: row.isDone, isBadHabit: row.isNegative,
                weekToDateCount: nil, otherNumbers: [])
        }
        // 任务是否仍待办：取焦点解析的完整输入（含被提为「首要焦点」而不在 agenda 里的任务），
        // 不能用 agenda——首要焦点任务不在 agenda 中，会被误判为已完成。
        var tasks: [String: TaskFact] = [:]
        for task in todaySnapshot.focusInput.tasks where !task.isCompleted {
            let overdue = task.dueAt.map { $0 < todaySnapshot.referenceTime } ?? false
            tasks[task.id.uuidString.lowercased()] = TaskFact(title: task.title, isOverdue: overdue)
        }
        self.init(habits: habits, tasks: tasks, events: [:])
    }
}

nonisolated enum HoloTodayBriefFactRef: Sendable, Equatable {
    case habit(String)
    case task(String)
    case event(String)

    init?(raw: String) {
        let parts = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let id = parts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return nil }
        switch parts[0].lowercased() {
        case "habit": self = .habit(id)
        case "task": self = .task(id)
        case "event": self = .event(id)
        default: return nil
        }
    }
}

nonisolated struct HoloTodayBriefClaimEvidence: Codable, Sendable, Equatable {
    /// 例：「维生素」本周已记录 3 次
    var detail: String
    /// 例：习惯记录 / 任务 / 今日事件
    var source: String
}

nonisolated struct HoloTodayBriefResolvedClaim: Sendable, Equatable {
    enum State: Sendable, Equatable {
        case live(HoloTodayBriefClaimEvidence)
        case stale
    }

    let text: String
    /// 在 openingLine 中的 UTF-16 范围（NSRange，便于 AttributedString/NSString 使用）。
    let range: NSRange
    let fact: HoloTodayBriefFactRef
    let state: State
    /// 原始 claim（纠错时需要；resolve 会跳过无法定位的 claim，下标不能直接对应 payload.claims）。
    let source: HoloTodayBriefClaim
}

nonisolated enum HoloTodayBriefClaimResolver {

    static let maxClaims = 3

    // MARK: - 生成时：只保留站得住的 claim

    static func sanitize(
        claims: [HoloTodayBriefClaim],
        openingLine: String,
        facts: HoloTodayBriefFactBook
    ) -> [HoloTodayBriefClaim] {
        let ns = openingLine as NSString
        var kept: [HoloTodayBriefClaim] = []
        var occupied: [NSRange] = []
        for claim in claims {
            guard kept.count < maxClaims else { break }
            let text = claim.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty,
                  let ref = HoloTodayBriefFactRef(raw: claim.fact) else { continue }
            let range = ns.range(of: text)
            guard range.location != NSNotFound else { continue }
            guard !occupied.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
            // event 类 claim 在页面渲染时拿不到实时状态，无法保证不过期 → 不保留
            if case .event = ref { continue }
            guard isStillTrue(ref, facts: facts, forNewClaim: true),
                  numbersBelongToEntity(in: text, ref: ref, facts: facts),
                  let evidence = evidence(for: ref, facts: facts) else { continue }
            occupied.append(range)
            kept.append(HoloTodayBriefClaim(
                text: text, fact: claim.fact,
                evidence: evidence, entityName: entityName(for: ref, facts: facts)))
        }
        return kept
    }

    // MARK: - 渲染时：对照实时事实簿

    static func resolve(
        openingLine: String,
        claims: [HoloTodayBriefClaim],
        facts: HoloTodayBriefFactBook
    ) -> [HoloTodayBriefResolvedClaim] {
        let ns = openingLine as NSString
        var result: [HoloTodayBriefResolvedClaim] = []
        for claim in claims {
            guard let ref = HoloTodayBriefFactRef(raw: claim.fact) else { continue }
            let range = ns.range(of: claim.text)
            guard range.location != NSNotFound else { continue }
            let state: HoloTodayBriefResolvedClaim.State
            if isStillTrue(ref, facts: facts, forNewClaim: false),
               let evidence = claim.evidence ?? evidence(for: ref, facts: facts) {
                state = .live(evidence)
            } else {
                state = .stale
            }
            result.append(HoloTodayBriefResolvedClaim(text: claim.text, range: range, fact: ref, state: state, source: claim))
        }
        return result
    }

    /// 至少有一条 claim 且全部过期：整句判断已不再成立，上层应换成确定性收尾句。
    static func isFullyStale(_ resolved: [HoloTodayBriefResolvedClaim]) -> Bool {
        !resolved.isEmpty && resolved.allSatisfy { $0.state == .stale }
    }

    // MARK: - 内部

    private static func isStillTrue(
        _ ref: HoloTodayBriefFactRef,
        facts: HoloTodayBriefFactBook,
        forNewClaim: Bool
    ) -> Bool {
        switch ref {
        case .habit(let id):
            guard let h = facts.habits[id] else { return false }
            // 反向（少做型）习惯没有「打卡完成」语义，不据此判过期
            return h.isBadHabit || !h.completedToday
        case .task(let id):
            return facts.tasks[id] != nil
        case .event(let id):
            return facts.events[id] != nil
        }
    }

    private static func entityName(for ref: HoloTodayBriefFactRef, facts: HoloTodayBriefFactBook) -> String? {
        switch ref {
        case .habit(let id): return facts.habits[id]?.name
        case .task(let id): return facts.tasks[id]?.title
        case .event(let id): return facts.events[id]?.summary
        }
    }

    private static func evidence(
        for ref: HoloTodayBriefFactRef,
        facts: HoloTodayBriefFactBook
    ) -> HoloTodayBriefClaimEvidence? {
        switch ref {
        case .habit(let id):
            guard let h = facts.habits[id] else { return nil }
            if let count = h.weekToDateCount {
                return .init(detail: "「\(h.name)」本周已记录 \(count) 次", source: "习惯记录")
            }
            return .init(detail: "「\(h.name)」今天还没有记录", source: "习惯记录")
        case .task(let id):
            guard let t = facts.tasks[id] else { return nil }
            let detail = t.isOverdue ? "「\(t.title)」已经逾期" : "「\(t.title)」是今天的待办"
            return .init(detail: detail, source: "任务")
        case .event(let id):
            guard let e = facts.events[id] else { return nil }
            return .init(detail: e.summary, source: "今日事件")
        }
    }

    /// claim 文字里出现的数字（阿拉伯数字，或「三天/两次」这类数字+量词）必须属于该实体自己。
    private static func numbersBelongToEntity(
        in text: String,
        ref: HoloTodayBriefFactRef,
        facts: HoloTodayBriefFactBook
    ) -> Bool {
        let numbers = extractNumbers(from: text)
        guard !numbers.isEmpty else { return true }
        guard case .habit(let id) = ref, let h = facts.habits[id] else { return false }
        var allowed = Set(h.otherNumbers)
        if let c = h.weekToDateCount { allowed.insert(c) }
        return numbers.allSatisfy { allowed.contains($0) }
    }

    private static let chineseDigits: [Character: Int] = [
        "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10
    ]

    static func extractNumbers(from text: String) -> [Int] {
        var result: [Int] = []
        if let regex = try? NSRegularExpression(pattern: "[0-9]+") {
            let ns = text as NSString
            for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                if let v = Int(ns.substring(with: m.range)) { result.append(v) }
            }
        }
        // 中文数字仅在后跟量词时才算数量（避开「一下」「一起」「顺手」等）
        if let regex = try? NSRegularExpression(pattern: "[一二两三四五六七八九十]+(?=天|次|个|回|遍|页|分钟|小时)") {
            let ns = text as NSString
            for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let token = ns.substring(with: m.range)
                if token.count == 1, let v = chineseDigits[token.first!] { result.append(v) }
                else if token == "十" { result.append(10) }
                else if token.hasPrefix("十"), let d = token.dropFirst().first.flatMap({ chineseDigits[$0] }) { result.append(10 + d) }
                else if token.hasSuffix("十"), let d = token.first.flatMap({ chineseDigits[$0] }) { result.append(d * 10) }
                else { result.append(-1) } // 无法可靠解析的复合写法：当作无法佐证，必然落选
            }
        }
        return result
    }
}
