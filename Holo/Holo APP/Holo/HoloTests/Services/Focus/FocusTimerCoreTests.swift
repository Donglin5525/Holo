//
//  FocusTimerCoreTests.swift
//  HoloTests
//
//  专注计时核心：按绝对时间推算，暂停/恢复/休息/放下记录。
//

import XCTest
@testable import Holo

final class FocusTimerCoreTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeState(minutes: Int = 25, rest: Int = 5) -> FocusTimerState {
        FocusTimerCore.start(theme: .moon, binding: .none, plannedMinutes: minutes, restMinutes: rest, now: t0)
    }

    func testRemainingAndProgressFollowAbsoluteTime() {
        let s = makeState()
        XCTAssertEqual(FocusTimerCore.remainingSeconds(s, now: t0), 1500, accuracy: 0.001)
        XCTAssertEqual(FocusTimerCore.remainingSeconds(s, now: t0.addingTimeInterval(600)), 900, accuracy: 0.001)
        XCTAssertEqual(FocusTimerCore.progress(s, now: t0.addingTimeInterval(600)), 0.4, accuracy: 0.0001)
    }

    func testPauseFreezesAndResumeContinues() {
        var s = makeState()
        s = FocusTimerCore.pause(s, now: t0.addingTimeInterval(600))
        XCTAssertTrue(s.isPaused)
        // 暂停一小时，剩余不变
        XCTAssertEqual(FocusTimerCore.remainingSeconds(s, now: t0.addingTimeInterval(4200)), 900, accuracy: 0.001)
        XCTAssertNil(FocusTimerCore.phaseEndDate(s, now: t0.addingTimeInterval(4200)))
        s = FocusTimerCore.resume(s, now: t0.addingTimeInterval(4200))
        XCTAssertEqual(FocusTimerCore.remainingSeconds(s, now: t0.addingTimeInterval(4500)), 600, accuracy: 0.001)
        XCTAssertEqual(FocusTimerCore.phaseEndDate(s, now: t0.addingTimeInterval(4500)), t0.addingTimeInterval(5100))
    }

    func testPauseAndResumeAreIdempotent() {
        let s = makeState()
        XCTAssertEqual(FocusTimerCore.resume(s, now: t0.addingTimeInterval(10)), s, "运行中再 resume 不变")
        let p = FocusTimerCore.pause(s, now: t0.addingTimeInterval(10))
        XCTAssertEqual(FocusTimerCore.pause(p, now: t0.addingTimeInterval(99)), p, "暂停中再 pause 不变")
    }

    func testPhaseFinishesAndElapsedIsClamped() {
        let s = makeState()
        XCTAssertFalse(FocusTimerCore.isPhaseFinished(s, now: t0.addingTimeInterval(1499)))
        XCTAssertTrue(FocusTimerCore.isPhaseFinished(s, now: t0.addingTimeInterval(1500)))
        XCTAssertEqual(FocusTimerCore.elapsedSeconds(s, now: t0.addingTimeInterval(99_999)), 1500, accuracy: 0.001)
        XCTAssertEqual(FocusTimerCore.progress(s, now: t0.addingTimeInterval(99_999)), 1, accuracy: 0.0001)
    }

    func testBeginRestUsesRestDuration() {
        let s = makeState()
        let rest = FocusTimerCore.beginRest(s, now: t0.addingTimeInterval(1500))
        XCTAssertEqual(rest.kind, .rest)
        XCTAssertEqual(rest.phaseTotalSeconds, 300)
        XCTAssertEqual(FocusTimerCore.remainingSeconds(rest, now: t0.addingTimeInterval(1500 + 120)), 180, accuracy: 0.001)
        XCTAssertEqual(rest.sessionStartedAt, t0, "休息不改变本次专注的起点")
    }

    func testSnapshotForCompletedAndAbandoned() {
        let habitID = UUID()
        var s = FocusTimerCore.start(theme: .ink, binding: .habit(id: habitID, title: "阅读"), plannedMinutes: 25, restMinutes: 5, now: t0)
        let giveUp = FocusTimerCore.makeSnapshot(s, completed: false, now: t0.addingTimeInterval(700))
        XCTAssertFalse(giveUp.completed)
        XCTAssertEqual(giveUp.spentSeconds, 700)
        XCTAssertEqual(giveUp.plannedSeconds, 1500)
        XCTAssertEqual(giveUp.countedMinutes, 0, "放下不计入专注时长")
        XCTAssertEqual(giveUp.binding.id, habitID)

        s = FocusTimerCore.pause(s, now: t0.addingTimeInterval(1500))
        let done = FocusTimerCore.makeSnapshot(s, completed: true, now: t0.addingTimeInterval(1500))
        XCTAssertTrue(done.completed)
        XCTAssertEqual(done.spentSeconds, 1500)
        XCTAssertEqual(done.countedMinutes, 25)
        XCTAssertEqual(done.theme, .ink)
    }

    func testStateSurvivesCodableRoundTrip() throws {
        let s = FocusTimerCore.pause(makeState(), now: t0.addingTimeInterval(300))
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(FocusTimerState.self, from: data)
        XCTAssertEqual(back, s)
    }

    func testMinimumDurationGuard() {
        let s = FocusTimerCore.start(theme: .moon, binding: .none, plannedMinutes: 0, restMinutes: -3, now: t0)
        XCTAssertEqual(s.plannedSeconds, 60, "计划时长至少 1 分钟")
        XCTAssertEqual(s.restSeconds, 0)
    }

    func testUnknownThemeFallsBackToMoon() {
        XCTAssertEqual(FocusTheme.resolve("nonsense"), .moon)
        XCTAssertEqual(FocusTheme.resolve(nil), .moon)
        XCTAssertEqual(FocusTheme.resolve("ink"), .ink)
    }
}
