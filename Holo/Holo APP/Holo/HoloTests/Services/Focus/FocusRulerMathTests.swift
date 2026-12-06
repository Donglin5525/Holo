import XCTest
@testable import Holo

final class FocusRulerMathTests: XCTestCase {
    func testTickLevels() {
        XCTAssertEqual(FocusRulerMath.tickLevel(for: 7), 0)
        XCTAssertEqual(FocusRulerMath.tickLevel(for: 25), 1)
        XCTAssertEqual(FocusRulerMath.tickLevel(for: 30), 2)
    }

    func testOffsetValueRoundTripAndClamp() {
        let range = 1...180
        XCTAssertEqual(FocusRulerMath.value(forOffset: FocusRulerMath.offset(forValue: 25, range: range), range: range), 25)
        XCTAssertEqual(FocusRulerMath.value(forOffset: -50, range: range), 1)
        XCTAssertEqual(FocusRulerMath.value(forOffset: 99999, range: range), 180)
        XCTAssertEqual(FocusRulerMath.value(forOffset: 0, range: 0...30), 0)
    }

    func testStrongestLevelAcrossFastFling() {
        XCTAssertNil(FocusRulerMath.strongestLevel(from: 5, to: 5))
        XCTAssertEqual(FocusRulerMath.strongestLevel(from: 21, to: 22), 0)
        XCTAssertEqual(FocusRulerMath.strongestLevel(from: 21, to: 26), 1)   // 经过 25
        XCTAssertEqual(FocusRulerMath.strongestLevel(from: 28, to: 41), 2)   // 经过 30、40
        XCTAssertEqual(FocusRulerMath.strongestLevel(from: 44, to: 41), 0)   // 向下不含起点
        XCTAssertEqual(FocusRulerMath.strongestLevel(from: 31, to: 29), 2)   // 经过 30 向下
    }
}
