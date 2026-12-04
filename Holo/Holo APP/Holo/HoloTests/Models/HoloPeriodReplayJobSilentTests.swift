import XCTest
@testable import Holo

/// 静默回放任务（自动周观察，不写用户发言）的持久化口径。
final class HoloPeriodReplayJobSilentTests: XCTestCase {

    private func job(silent: Bool) -> HoloPeriodReplayJob {
        var job = HoloPeriodReplayJob(
            periodType: .weekly,
            periodStart: Date(timeIntervalSince1970: 1_700_000_000),
            periodEnd: Date(timeIntervalSince1970: 1_700_604_800)
        )
        job.isSilent = silent
        return job
    }

    func test静默标记经JSON往返保持() {
        let restored = HoloPeriodReplayJob(json: job(silent: true).json)
        XCTAssertEqual(restored?.isSilent, true)
    }

    func test非静默默认值与历史数据兼容() {
        XCTAssertFalse(HoloPeriodReplayJob(
            periodType: .weekly, periodStart: Date(), periodEnd: Date()
        ).isSilent)
        // 没有 silent 字段的历史任务 JSON 必须仍能解析，且视为非静默
        let legacy = job(silent: false).json
        XCTAssertFalse(legacy?.contains("silent") ?? true, "非静默任务不写 silent 字段，历史/新旧版本互相兼容")
        XCTAssertEqual(HoloPeriodReplayJob(json: legacy)?.isSilent, false)
    }
}
