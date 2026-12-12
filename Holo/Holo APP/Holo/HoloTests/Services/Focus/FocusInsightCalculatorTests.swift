//
//  FocusInsightCalculatorTests.swift
//  HoloTests
//
//  「有专注的日子，习惯完成率」对照：样本不足、差距不明显、反向时都不说话。
//

import XCTest
@testable import Holo

final class FocusInsightCalculatorTests: XCTestCase {

    private let cal = Calendar(identifier: .gregorian)
    private func day(_ i: Int) -> Date { cal.date(byAdding: .day, value: i, to: cal.date(from: DateComponents(year: 2026, month: 1, day: 1))!)! }

    private func make(focus: Set<Int>, rates: [Int: Double], days: Int = 20) -> (Set<Date>, [Date: Double], [Date]) {
        (Set(focus.map(day)), Dictionary(uniqueKeysWithValues: rates.map { (day($0.key), $0.value) }), (0..<days).map(day))
    }

    func testContrastWhenFocusDaysHaveHigherCompletion() {
        let focus = Set(0..<10)
        var rates: [Int: Double] = [:]
        for i in 0..<10 { rates[i] = 0.8 }
        for i in 10..<20 { rates[i] = 0.4 }
        let (f, r, w) = make(focus: focus, rates: rates)
        let c = FocusInsightCalculator.habitContrast(focusDays: f, completionByDay: r, window: w)
        XCTAssertEqual(c?.withFocusPercent, 80)
        XCTAssertEqual(c?.withoutFocusPercent, 40)
        XCTAssertEqual(c?.daysWithFocus, 10)
        XCTAssertEqual(c?.daysWithoutFocus, 10)
    }

    func testMissingCompletionDaysCountAsZero() {
        let (f, r, w) = make(focus: Set(0..<10), rates: Dictionary(uniqueKeysWithValues: (0..<10).map { ($0, 1.0) }))
        let c = FocusInsightCalculator.habitContrast(focusDays: f, completionByDay: r, window: w)
        XCTAssertEqual(c?.withFocusPercent, 100)
        XCTAssertEqual(c?.withoutFocusPercent, 0)
    }

    func testNoConclusionWhenEitherGroupTooSmall() {
        let (f, r, w) = make(focus: Set(0..<3), rates: [0: 1, 1: 1, 2: 1])
        XCTAssertNil(FocusInsightCalculator.habitContrast(focusDays: f, completionByDay: r, window: w), "专注日只有 3 天")
        let (f2, r2, w2) = make(focus: Set(0..<18), rates: [:])
        XCTAssertNil(FocusInsightCalculator.habitContrast(focusDays: f2, completionByDay: r2, window: w2), "没专注的日子只有 2 天")
    }

    func testNoConclusionWhenGapIsSmallOrReversed() {
        var close: [Int: Double] = [:]
        for i in 0..<20 { close[i] = i < 10 ? 0.52 : 0.50 }
        let (f, r, w) = make(focus: Set(0..<10), rates: close)
        XCTAssertNil(FocusInsightCalculator.habitContrast(focusDays: f, completionByDay: r, window: w), "差 2 个百分点不说")
        var reversed: [Int: Double] = [:]
        for i in 0..<20 { reversed[i] = i < 10 ? 0.3 : 0.7 }
        let (f2, r2, w2) = make(focus: Set(0..<10), rates: reversed)
        XCTAssertNil(FocusInsightCalculator.habitContrast(focusDays: f2, completionByDay: r2, window: w2), "反过来也不说，不贬低专注")
    }
}
