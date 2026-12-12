import XCTest
@testable import Holo

/// 记忆洞察云端路由决策（2026-12-04 洞察可信度方案 §3.2/§3.4）。
/// 每条用例对应审查表里的一个风险点（R1~R9），防止后续改动让自动路径重新变得"吵"或"贵"。
final class HoloInsightCloudRoutePolicyTests: XCTestCase {

    private func input(
        trigger: HoloInsightTrigger = .automatic,
        period: MemoryInsightPeriodType = .weekly,
        rollout: Bool = true,
        consent: Bool = true,
        quota: Int? = 1,
        isPlus: Bool? = false,
        slotFree: Bool = true,
        failures: Int = 0,
        lastFailure: Date? = nil,
        now: Date = Date(timeIntervalSince1970: 1_800_000_000)
    ) -> HoloInsightRouteInput {
        HoloInsightRouteInput(
            trigger: trigger, periodType: period, cloudRolloutEnabled: rollout,
            cloudConsentGranted: consent, quotaRemaining: quota, isPlus: isPlus,
            cloudSlotFree: slotFree, autoFailureCount: failures,
            lastAutoFailureAt: lastFailure, now: now
        )
    }

    // MARK: - 手动

    func test手动_灰度开且已同意_走云端() {
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(trigger: .manual)), .cloud)
    }

    func test手动_灰度关_保持本地既有行为() {
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(trigger: .manual, rollout: false)), .local)
    }

    func test手动_未同意云端隐私_弹说明而不是静默上传() {
        XCTAssertEqual(
            HoloInsightCloudRoutePolicy.decide(input(trigger: .manual, consent: false)),
            .needsCloudConsent
        )
    }

    func test手动_额度为0_不发起必败任务() {
        XCTAssertEqual(
            HoloInsightCloudRoutePolicy.decide(input(trigger: .manual, quota: 0)),
            .skip(.quotaExhausted)
        )
    }

    func test手动_额度未知_放行由后端兜底() {
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(trigger: .manual, quota: nil)), .cloud)
    }

    func test手动_任务位被占_不抢占() {
        XCTAssertEqual(
            HoloInsightCloudRoutePolicy.decide(input(trigger: .manual, slotFree: false)),
            .skip(.cloudSlotBusy)
        )
    }

    // MARK: - 自动：隐私（R3）

    func test自动_未同意云端隐私_不弹窗不上传() {
        XCTAssertEqual(
            HoloInsightCloudRoutePolicy.decide(input(consent: false)),
            .skip(.cloudConsentMissing)
        )
    }

    // MARK: - 自动：额度与失败上限（R2）

    func test自动_额度为0_静默跳过() {
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(quota: 0)), .skip(.quotaExhausted))
    }

    func test自动_本周期失败达3次_不再尝试() {
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(failures: 3)), .skip(.autoAttemptLimited))
    }

    func test自动_失败2次且已过冷却_允许再试() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(
            HoloInsightCloudRoutePolicy.decide(input(failures: 2, lastFailure: now.addingTimeInterval(-601), now: now)),
            .cloud
        )
    }

    func test自动_刚失败10分钟内_冷却中不连发() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(
            HoloInsightCloudRoutePolicy.decide(input(failures: 1, lastFailure: now.addingTimeInterval(-599), now: now)),
            .skip(.autoAttemptLimited)
        )
    }

    // MARK: - 自动：任务位（R4）

    func test自动_任务位被占_不抢占用户发起的任务() {
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(slotFree: false)), .skip(.cloudSlotBusy))
    }

    // MARK: - 自动：档位（R9 + 免费版不推日回放）

    func test自动_免费版周观察_走云端() {
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(period: .weekly, isPlus: false)), .cloud)
    }

    func test自动_免费版日回放和月回放_一律不自动() {
        for period in [MemoryInsightPeriodType.daily, .monthly] {
            XCTAssertEqual(
                HoloInsightCloudRoutePolicy.decide(input(period: period, isPlus: false)),
                .skip(.freeTierAutoDisallowed), "\(period)"
            )
        }
    }

    func test自动_权益未落定_日月回放不冒险消耗名额_周观察不受影响() {
        XCTAssertEqual(
            HoloInsightCloudRoutePolicy.decide(input(period: .daily, isPlus: nil)),
            .skip(.entitlementUnknown)
        )
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(period: .weekly, isPlus: nil)), .cloud)
    }

    func test自动_Plus日回放_走云端() {
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(period: .daily, isPlus: true)), .cloud)
    }

    // MARK: - 自动：灰度关

    func test自动_灰度关_周观察保持既有前台补偿_日月回放仍受档位约束() {
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(period: .weekly, rollout: false)), .local)
        XCTAssertEqual(
            HoloInsightCloudRoutePolicy.decide(input(period: .daily, rollout: false, isPlus: false)),
            .skip(.freeTierAutoDisallowed)
        )
        XCTAssertEqual(HoloInsightCloudRoutePolicy.decide(input(period: .daily, rollout: false, isPlus: true)), .local)
    }

    // MARK: - 失败账本

    func test账本_记失败累加_重置清零_周期互不影响() {
        let suite = "HoloInsightAutoAttemptLedgerTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = HoloInsightAutoAttemptLedger(defaults: defaults)

        let weekA = HoloInsightAutoAttemptLedger.periodKey(.weekly, start: Date(timeIntervalSince1970: 1_000_000))
        let weekB = HoloInsightAutoAttemptLedger.periodKey(.weekly, start: Date(timeIntervalSince1970: 2_000_000))
        XCTAssertEqual(ledger.record(for: weekA).failureCount, 0)

        let t = Date(timeIntervalSince1970: 1_800_000_000)
        ledger.recordFailure(periodKey: weekA, at: t)
        ledger.recordFailure(periodKey: weekA, at: t.addingTimeInterval(60))
        XCTAssertEqual(ledger.record(for: weekA).failureCount, 2)
        XCTAssertEqual(ledger.record(for: weekA).lastFailureAt, t.addingTimeInterval(60))
        XCTAssertEqual(ledger.record(for: weekB).failureCount, 0, "不同周期互不影响")

        ledger.reset(periodKey: weekA)
        XCTAssertEqual(ledger.record(for: weekA), .init(failureCount: 0, lastFailureAt: nil))
    }
}
