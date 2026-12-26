// probe4_habit_quota_refund.swift —— 独立复现「补卡复用旧记录时，撤销补卡把额度退错月份」
// 运行：swift probe4_habit_quota_refund.swift
// 逻辑抄自：
//   Holo/Holo APP/Holo/Holo/Models/HabitRetroactiveQuota.swift:27-65   consume / refund（按 consumedAt 所在月份的 key）
//   Holo/Holo APP/Holo/Holo/Models/HabitRepository.swift:864-868       复用「取消态」记录：只改 isCompleted/isRetroactive/date，不改 createdAt
//   Holo/Holo APP/Holo/Holo/Models/HabitRepository.swift:918-934       undoRetroactiveCheckIn：consumedAt = record.createdAt
// UserDefaults 用内存字典等价替代；DateFormatter 口径与源码一致（yyyy-MM，设备时区 → 这里固定 Asia/Shanghai）。

import Foundation

var tz = TimeZone(identifier: "Asia/Shanghai")!
final class Defaults {
    var store: [String: Int] = [:]
    func integer(forKey k: String) -> Int { store[k] ?? 0 }
    func set(_ v: Int, forKey k: String) { store[k] = v }
}

struct Quota {
    static let freeMonthlyQuota = 3
    static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM"; f.timeZone = tz; return f }()
    static func key(_ date: Date) -> String { "habitRetroactiveQuota.used." + fmt.string(from: date) }
    /// HabitRetroactiveQuota.swift:55-58
    static func consume(_ d: Defaults, now: Date) { let k = key(now); d.set(d.integer(forKey: k) + 1, forKey: k) }
    /// HabitRetroactiveQuota.swift:60-65
    static func refund(consumedAt: Date, _ d: Defaults) {
        let k = key(consumedAt); let used = d.integer(forKey: k)
        guard used > 0 else { return }
        d.set(used - 1, forKey: k)
    }
    static func used(_ d: Defaults, in date: Date) -> Int { d.integer(forKey: key(date)) }
}

func d(_ y: Int, _ m: Int, _ dd: Int, _ h: Int = 12) -> Date {
    var c = Calendar(identifier: .gregorian); c.timeZone = tz
    return c.date(from: DateComponents(year: y, month: m, day: dd, hour: h))!
}

final class Record { var createdAt: Date; var isCompleted: Bool; init(at: Date, completed: Bool) { createdAt = at; isCompleted = completed } }

/// HabitRepository.swift:864-868（复用取消态记录；未改 createdAt）
func retroactiveReusingCanceled(_ canceled: Record, defaults: Defaults, now: Date) {
    canceled.isCompleted = true
    // canceled.date = dayStart（与额度无关，省略）
    Quota.consume(defaults, now: now)        // HabitRepository.swift:886-887：save 成功后扣额度（当前月）
}

/// HabitRepository.swift:918-934（打卡型分支）
func undo(_ record: Record, defaults: Defaults) {
    let consumedAt = record.createdAt
    record.isCompleted = false
    Quota.refund(consumedAt: consumedAt, defaults)
}

let defaults = Defaults()
let jan30 = d(2026, 1, 30, 20), feb2 = d(2026, 2, 2, 9)
let canceled = Record(at: jan30, completed: false)       // 1/30 打卡后取消
print("初始：1 月已用 \(Quota.used(defaults, in: jan30))，2 月已用 \(Quota.used(defaults, in: feb2))（免费额度 \(Quota.freeMonthlyQuota)/月）")
retroactiveReusingCanceled(canceled, defaults: defaults, now: feb2)   // 2/2 给 1/30 补卡
print("2/2 补卡后：1 月已用 \(Quota.used(defaults, in: jan30))，2 月已用 \(Quota.used(defaults, in: feb2))")
undo(canceled, defaults: defaults)
print("撤销补卡后：1 月已用 \(Quota.used(defaults, in: jan30))，2 月已用 \(Quota.used(defaults, in: feb2))")
print(Quota.used(defaults, in: feb2) == 1
      ? "结论：2 月额度没有退回（退到了 1 月的计数上；1 月为 0 时干脆不退）—— 复现 M06-03"
      : "结论：未复现")

// 对照：新建记录路径（createdAt = 补卡时刻）是正确的
let defaults2 = Defaults()
let fresh = Record(at: feb2, completed: true)
Quota.consume(defaults2, now: feb2); undo(fresh, defaults: defaults2)
print("对照（新建记录路径）：撤销后 2 月已用 \(Quota.used(defaults2, in: feb2))（正确）")
