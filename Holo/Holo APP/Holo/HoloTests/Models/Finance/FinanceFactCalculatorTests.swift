//
//  FinanceFactCalculatorTests.swift
//  HoloTests
//
//  财务事实真源的回归测试（2026-12-27 财务可信度专项）。
//  全部使用脱敏合成数据。随机对照用的是与生产实现完全独立的「整数分参考计算器」
//  （自己写的 PRNG、自己的字典累加），预期结果不来自被测函数。
//

import CoreData
import XCTest
@testable import Holo

final class FinanceFactCalculatorTests: XCTestCase {

    private var calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }()

    private func d(_ text: String) -> Decimal { Decimal(string: text)! }

    private func day(_ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    private func refund(_ amount: String, original: UUID, month: Int = 12, day: Int = 13) -> FinanceFactRefund {
        FinanceFactRefund(id: UUID(), originalID: original, amount: d(amount), date: self.day(month, day))
    }

    private func expense(
        _ amount: String,
        category: String = "宠物",
        month: Int = 12,
        day: Int = 12,
        refunds: [FinanceFactRefund] = [],
        tags: [String] = [],
        id: UUID = UUID(),
        currency: String = "CNY",
        note: String? = nil
    ) -> FinanceFactExpense {
        FinanceFactExpense(
            id: id, date: self.day(month, day), amount: d(amount), currency: currency,
            categoryID: nil, categoryName: category, note: note ?? "合成样本-\(category)-\(amount)",
            tags: tags, refunds: refunds
        )
    }

    // MARK: - 事故同构：原价 2322.57、退款 1343、实付 979.57

    func testIncidentShapeNettingGrossRefundNetAndCount() {
        let treatment = UUID()
        let rows = [
            expense("1659", day: 12, refunds: [refund("1343", original: treatment)], id: treatment),
            expense("135", day: 12),
            expense("106.57", day: 25),
            expense("45", day: 26),
            expense("212", day: 26),
            expense("165", day: 26),
        ]
        let metrics = FinanceFactCalculator.metrics(expenses: rows)
        XCTAssertEqual(metrics.grossExpense, d("2322.57"))
        XCTAssertEqual(metrics.refundedTotal, d("1343"))
        XCTAssertEqual(metrics.netExpense, d("979.57"), "实付 = 原价 − 累计退款，精确到分")
        XCTAssertEqual(metrics.consumptionCount, 6)
        XCTAssertEqual(metrics.recordCount, 6)
        XCTAssertEqual(metrics.refundCount, 1)
        XCTAssertEqual(metrics.fullyRefundedCount, 0)
        XCTAssertEqual(metrics.largestExpense?.netAmount, d("316"), "最大单笔按实付，不按原价")
        XCTAssertEqual(metrics.averageExpense, d("163.26"))
        XCTAssertEqual(metrics.categories.count, 1)
        XCTAssertEqual(metrics.categories[0].netAmount, d("979.57"))
        XCTAssertEqual(metrics.categories[0].ratioPercent, d("100"))
        XCTAssertTrue(FinanceFactCalculator.verify(expenses: rows, metrics: metrics).isEmpty)
    }

    // MARK: - 分类按实付、全额退款不计消费笔数、互斥分类之和等于总额

    func testCategorySlicesUseNetAndExcludeFullyRefundedFromCount() {
        let treatment = UUID()
        let refunded50 = UUID()
        let rows = [
            expense("600", category: "宠物医疗", refunds: [refund("100", original: treatment), refund("150", original: treatment, month: 1, day: 5)], id: treatment),
            expense("40", category: "宠物用品", tags: ["对象甲"]),
            expense("80", category: "宠物用品"),
            expense("50", category: "宠物用品", refunds: [refund("50", original: refunded50)], id: refunded50),
            expense("530", category: "餐饮"),
        ]
        let metrics = FinanceFactCalculator.metrics(expenses: rows)
        XCTAssertEqual(metrics.netExpense, d("1000"))
        XCTAssertEqual(metrics.consumptionCount, 4, "全额退掉的 50 不算一笔消费")
        XCTAssertEqual(metrics.fullyRefundedCount, 1)
        let byName = Dictionary(metrics.categories.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byName["宠物医疗"]?.netAmount, d("350"))
        XCTAssertEqual(byName["宠物医疗"]?.consumptionCount, 1)
        XCTAssertEqual(byName["宠物用品"]?.netAmount, d("120"))
        XCTAssertEqual(byName["宠物用品"]?.consumptionCount, 2)
        XCTAssertEqual(byName["餐饮"]?.netAmount, d("530"))
        XCTAssertEqual(byName["餐饮"]?.ratioPercent, d("53"))
        XCTAssertEqual(metrics.categories.reduce(Decimal(0), { $0 + $1.netAmount }), metrics.netExpense)
        XCTAssertEqual(metrics.categories.reduce(0, { $0 + $1.consumptionCount }), metrics.consumptionCount)
        XCTAssertTrue(FinanceFactCalculator.verify(expenses: rows, metrics: metrics).isEmpty)
    }

    func testOverRefundClampsToZeroAndIsFlagged() {
        let original = UUID()
        let rows = [expense("100", refunds: [refund("60", original: original), refund("60", original: original)], id: original)]
        let metrics = FinanceFactCalculator.metrics(expenses: rows)
        XCTAssertEqual(metrics.netExpense, 0)
        XCTAssertEqual(metrics.refundedTotal, d("120"))
        XCTAssertEqual(metrics.consumptionCount, 0)
        XCTAssertEqual(metrics.overRefundedCount, 1, "超额退款必须作为异常暴露，不能静默封顶")
        XCTAssertEqual(metrics.largestExpense, nil)
    }

    // MARK: - 同期对比

    func testComparisonDeltaGrowthAndZeroBaseline() {
        let up = FinanceFactCalculator.compare(current: d("979.57"), baseline: d("801.65"))
        XCTAssertEqual(up.delta, d("177.92"))
        XCTAssertEqual(up.growthPercent, d("22.19"))
        XCTAssertEqual(up.direction, .up)

        let down = FinanceFactCalculator.compare(current: d("801.65"), baseline: d("979.57"))
        XCTAssertEqual(down.delta, d("-177.92"))
        XCTAssertEqual(down.direction, .down)

        let flat = FinanceFactCalculator.compare(current: d("12.30"), baseline: d("12.30"))
        XCTAssertEqual(flat.direction, .flat)

        let newSpend = FinanceFactCalculator.compare(current: d("500"), baseline: 0)
        XCTAssertEqual(newSpend.direction, .newSpend)
        XCTAssertNil(newSpend.growthPercent, "基期为 0 只能说新增，不能给增长率")

        let bothZero = FinanceFactCalculator.compare(current: 0, baseline: 0)
        XCTAssertEqual(bothZero.direction, .flat)
        XCTAssertNil(bothZero.growthPercent)
    }

    // MARK: - 零分母、空数据

    func testZeroDenominatorsReturnNilInsteadOfNumbers() {
        XCTAssertNil(FinanceFactCalculator.ratioPercent(part: d("10"), whole: 0))
        XCTAssertNil(FinanceFactCalculator.ratioPercent(part: 0, whole: 0))
        XCTAssertNil(FinanceFactCalculator.average(of: 100, count: 0))
        XCTAssertEqual(FinanceFactCalculator.average(of: d("100"), count: 4), d("25"))

        let empty = FinanceFactCalculator.metrics(expenses: [])
        XCTAssertEqual(empty.netExpense, 0)
        XCTAssertEqual(empty.consumptionCount, 0)
        XCTAssertNil(empty.averageExpense)
        XCTAssertNil(empty.largestExpense)
        XCTAssertTrue(empty.categories.isEmpty)
        XCTAssertTrue(FinanceFactCalculator.verify(expenses: [], metrics: empty).isEmpty)

        let allRefunded = FinanceFactCalculator.metrics(expenses: [
            expense("88", refunds: [refund("88", original: UUID())]),
        ])
        XCTAssertEqual(allRefunded.netExpense, 0)
        XCTAssertEqual(allRefunded.consumptionCount, 0)
        XCTAssertNil(allRefunded.averageExpense)
        XCTAssertEqual(allRefunded.categories.first?.ratioPercent, nil)
    }

    func testDailyAverageUsesCalendarDaysAndAsOfCutoff() {
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let end = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59))!
        XCTAssertEqual(FinanceFactCalculator.dayCount(from: start, to: end, asOf: end, calendar: calendar), 31)
        let asOf26 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 9))!
        XCTAssertEqual(FinanceFactCalculator.dayCount(from: start, to: end, asOf: asOf26, calendar: calendar), 26)
        XCTAssertEqual(FinanceFactCalculator.dailyAverage(net: d("260"), from: start, to: end, asOf: asOf26, calendar: calendar), d("10"))
        XCTAssertNil(FinanceFactCalculator.dailyAverage(net: 100, from: end, to: start, asOf: end, calendar: calendar), "起止颠倒不给日均")
        // 月末与跨年：12-31 到 1-1 是两天
        let dec31 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31))!
        let jan1 = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))!
        XCTAssertEqual(FinanceFactCalculator.dayCount(from: dec31, to: jan1, asOf: jan1, calendar: calendar), 2)
    }

    // MARK: - 多币种不得相加

    func testMixedCurrenciesAreNeverSummedTogether() {
        let rows = [
            expense("100", currency: "CNY"),
            expense("20", category: "旅行", currency: "USD"),
            expense("300", category: "旅行", currency: "JPY"),
        ]
        let byCurrency = FinanceFactCalculator.metricsByCurrency(expenses: rows)
        XCTAssertEqual(byCurrency["CNY"]?.netExpense, d("100"))
        XCTAssertEqual(byCurrency["USD"]?.netExpense, d("20"))
        XCTAssertEqual(byCurrency["JPY"]?.netExpense, d("300"))
        XCTAssertEqual(byCurrency.count, 3)
        // 单币种入口只认本币种，其余币种行被忽略而不是被折算进来
        XCTAssertEqual(FinanceFactCalculator.metrics(expenses: rows).netExpense, d("100"))
    }

    // MARK: - 对账不变量

    func testVerifyFlagsDuplicateIDsAndTamperedTotals() {
        let shared = UUID()
        let duplicated = [expense("10", id: shared), expense("20", id: shared)]
        let metricsForDuplicates = FinanceFactCalculator.metrics(expenses: duplicated)
        XCTAssertTrue(FinanceFactCalculator.verify(expenses: duplicated, metrics: metricsForDuplicates)
            .contains { $0.contains("重复交易 ID") })

        let rows = [expense("10"), expense("20.5"), expense("30")]
        let honest = FinanceFactCalculator.metrics(expenses: rows)
        // 模拟总额被改大：明细之和不再等于总额
        let tampered = FinanceFactCalculator.Metrics(
            currency: "CNY", grossExpense: honest.grossExpense + 1, refundedTotal: 0, netExpense: honest.netExpense + 1,
            recordCount: 3, consumptionCount: 3, fullyRefundedCount: 0, overRefundedCount: 0, refundCount: 0,
            incomeTotal: 0, netBalance: honest.netBalance, averageExpense: honest.averageExpense,
            largestExpense: honest.largestExpense, categories: honest.categories
        )
        let failures = FinanceFactCalculator.verify(expenses: rows, metrics: tampered)
        XCTAssertTrue(failures.contains { $0.contains("实付之和") })
        XCTAssertTrue(failures.contains { $0.contains("原价之和") })
        XCTAssertTrue(failures.contains { $0.contains("分类") })
    }

    func testVerifyFlagsCountMismatch() {
        let original = UUID()
        let rows = [expense("10"), expense("50", refunds: [refund("50", original: original)], id: original)]
        let honest = FinanceFactCalculator.metrics(expenses: rows)
        let tampered = FinanceFactCalculator.Metrics(
            currency: "CNY", grossExpense: honest.grossExpense, refundedTotal: honest.refundedTotal, netExpense: honest.netExpense,
            recordCount: 2, consumptionCount: 2, fullyRefundedCount: 0, overRefundedCount: 0, refundCount: 1,
            incomeTotal: 0, netBalance: honest.netBalance, averageExpense: nil,
            largestExpense: honest.largestExpense, categories: honest.categories
        )
        XCTAssertTrue(FinanceFactCalculator.verify(expenses: rows, metrics: tampered).contains { $0.contains("有效笔数") })
    }

    // MARK: - 排序与分页

    func testPagingIsStableAndLosslessAcrossSizes() {
        for count in [0, 1, 12, 13, 20, 21, 100] {
            let rows = (0..<count).map { index in
                // 故意让大量行同一天同一金额，逼出次级排序键
                expense("\(100 - (index % 3))", category: "分类\(index % 4)", day: 10 + (index % 5))
            }
            let sorted = FinanceFactCalculator.sorted(rows, by: .newestFirst)
            XCTAssertEqual(sorted.count, count)
            XCTAssertEqual(Set(sorted.map(\.id)).count, count, "不同 ID 同额必须全部保留")
            for (a, b) in zip(sorted, sorted.dropFirst()) {
                XCTAssertTrue(a.date > b.date || (a.date == b.date && a.id.uuidString < b.id.uuidString))
            }
            // 翻完所有页：拼起来必须与全量排序逐一相同，且总数字段全程不变
            var collected: [UUID] = []
            var offset = 0
            var totalSeen: Set<Int> = []
            while true {
                let page = FinanceFactCalculator.page(rows, offset: offset, limit: 7)
                totalSeen.insert(page.total)
                collected.append(contentsOf: page.rows.map(\.id))
                if !page.hasMore { break }
                offset += 7
            }
            XCTAssertEqual(collected, sorted.map(\.id), "\(count) 行分页不得丢行或重行")
            XCTAssertEqual(totalSeen, [count])
            XCTAssertEqual(Set(collected).count, count)
        }
        // 同额不同 ID 不被合并；按实付排序方向正确
        let cheap = expense("1"), mid = expense("50"), big = expense("999")
        XCTAssertEqual(FinanceFactCalculator.sorted([mid, cheap, big], by: .largestNetFirst).map(\.netAmount), [d("999"), d("50"), d("1")])
        XCTAssertEqual(FinanceFactCalculator.sorted([mid, cheap, big], by: .smallestNetFirst).map(\.netAmount), [d("1"), d("50"), d("999")])
    }

    // MARK: - 对象归属证据分级

    func testObjectAttributionOnlyCountsTagBoundRows() {
        let treatment = UUID()
        let rows = [
            expense("600", category: "宠物医疗", refunds: [refund("250", original: treatment)], tags: ["对象甲"], id: treatment),
            expense("40", category: "宠物用品", tags: ["对象甲"]),
            expense("80", category: "宠物用品"),
            expense("120", category: "宠物用品", tags: ["对象甲", "对象乙"]),
            expense("30", category: "餐饮", tags: ["对象乙"]),
            expense("25", category: "餐饮", note: "给对象甲买的蛋糕"),
        ]
        let attribution = FinanceFactCalculator.attribute(expenses: rows, objectName: "对象甲", objectTagNames: ["对象甲", "对象乙"])
        XCTAssertEqual(attribution.confirmed.map(\.expense.netAmount).sorted(by: >), [d("350"), d("120"), d("40")])
        XCTAssertEqual(attribution.confirmedNetTotal, d("390"), "共同消费（同时标注两个对象）不重复归入个人小计")
        XCTAssertEqual(attribution.confirmed.filter { $0.evidence == .confirmedSharedTag }.count, 1)
        XCTAssertEqual(attribution.noteMentioned.map(\.expense.netAmount), [d("25")], "备注明确提到名字的单独列出")
        XCTAssertEqual(attribution.candidates.map(\.expense.netAmount), [d("80")], "仅同分类未标注 = 候选，不进对象小计")
        let allIDs = attribution.confirmed.map(\.id) + attribution.noteMentioned.map(\.id) + attribution.candidates.map(\.id)
        XCTAssertEqual(Set(allIDs).count, allIDs.count, "同一原单只出现一次")
        XCTAssertFalse(allIDs.contains(rows[4].id), "别的对象的消费不归到对象甲")
        // 分类相同但没有任何证据的名字：只有候选，没有归属
        let stranger = FinanceFactCalculator.attribute(expenses: rows, objectName: "对象丙", objectTagNames: ["对象甲", "对象乙"])
        XCTAssertTrue(stranger.confirmed.isEmpty)
        XCTAssertTrue(stranger.noteMentioned.isEmpty)
        XCTAssertTrue(stranger.candidates.isEmpty)
    }

    // MARK: - 金额格式与舍入

    func testMoneyFormattingAndBankersRounding() {
        XCTAssertEqual(FinanceFactMoney.plain(d("979.57")), "979.57")
        XCTAssertEqual(FinanceFactMoney.plain(d("1000")), "1000")
        XCTAssertEqual(FinanceFactMoney.plain(d("316.5")), "316.5")
        XCTAssertEqual(FinanceFactMoney.grouped(d("2322.57")), "2,322.57")
        XCTAssertEqual(FinanceFactMoney.grouped(d("-1234.5")), "-1,234.5")
        XCTAssertEqual(FinanceFactMoney.rounded(d("2.345")), d("2.34"), "银行家舍入：半数取偶")
        XCTAssertEqual(FinanceFactMoney.rounded(d("2.355")), d("2.36"))
        XCTAssertEqual(FinanceFactMoney.rounded(d("0.125")), d("0.12"))
        XCTAssertEqual(FinanceFactMoney.rounded(d("0.135")), d("0.14"))
        // 逐层舍入 vs 最后统一舍入：分三笔各 1/3 元的账不会漂出 1 分
        let third = Decimal(1) / Decimal(3)
        let summedThenRounded = FinanceFactMoney.rounded(third + third + third)
        XCTAssertEqual(summedThenRounded, d("1"))
    }

    // MARK: - 独立随机对照：1000 组合成账本 × 整数分参考计算器

    func testRandomLedgersMatchIndependentReference() throws {
        var generator = SplitMix64(seed: 0x5EED_2026_1227)
        var failures: [String] = []
        var ledgerCount = 0
        while ledgerCount < 1000 {
            ledgerCount += 1
            let ledger = ReferenceLedger.random(&generator)
            let rows = ledger.rows.map { row in
                FinanceFactExpense(
                    id: row.id, date: row.date, amount: Decimal(row.grossCents) / 100,
                    categoryID: nil, categoryName: row.category, note: nil, tags: [],
                    refunds: (ledger.refunds[row.id] ?? []).enumerated().map { index, cents in
                        FinanceFactRefund(id: UUID(uuidString: String(format: "%08X-0000-0000-0000-%012d", ledgerCount, index + 1))!,
                                          originalID: row.id, amount: Decimal(cents) / 100, date: row.date)
                    }
                )
            }
            let reference = ledger.reference()
            let metrics = FinanceFactCalculator.metrics(expenses: rows)

            func cents(_ value: Decimal) -> Int { NSDecimalNumber(decimal: value * 100).intValue }

            if cents(metrics.grossExpense) != reference.grossCents { failures.append("ledger \(ledgerCount): 原价总额") }
            if cents(metrics.refundedTotal) != reference.refundedCents { failures.append("ledger \(ledgerCount): 退款总额") }
            if cents(metrics.netExpense) != reference.netCents { failures.append("ledger \(ledgerCount): 实付总额") }
            if metrics.consumptionCount != reference.consumptionCount { failures.append("ledger \(ledgerCount): 有效笔数") }
            if metrics.refundCount != reference.refundCount { failures.append("ledger \(ledgerCount): 退款笔数") }
            if metrics.fullyRefundedCount != reference.fullyRefundedCount { failures.append("ledger \(ledgerCount): 全退笔数") }
            if metrics.overRefundedCount != reference.overRefundedCount { failures.append("ledger \(ledgerCount): 超退笔数") }
            if cents(metrics.largestExpense?.netAmount ?? 0) != reference.largestNetCents { failures.append("ledger \(ledgerCount): 最大单笔") }

            for (name, sliceCents) in reference.categoryNetCents {
                let slice = metrics.categories.first { $0.name == name }
                if cents(slice?.netAmount ?? -1) != sliceCents { failures.append("ledger \(ledgerCount): 分类 \(name) 实付") }
                if slice?.consumptionCount != reference.categoryCounts[name] { failures.append("ledger \(ledgerCount): 分类 \(name) 笔数") }
                let referenceRatio = ReferenceLedger.ratioHundredths(partCents: sliceCents, wholeCents: reference.netCents)
                if slice?.ratioPercent == nil {
                    if referenceRatio != nil { failures.append("ledger \(ledgerCount): 分类 \(name) 应有占比") }
                } else if cents(slice!.ratioPercent!) != referenceRatio ?? -1 {
                    failures.append("ledger \(ledgerCount): 分类 \(name) 占比 \(String(describing: slice?.ratioPercent)) ≠ \(String(describing: referenceRatio))")
                }
            }

            // 对账不变量必须全部成立
            let verifyFailures = FinanceFactCalculator.verify(expenses: rows, metrics: metrics)
            if !verifyFailures.isEmpty { failures.append("ledger \(ledgerCount): 不变量 \(verifyFailures)") }

            // 排序分页：按实付从高到低，逐页拼回等于全量
            let sorted = FinanceFactCalculator.sorted(rows, by: .largestNetFirst)
            if sorted.count != rows.count { failures.append("ledger \(ledgerCount): 排序丢行") }
            for (a, b) in zip(sorted, sorted.dropFirst()) where a.netAmount < b.netAmount {
                failures.append("ledger \(ledgerCount): 排序方向错"); break
            }
            var collected: [UUID] = []
            var offset = 0
            while offset < max(sorted.count, 1) {
                let page = FinanceFactCalculator.page(rows, sort: .largestNetFirst, offset: offset, limit: 9)
                collected.append(contentsOf: page.rows.map(\.id))
                if !page.hasMore { break }
                offset += 9
            }
            if collected != sorted.map(\.id) { failures.append("ledger \(ledgerCount): 分页不闭合") }

            // 同期对比：本期净额 vs 参考基期
            let baselineCents = Int(generator.next() % 200_000)
            let comparison = FinanceFactCalculator.compare(current: metrics.netExpense, baseline: Decimal(baselineCents) / 100)
            if cents(comparison.delta) != reference.netCents - baselineCents { failures.append("ledger \(ledgerCount): 对比差额") }
            if baselineCents == 0, comparison.growthPercent != nil { failures.append("ledger \(ledgerCount): 零基期不应有增长率") }

            if !failures.isEmpty { break }
        }
        XCTAssertTrue(failures.isEmpty, "种子固定，失败可稳定复现：\(failures.prefix(12).joined(separator: "；"))")
        XCTAssertEqual(ledgerCount, failures.isEmpty ? 1000 : ledgerCount)
    }

    // MARK: - 读取器（内存库）：软删 / 转账腿 / 对账调整 / 未来流水 / 副本 / 退款 asOf / 孤儿退款

    @MainActor
    func testReaderBuildsSnapshotWithRefundAsOfCutoffAndExclusions() throws {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction"])
        let repo = FinanceRepository(context: context)
        let calendar = self.calendar
        let dec10 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10))!
        let dec20 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20))!
        let dec28 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28))!
        let asOf = calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 12))!
        let monthEnd = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59))!

        func insert(_ amount: String, _ date: Date, type: String = "expense", refundOf: UUID? = nil,
                    transfer: UUID? = nil, reconciliation: Bool = false, deletedAt: Date? = nil, id: UUID = UUID()) -> UUID {
            let tx = context.insertTestObject(Transaction.self)
            tx.id = id
            tx.amount = NSDecimalNumber(string: amount)
            tx.type = type
            tx.date = date
            tx.createdAt = date
            tx.updatedAt = date
            tx.isAICreated = false
            tx.isReconciliationAdjustment = reconciliation
            tx.refundOfTransactionId = refundOf
            tx.transferGroupId = transfer
            tx.deletedAt = deletedAt
            tx.installmentIndex = 1
            tx.installmentTotal = 1
            return id
        }

        let treated = insert("1659", dec10)
        insert("1343", dec20, type: "income", refundOf: treated)          // 已到账退款：扣
        insert("100", dec28, type: "income", refundOf: treated)           // 截至时刻之后的退款：不提前扣
        insert("135", dec20)
        let deleted = insert("500", dec20, deletedAt: dec20)              // 软删除：不进快照
        insert("20", dec20, type: "income", refundOf: deleted)            // 原单已删的退款：孤儿，必须暴露
        let transferGroup = UUID()
        insert("300", dec20, transfer: transferGroup)                     // 转账两条腿：不进快照
        insert("300", dec20, type: "income", transfer: transferGroup)
        insert("88", dec20, reconciliation: true)                         // 对账调整：不进快照
        let copiedID = insert("40", dec20)
        insert("40", dec20, id: copiedID)                                 // 同 ID 副本：只取一条
        insert("77", dec20)
        insert("135", dec20)                                              // 与上面那笔 135 同额不同 ID：两笔都保留

        try context.save()
        let snapshot = try repo.loadFinanceFactSnapshotSync(from: nil, to: monthEnd, asOf: asOf, projectNameByID: [:])

        XCTAssertEqual(snapshot.expenses.count, 5, "1659 / 135 / 40 / 77 / 135：删、转账、调整、未来都不算，同额不同 ID 保留，副本只取一条")
        let treatedRow = try XCTUnwrap(snapshot.expenses.first { $0.id == treated })
        XCTAssertEqual(treatedRow.refundedAmount, d("1343"), "只扣截至查询时刻已发生的退款")
        XCTAssertEqual(treatedRow.netAmount, d("316"))
        XCTAssertEqual(snapshot.expenses.filter { $0.amount == d("135") }.count, 2, "同额不同 ID 的两笔都保留")
        XCTAssertEqual(snapshot.orphanRefunds.map(\.amount), [d("20")], "原单已删除的退款作为孤儿暴露")
        let metrics = FinanceFactCalculator.metrics(expenses: snapshot.expenses)
        XCTAssertEqual(metrics.netExpense, d("316") + d("135") + d("40") + d("77") + d("135"))
        XCTAssertTrue(FinanceFactCalculator.verify(expenses: snapshot.expenses, metrics: metrics).isEmpty)

        // 截至时刻推到 28 号之后：第二笔退款进入快照，实付随之变化
        let laterAsOf = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29))!
        let laterSnapshot = try repo.loadFinanceFactSnapshotSync(from: nil, to: monthEnd, asOf: laterAsOf, projectNameByID: [:])
        XCTAssertEqual(laterSnapshot.expenses.first { $0.id == treated }?.refundedAmount, d("1443"))
        XCTAssertEqual(laterSnapshot.expenses.first { $0.id == treated }?.netAmount, d("216"))
    }

    @MainActor
    func testRefundedTotalsExcludeFutureRefunds() async throws {
        let context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction"])
        let repo = FinanceRepository(context: context)
        let dec10 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10))!
        let dec28 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28))!
        let asOf26 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 26))!
        func insert(_ amount: String, _ date: Date, type: String, refundOf: UUID? = nil) {
            let tx = context.insertTestObject(Transaction.self)
            tx.id = UUID()
            tx.amount = NSDecimalNumber(string: amount)
            tx.type = type
            tx.date = date
            tx.createdAt = date
            tx.updatedAt = date
            tx.isAICreated = false
            tx.isReconciliationAdjustment = false
            tx.refundOfTransactionId = refundOf
            tx.installmentIndex = 1
            tx.installmentTotal = 1
        }
        insert("100", dec10, type: "expense")
        let originalID = (try context.fetch(Transaction.fetchRequest()).first { $0.amount == 100 })!.id
        insert("30", dec10, type: "income", refundOf: originalID)
        insert("70", dec28, type: "income", refundOf: originalID)
        try context.save()
        let totals = try await repo.refundedTotalsByOriginal(asOf: asOf26)
        XCTAssertEqual(totals[originalID], d("30"), "未来的退款不提前计入累计已退")
    }
}

// MARK: - 整数分参考计算器（与生产实现完全独立）

private struct ReferenceRow {
    let id: UUID
    let date: Date
    let grossCents: Int
    let category: String
}

private struct ReferenceLedger {
    var rows: [ReferenceRow]
    var refunds: [UUID: [Int]]

    static func random(_ g: inout SplitMix64) -> ReferenceLedger {
        let rowCount = Int(g.next() % 61)
        var rows: [ReferenceRow] = []
        var refunds: [UUID: [Int]] = [:]
        let categories = ["餐饮", "交通", "宠物", "居住", "娱乐"]
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<rowCount {
            let id = UUID()
            let gross = Int(g.next() % 3_000_00)
            rows.append(ReferenceRow(id: id, date: base.addingTimeInterval(Double(g.next() % 86_400 * 40)), grossCents: gross, category: categories[Int(g.next() % 5)]))
            let refundCount: Int
            switch g.next() % 10 {
            case 0, 1, 2: refundCount = 0
            case 3, 4, 5, 6: refundCount = 1
            case 7, 8: refundCount = 2
            default: refundCount = 3
            }
            var list: [Int] = []
            for _ in 0..<refundCount {
                // 三成概率整退、一成概率超退，其余部分退
                let roll = g.next() % 10
                let cents: Int
                if roll < 3 { cents = gross }
                else if roll < 4 { cents = gross + Int(g.next() % 5_000) }
                else { cents = Int(g.next() % UInt64(max(gross, 1))) }
                list.append(cents)
            }
            if !list.isEmpty { refunds[id] = list }
        }
        return ReferenceLedger(rows: rows, refunds: refunds)
    }

    struct Reference {
        var grossCents: Int
        var refundedCents: Int
        var netCents: Int
        var consumptionCount: Int
        var refundCount: Int
        var fullyRefundedCount: Int
        var overRefundedCount: Int
        var largestNetCents: Int
        var categoryNetCents: [String: Int]
        var categoryCounts: [String: Int]
    }

    func reference() -> Reference {
        var gross = 0, refunded = 0, net = 0, consumption = 0, refundCount = 0, fullyRefunded = 0, overRefunded = 0, largest = 0
        var categoryNet: [String: Int] = [:]
        var categoryCounts: [String: Int] = [:]
        for row in rows {
            let list = refunds[row.id] ?? []
            var sum = 0
            for r in list { sum += r }
            var netForRow = row.grossCents - sum
            if netForRow < 0 { netForRow = 0 }
            if sum > row.grossCents { overRefunded += 1 }
            gross += row.grossCents
            refunded += sum
            net += netForRow
            refundCount += list.count
            if sum > 0, netForRow == 0 { fullyRefunded += 1 }
            if netForRow > 0 {
                consumption += 1
                categoryNet[row.category, default: 0] += netForRow
                categoryCounts[row.category, default: 0] += 1
                if netForRow > largest { largest = netForRow }
            } else {
                categoryNet[row.category, default: 0] += 0
                if categoryCounts[row.category] == nil { categoryCounts[row.category] = 0 }
            }
        }
        return Reference(
            grossCents: gross, refundedCents: refunded, netCents: net, consumptionCount: consumption,
            refundCount: refundCount, fullyRefundedCount: fullyRefunded, overRefundedCount: overRefunded,
            largestNetCents: largest, categoryNetCents: categoryNet, categoryCounts: categoryCounts
        )
    }

    /// 占比（百分数，保留两位 = 整数「百分之一分」），整数运算的银行家舍入
    static func ratioHundredths(partCents: Int, wholeCents: Int) -> Int? {
        guard wholeCents > 0 else { return nil }
        // percent = part / whole * 100；两位小数 → part * 10000 / whole
        let numerator = partCents * 10_000
        let quotient = numerator / wholeCents
        let remainder = numerator % wholeCents
        let twice = remainder * 2
        if twice > wholeCents { return quotient + 1 }
        if twice < wholeCents { return quotient }
        return quotient % 2 == 0 ? quotient : quotient + 1
    }
}

/// SplitMix64：自己实现的确定性伪随机，不依赖系统 RNG
private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
