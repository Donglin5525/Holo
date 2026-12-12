//
//  HoloTodaySpendInsightTests.swift
//  HoloTests
//
//  「今天」钱区块：14 天支出序列与对比句（2026-12-06 今天页重做 · 对抗评审 #6）。
//  口径与记账页一致（退款冲减）；对比句确定性生成，样本不足不输出。
//

import XCTest
@testable import Holo

final class HoloTodaySpendInsightTests: XCTestCase {

    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        return c
    }
    private func day(_ d: Int, hour: Int = 12) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: hour)) ?? Date()
    }

    func test_buckets_sumPerDay_withRefundNetting_andZeroFill() {
        let entries: [HoloTodaySpendEntry] = [
            .init(date: day(6, hour: 9), amount: 100, isExpense: true),
            .init(date: day(6, hour: 20), amount: 50, isExpense: true),
            .init(date: day(6, hour: 21), amount: -30, isExpense: true),   // 退款冲减
            .init(date: day(6, hour: 8), amount: 999, isExpense: false),   // 收入不计
            .init(date: day(4), amount: 20, isExpense: true)
        ]
        let series = HoloTodaySpendSeries.buckets(entries: entries, endingOn: day(6), days: 14, calendar: cal)
        XCTAssertEqual(series.count, 14)
        XCTAssertEqual(series.last, 120)          // 今天：100+50-30
        XCTAssertEqual(series[series.count - 3], 20)   // 12/4
        XCTAssertEqual(series[series.count - 2], 0)    // 12/5 无记录补 0
    }

    func test_note_needsEnoughHistory() {
        let sparse = [Decimal](repeating: 0, count: 13) + [80]
        XCTAssertNil(HoloTodaySpendInsight.note(series: sparse))
    }

    func test_note_lowerThanUsual() {
        var s = [Decimal](repeating: 100, count: 13)
        s.append(30)
        XCTAssertEqual(HoloTodaySpendInsight.note(series: s), "比最近两周的常态低不少。")
    }

    func test_note_higherThanUsual() {
        var s = [Decimal](repeating: 100, count: 13)
        s.append(260)
        XCTAssertEqual(HoloTodaySpendInsight.note(series: s), "比最近两周的常态高不少。")
    }

    func test_note_inLine() {
        var s = [Decimal](repeating: 100, count: 13)
        s.append(110)
        XCTAssertEqual(HoloTodaySpendInsight.note(series: s), "和最近两周的常态差不多。")
    }

    func test_note_zeroSpendToday_saysNothingForced() {
        var s = [Decimal](repeating: 100, count: 13)
        s.append(0)
        XCTAssertEqual(HoloTodaySpendInsight.note(series: s), "今天还没有支出。")
    }
}
