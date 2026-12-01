//
//  LedgerBarScaleTests.swift
//  HoloTests
//
//  账本首页迷你柱规则：无数据、不足 3 天、日均边界、2 倍边界、单日巨额的柱高缩放。
//

import XCTest
@testable import Holo

final class LedgerBarScaleTests: XCTestCase {

    // MARK: - 无数据

    func test_emptyMonth_noBarNoHighlight() {
        let scale = LedgerBarScale(dailyExpenses: [])
        XCTAssertEqual(scale.maxExpense, 0)
        XCTAssertNil(scale.average)
        XCTAssertEqual(scale.mark(for: 100), LedgerBarScale.Mark.none)
    }

    func test_zeroAndNegativeDays_countAsNoExpense() {
        let scale = LedgerBarScale(dailyExpenses: [0, -50, 0])
        XCTAssertEqual(scale.maxExpense, 0)
        XCTAssertNil(scale.average)
        XCTAssertEqual(scale.mark(for: 0), LedgerBarScale.Mark.none)
    }

    // MARK: - 不足 3 天

    func test_fewerThanThreeRecordedDays_drawsBarsButNeverRed() {
        let scale = LedgerBarScale(dailyExpenses: [100, 900, 0, 0])
        XCTAssertNil(scale.average)
        let big = scale.mark(for: 900)
        XCTAssertEqual(big.ratio, 1, accuracy: 1e-9)
        XCTAssertFalse(big.isHigh)
        XCTAssertFalse(big.isKey)
    }

    func test_exactlyThreeRecordedDays_enablesAverage() {
        let scale = LedgerBarScale(dailyExpenses: [100, 200, 300, 0])
        // 日均按有支出的 3 天算：600 / 3 = 200，0 支出的日子不摊薄
        XCTAssertEqual(scale.average ?? -1, 200, accuracy: 1e-9)
    }

    // MARK: - 日均边界（≥ 即红）

    func test_averageBoundary_equalIsHigh() {
        let scale = LedgerBarScale(dailyExpenses: [100, 200, 300])
        XCTAssertTrue(scale.mark(for: 200).isHigh)
        XCTAssertFalse(scale.mark(for: 199.99).isHigh)
    }

    // MARK: - 2 倍边界（≥ 即重点）

    func test_keyBoundary_twiceAverage() {
        // 日均 = (100+100+400)/3 = 200 → 重点门槛 400
        let scale = LedgerBarScale(dailyExpenses: [100, 100, 400])
        let atBoundary = scale.mark(for: 400)
        XCTAssertTrue(atBoundary.isKey)
        XCTAssertTrue(atBoundary.isHigh)
        let below = scale.mark(for: 399.99)
        XCTAssertFalse(below.isKey)
        XCTAssertTrue(below.isHigh)
    }

    // MARK: - 柱高缩放

    func test_hugeSingleDay_sqrtScalingKeepsSmallDaysVisible() {
        let scale = LedgerBarScale(dailyExpenses: [10_000, 100, 25, 0])
        XCTAssertEqual(scale.mark(for: 10_000).ratio, 1, accuracy: 1e-9)
        // sqrt(100/10000) = 0.1，sqrt(25/10000) = 0.05
        XCTAssertEqual(scale.mark(for: 100).ratio, 0.1, accuracy: 1e-9)
        XCTAssertEqual(scale.mark(for: 25).ratio, 0.05, accuracy: 1e-9)

        // 周条：最高 18pt，最矮 3pt
        XCTAssertEqual(LedgerBarScale.barHeight(ratio: 1, maxHeight: 18), 18, accuracy: 1e-9)
        XCTAssertEqual(LedgerBarScale.barHeight(ratio: 0.1, maxHeight: 18), 4.5, accuracy: 1e-9)
        XCTAssertEqual(LedgerBarScale.barHeight(ratio: 0, maxHeight: 18), 0)
        // 超出比例的值被夹到最高
        XCTAssertEqual(LedgerBarScale.barHeight(ratio: 3, maxHeight: 12), 12, accuracy: 1e-9)
    }

    func test_linearRatio_forDayHeaderLine() {
        let scale = LedgerBarScale(dailyExpenses: [1_000, 250])
        XCTAssertEqual(scale.linearRatio(for: 250), 0.25, accuracy: 1e-9)
        XCTAssertEqual(scale.linearRatio(for: 0), 0)
    }
}
