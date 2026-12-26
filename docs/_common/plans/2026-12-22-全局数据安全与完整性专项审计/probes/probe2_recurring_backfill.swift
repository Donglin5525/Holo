// probe2_recurring_backfill.swift —— 独立复现周期账单（长期成本）补账的三个日期/数值结论
// 运行：swift probe2_recurring_backfill.swift
// 逻辑抄自：
//   Holo/Holo APP/Holo/Holo/Models/FinanceRepository.swift:1624-1707   syncRecurringProjects(now:)
//   Holo/Holo APP/Holo/Holo/Models/FinanceRepository.swift:1714-1747   hasOccurrence(...)
//   Holo/Holo APP/Holo/Holo/Models/SpendingProjectAmountPolicy.swift:48-60  advancing(...)
// 源码是 Core Data 查询 + context.delete；这里用内存数组「流水行」等价替代：
//   - 谓词 date < startDate  → 过滤数组后 hardDelete（对应 context.delete，无回收站）
//   - hasOccurrence 谓词不带 deletedAt 条件 → 查重时软删行也算「已存在」
// 其余日期窗口逻辑逐行照抄。Calendar 固定公历 + Asia/Shanghai。

import Foundation

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
let df = DateFormatter(); df.calendar = cal; df.timeZone = cal.timeZone; df.dateFormat = "yyyy-MM-dd"

enum Frequency: String { case weekly, monthly, quarterly, yearly
    /// SpendingProjectAmountPolicy.swift:48-60
    func advancing(_ date: Date, by periods: Int = 1) -> Date? {
        switch self {
        case .weekly: return cal.date(byAdding: .day, value: 7 * periods, to: date)
        case .monthly: return cal.date(byAdding: .month, value: periods, to: date)
        case .quarterly: return cal.date(byAdding: .month, value: 3 * periods, to: date)
        case .yearly: return cal.date(byAdding: .year, value: periods, to: date)
        }
    }
}

final class Tx { let id = UUID(); let date: Date; var deletedAt: Date?; init(_ d: Date) { date = d } }
final class Project {
    var startDate: Date; var frequency: Frequency; var maxOccurrences: Int32 = 0
    var autoGenerate = true; var rows: [Tx] = []
    init(start: Date, freq: Frequency) { startDate = cal.startOfDay(for: start); frequency = freq }
    /// FinanceRepository.swift:1714-1747（谓词无 deletedAt 条件）
    func hasOccurrence(on date: Date) -> Bool {
        let s: Date, e: Date
        if frequency == .weekly {
            s = cal.startOfDay(for: date); e = cal.date(byAdding: .day, value: 1, to: s)!
        } else {
            let c = cal.dateComponents([.year, .month], from: date)
            s = cal.date(from: c)!; e = cal.date(byAdding: .month, value: 1, to: s)!
        }
        return rows.contains { $0.date >= s && $0.date < e }   // 软删行同样算「已存在」
    }
    /// FinanceRepository.swift:1624-1707 的「自动记账」分支（省略与日期无关的字段赋值）
    func sync(now: Date) -> (hardDeleted: [Tx], generated: [Tx]) {
        var deleted: [Tx] = [], generated: [Tx] = []
        // 1. 清理 startDate 之前的流水 —— context.delete，无回收站
        let pre = rows.filter { $0.date < startDate }
        if !pre.isEmpty { rows.removeAll(where: { row in pre.contains(where: { $0 === row }) }); deleted = pre }
        // 2. 以 startDate 为唯一起点补账
        var occurrence = startDate
        var generatedThisSync = 0
        while occurrence <= now {
            if maxOccurrences > 0, generatedThisSync >= Int(maxOccurrences) { break }
            if !hasOccurrence(on: occurrence) { let t = Tx(occurrence); rows.append(t); generated.append(t) }
            generatedThisSync += 1
            guard let next = frequency.advancing(occurrence) else { break }
            occurrence = next
        }
        return (deleted, generated)
    }
}

func d(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d))! }

// ── 场景 A（M04-01）：开始日往后改 → 已入账流水被物理删除 ──
let now = d(2026, 6, 15)
let a = Project(start: d(2026, 1, 1), freq: .monthly)
_ = a.sync(now: now)
print("A. 房租项目 2026-01-01 起每月，已生成：\(a.rows.map { df.string(from: $0.date) })")
a.startDate = d(2026, 3, 1)
let r = a.sync(now: now)
print("   把开始日改到 2026-03-01 后 → 被硬删（不进回收站）：\(r.hardDeleted.map { df.string(from: $0.date) })；现存：\(a.rows.map { df.string(from: $0.date) })")

// ── 场景 B（M04-02）：月频改周频 → 回填两年周账单 ──
let b = Project(start: d(2024, 6, 15), freq: .monthly)
_ = b.sync(now: now)
let before = b.rows.count
b.frequency = .weekly
let rb = b.sync(now: now)
print("\nB. 2024-06-15 起的月频项目已生成 \(before) 笔；改成「每周」后一次补账新增 \(rb.generated.count) 笔（全部带历史日期）")

// ── 场景 C（M04-04）：删掉的自动账单在软删行被清理后复活 ──
let c = Project(start: d(2026, 1, 1), freq: .monthly)
_ = c.sync(now: now)
let may = c.rows.first { df.string(from: $0.date) == "2026-05-01" }!
may.deletedAt = now                       // 用户删除：软删进回收站
_ = c.sync(now: now)
print("\nC. 删掉 5 月那笔后（30 天内）再同步：5 月流水数 = \(c.rows.filter { df.string(from: $0.date).hasPrefix("2026-05") }.count)（软删行挡住重生）")
c.rows.removeAll { $0 === may }            // purgeExpired 物理清理
_ = c.sync(now: now)
print("   回收站 30 天清理后再同步：5 月流水数 = \(c.rows.filter { df.string(from: $0.date).hasPrefix("2026-05") }.count)（复活，复现 M04-04）")

// ── 场景 D（M04-03）：手动改期的流水原位置再长一笔 ──
let e = Project(start: d(2026, 1, 1), freq: .weekly)
_ = e.sync(now: now)
let orig = e.rows[e.rows.count - 2]           // 倒数第二期（已入账）
let origDate = orig.date
let moved = Tx(cal.date(byAdding: .day, value: 2, to: origDate)!)   // 用户把它改到 2 天后
e.rows.removeAll(where: { $0 === orig }); e.rows.append(moved)
print("\nD. 周频项目：把 \(df.string(from: origDate)) 那笔手动改到 \(df.string(from: moved.date)) 后再同步：")
let re = e.sync(now: now)
print("   新增 \(re.generated.map { df.string(from: $0.date) })（原位置又长一笔，复现 M04-03）")

// ── 场景 E（M04-07）：31 号开始的月频，链式加月漂到 28 号 ──
var occ = d(2026, 1, 31); var chain: [String] = []
for _ in 0..<6 { chain.append(df.string(from: occ)); occ = Frequency.monthly.advancing(occ)! }
print("\nE. 月频 1/31 起，链式推进：\(chain.joined(separator: " → "))（复现 M04-07）")
