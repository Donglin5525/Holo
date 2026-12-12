import XCTest
@testable import Holo

final class FocusPowerGovernorTests: XCTestCase {
    private func ctx(_ edit: (inout FocusPowerContext) -> Void = { _ in }) -> FocusPowerContext {
        var c = FocusPowerContext(batteryLevel: 0.8)
        edit(&c)
        return c
    }

    func testActiveAndIdleOnHealthyBattery() {
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx()), 60)
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.secondsSinceInteraction = 31 }), 30)
    }

    func testIdleThresholdBoundary() {
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.secondsSinceInteraction = 30 }), 60)
    }

    func testBatteryTiers() {
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.batteryLevel = 0.35 }), 30)
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.batteryLevel = 0.35; $0.secondsSinceInteraction = 60 }), 20)
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.batteryLevel = 0.1 }), 20)
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.batteryLevel = 0.1; $0.secondsSinceInteraction = 60 }), 15)
    }

    func testChargingOverridesLowBattery() {
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.batteryLevel = 0.1; $0.isCharging = true }), 60)
    }

    func testUnknownBatteryTreatedAsHigh() {
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.batteryLevel = nil }), 60)
    }

    func testLowPowerMode() {
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.lowPowerMode = true; $0.isCharging = true }), 15)
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.lowPowerMode = true; $0.secondsSinceInteraction = 99 }), 12)
    }

    func testThermalStepsDown() {
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.thermal = .fair }), 30)
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.thermal = .fair; $0.secondsSinceInteraction = 60 }), 15)
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.thermal = .serious }), 15)
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.thermal = .critical }), 0)
    }

    func testReduceMotionIsStatic() {
        XCTAssertEqual(FocusPowerGovernor.sessionFPS(ctx { $0.reduceMotion = true }), 0)
        XCTAssertEqual(FocusPowerGovernor.previewFPS(ctx { $0.reduceMotion = true }), 0)
    }

    func testPreviewRules() {
        XCTAssertEqual(FocusPowerGovernor.previewFPS(ctx()), 24)
        XCTAssertEqual(FocusPowerGovernor.previewFPS(ctx { $0.secondsSinceInteraction = 21 }), 8)
        XCTAssertEqual(FocusPowerGovernor.previewFPS(ctx { $0.lowPowerMode = true }), 0)
        XCTAssertEqual(FocusPowerGovernor.previewFPS(ctx { $0.batteryLevel = 0.1 }), 20)
        XCTAssertEqual(FocusPowerGovernor.previewFPS(ctx { $0.thermal = .serious }), 15)
    }

    func testDetailShrinksWithFPS() {
        XCTAssertEqual(FocusPowerGovernor.detail(forFPS: 60), 1)
        XCTAssertEqual(FocusPowerGovernor.detail(forFPS: 30), 0.85)
        XCTAssertEqual(FocusPowerGovernor.detail(forFPS: 20), 0.7)
        XCTAssertEqual(FocusPowerGovernor.detail(forFPS: 12), 0.5)
    }
}
