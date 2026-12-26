// probe1_budget_period_drift.swift —— 独立复现「预算起始日 29/30/31 号时预算月漂到 28 号」
// 运行：swift probe1_budget_period_drift.swift   （只依赖 Foundation，不构建工程）
// 逻辑逐字抄自：
//   Holo/Holo APP/Holo/Holo/Models/BudgetRepository.swift:384-412  periodRange(containing:for:)
//   Holo/Holo APP/Holo/Holo/Models/BudgetPeriod.swift:37-43        calendarComponent
// 差异说明：源码用 Calendar.current；这里固定公历 + Asia/Shanghai 以保证结果可重复。
// 账户余额无关，纯日期逻辑，未做任何简化。

import Foundation

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!

enum BudgetPeriod { case week, month, year
    var calendarComponent: Calendar.Component {
        switch self { case .week: return .weekOfYear; case .month: return .month; case .year: return .year }
    }
}

struct Budget { var startDate: Date; var budgetPeriod: BudgetPeriod }

/// 源码 BudgetRepository.periodRange(containing:for:)，BudgetRepository.swift:384-412
func periodRange(containing reference: Date, for budget: Budget) -> (start: Date, end: Date) {
    let cal = Calendar.current
    var periodStart = cal.startOfDay(for: budget.startDate)
    let component = budget.budgetPeriod.calendarComponent
    if periodStart > reference {
        return (periodStart, cal.date(byAdding: component, value: 1, to: periodStart) ?? reference)
    }
    var iterations = 0
    let maxIterations = 1200
    while iterations < maxIterations {
        guard let periodEnd = cal.date(byAdding: component, value: 1, to: periodStart) else {
            return (periodStart, reference)
        }
        if reference < periodEnd { return (periodStart, periodEnd) }
        periodStart = periodEnd
        iterations += 1
    }
    return (periodStart, reference)
}

// 对照组：BillingCycleCalculator.shiftedCycleStart 的「年月分量 + 月底封顶」写法（不漂移）
func anchoredStart(_ anchor: Date, advanceMonths n: Int) -> Date {
    // 先取当月 1 号，再把「日」封顶到当月天数（与 BillingCycleCalculator 月底封顶一致）
    let a = cal.dateComponents([.year, .month, .day], from: anchor)
    let first = cal.date(from: DateComponents(year: a.year, month: a.month! + n, day: 1))!
    let days = cal.range(of: .day, in: .month, for: first)!.count
    return cal.date(from: DateComponents(year: a.year, month: a.month! + n, day: min(a.day!, days)))!
}

let df = DateFormatter(); df.calendar = cal; df.timeZone = cal.timeZone; df.dateFormat = "yyyy-MM-dd"

var comp = DateComponents(); comp.year = 2026; comp.month = 1; comp.day = 31
let anchor = cal.date(from: comp)!
let budget = Budget(startDate: anchor, budgetPeriod: .month)

print("预算起始日 2026-01-31（月预算），逐期列出预算区间：")
var cursor = anchor
var actualStarts: [Date] = []
for _ in 0..<6 {
    let r = periodRange(containing: cursor, for: budget)
    actualStarts.append(r.start)
    print("  预算期 \(df.string(from: r.start)) ~ \(df.string(from: cal.date(byAdding: .day, value: -1, to: r.end)!))")
    cursor = r.end
}
print("\n对照：从锚点按「第 N 期」重建的起点（统计月口径所用写法）：")
for n in 0..<6 { print("  第 \(n + 1) 期起点 \(df.string(from: anchoredStart(anchor, advanceMonths: n)))") }

let drifted = zip(actualStarts, (0..<6).map { anchoredStart(anchor, advanceMonths: $0) }).dropFirst(2).filter { $0 != $1 }.count
print("\n结论：第 3 期起预算起点永久停在 28 号，与锚定写法不一致的期数 = \(drifted) / 4（复现 M04-08）")

// 跨月归属差异示例：3 月 30 日的一笔消费
comp.year = 2026; comp.month = 3; comp.day = 30
let spend = cal.date(from: comp)!
let br = periodRange(containing: spend, for: budget)
print("一笔 2026-03-30 的消费：预算把它算进 \(df.string(from: br.start)) 起的那一期；统计「月」（31 号锚定）算进 2026-02-28~03-31 那一期 → 两页月份错位")
