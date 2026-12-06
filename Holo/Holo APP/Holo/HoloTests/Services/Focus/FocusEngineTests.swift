//
//  FocusEngineTests.swift
//  HoloTests
//
//  专注引擎：开始 / 暂停 / 放下 / 到点完成 / 休息 / 被杀后恢复 / 锁屏指令。
//  通知与 Live Activity 用假实现，数据库用共享测试容器。
//

import XCTest
import CoreData
@testable import Holo

@MainActor
private final class FakeNotifier: FocusPhaseNotifying {
    var scheduled: [(id: String, at: Date)] = []
    var cancelled = 0
    func schedule(id: String, title: String, body: String, at date: Date, now: Date) { scheduled.append((id, date)) }
    func cancel(id: String) { cancelled += 1 }
}

@MainActor
private final class FakeActivity: FocusActivityControlling {
    var states: [FocusTimerState?] = []
    func sync(_ state: FocusTimerState?, now: Date) { states.append(state) }
}

@MainActor
final class FocusEngineTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var context: NSManagedObjectContext { CoreDataTestSupport.sharedTestContainer.viewContext }

    private struct Rig {
        let engine: FocusEngine
        let repo: FocusSessionRepository
        let notifier: FakeNotifier
        let activity: FakeActivity
        let defaults: UserDefaults
    }

    private func makeRig(defaults: UserDefaults? = nil) throws -> Rig {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "FocusSession")
        for obj in try context.fetch(request) { if let mo = obj as? NSManagedObject { context.delete(mo) } }
        try context.save()
        let suite = "holo.focus.test.\(UUID().uuidString)"
        let d = defaults ?? UserDefaults(suiteName: suite) ?? .standard
        let repo = FocusSessionRepository(context: context)
        let notifier = FakeNotifier(), activity = FakeActivity()
        let engine = FocusEngine(defaults: d, repository: { repo }, notifier: notifier, activity: activity)
        CoreDataTestSupport.retain(repo, notifier, activity, engine)
        return Rig(engine: engine, repo: repo, notifier: notifier, activity: activity, defaults: d)
    }

    func testStartSchedulesEndNotificationAndStartsActivity() throws {
        let rig = try makeRig()
        rig.engine.plannedMinutes = 25
        rig.engine.start(binding: .none, now: t0)
        XCTAssertTrue(rig.engine.isActive)
        XCTAssertEqual(rig.notifier.scheduled.last?.at, t0.addingTimeInterval(1500))
        XCTAssertNotNil(rig.activity.states.last ?? nil, "开始后活动应带着状态")
    }

    func testPauseCancelsNotificationAndResumeReschedules() throws {
        let rig = try makeRig()
        rig.engine.start(binding: .none, now: t0)
        let before = rig.notifier.scheduled.count
        rig.engine.pause(now: t0.addingTimeInterval(600))
        XCTAssertTrue(rig.engine.timerState?.isPaused == true)
        XCTAssertEqual(rig.notifier.scheduled.count, before, "暂停不再排新通知")
        rig.engine.resume(now: t0.addingTimeInterval(900))
        XCTAssertEqual(rig.notifier.scheduled.last?.at, t0.addingTimeInterval(900 + 900), "剩余 15 分钟，从恢复时刻起算")
    }

    func testGiveUpRecordsAbandonedAndEndsActivity() throws {
        let rig = try makeRig()
        rig.engine.start(binding: .none, now: t0)
        rig.engine.giveUp(now: t0.addingTimeInterval(420))
        XCTAssertEqual(rig.engine.stage, .idle)
        let all = try rig.repo.allSnapshots()
        XCTAssertEqual(all.count, 1)
        XCTAssertFalse(all[0].completed)
        XCTAssertEqual(all[0].spentSeconds, 420)
        XCTAssertTrue(rig.activity.states.last.map { $0 == nil } ?? false)
    }

    func testRefreshAtEndRecordsCompletedAndWaitsForUserChoice() throws {
        let rig = try makeRig()
        rig.engine.restMinutes = 5
        rig.engine.start(binding: .habit(id: UUID(), title: "阅读"), now: t0)
        rig.engine.refresh(now: t0.addingTimeInterval(1499))
        XCTAssertTrue(rig.engine.isActive, "差 1 秒还没到点")
        rig.engine.refresh(now: t0.addingTimeInterval(1500))
        guard case .focusFinished(let snap, let rest) = rig.engine.stage else { return XCTFail("应进入结算阶段：\(rig.engine.stage)") }
        XCTAssertTrue(snap.completed)
        XCTAssertEqual(rest, 300)
        XCTAssertEqual(try rig.repo.allSnapshots().count, 1)
        XCTAssertEqual(try rig.repo.allSnapshots()[0].binding.title, "阅读")
    }

    func testLateWakeUpStillRecordsTrueEndTime() throws {
        let rig = try makeRig()
        rig.engine.start(binding: .none, now: t0)
        // App 在后台被晚唤醒：到点 10 分钟之后才 refresh
        rig.engine.refresh(now: t0.addingTimeInterval(1500 + 600))
        let record = try context.fetch(FocusSession.fetchRequest()).first
        XCTAssertEqual(record?.endedAt?.timeIntervalSince1970 ?? 0, t0.addingTimeInterval(1500).timeIntervalSince1970, accuracy: 1)
    }

    func testRestPhaseFlowAndFinish() throws {
        let rig = try makeRig()
        rig.engine.restMinutes = 5
        rig.engine.start(binding: .none, now: t0)
        rig.engine.refresh(now: t0.addingTimeInterval(1500))
        rig.engine.beginRest(now: t0.addingTimeInterval(1510))
        XCTAssertEqual(rig.engine.timerState?.kind, .rest)
        rig.engine.refresh(now: t0.addingTimeInterval(1510 + 300))
        XCTAssertEqual(rig.engine.stage, .restFinished)
        rig.engine.finishAll(now: t0.addingTimeInterval(2000))
        XCTAssertEqual(rig.engine.stage, .idle)
        XCTAssertEqual(try rig.repo.allSnapshots().count, 1, "休息不产生记录")
    }

    func testGiveUpDuringRestDoesNotCreateRecord() throws {
        let rig = try makeRig()
        rig.engine.start(binding: .none, now: t0)
        rig.engine.refresh(now: t0.addingTimeInterval(1500))
        rig.engine.beginRest(now: t0.addingTimeInterval(1500))
        rig.engine.giveUp(now: t0.addingTimeInterval(1600))
        XCTAssertEqual(try rig.repo.allSnapshots().count, 1)
        XCTAssertEqual(rig.engine.stage, .idle)
    }

    func testRestoreRunningSessionFromPersistedState() throws {
        let first = try makeRig()
        first.engine.start(binding: .task(id: UUID(), title: "写周报"), now: Date())
        let second = FocusEngine(defaults: first.defaults, repository: { first.repo }, notifier: FakeNotifier(), activity: FakeActivity())
        CoreDataTestSupport.retain(second)
        XCTAssertTrue(second.isActive, "被杀后重开应接回进行中的专注")
        XCTAssertEqual(second.timerState?.binding.title, "写周报")
    }

    func testRestoreAfterEndRecordsCompletion() throws {
        let rig = try makeRig()
        let old = FocusTimerCore.start(theme: .ink, binding: .none, plannedMinutes: 25, restMinutes: 5, now: Date().addingTimeInterval(-3600))
        rig.defaults.set(try JSONEncoder().encode(old), forKey: "holo.focus.timerState.v1")
        let engine = FocusEngine(defaults: rig.defaults, repository: { rig.repo }, notifier: FakeNotifier(), activity: FakeActivity())
        CoreDataTestSupport.retain(engine)
        guard case .focusFinished = engine.stage else { return XCTFail("早已到点的专注，恢复时应直接结算：\(engine.stage)") }
        XCTAssertEqual(try rig.repo.allSnapshots().count, 1)
    }

    func testRemoteCommandsTogglePauseAndGiveUp() throws {
        let rig = try makeRig()
        rig.engine.start(binding: .none, now: t0)
        rig.engine.handle(.togglePause, now: t0.addingTimeInterval(60))
        XCTAssertTrue(rig.engine.timerState?.isPaused == true)
        rig.engine.handle(.togglePause, now: t0.addingTimeInterval(120))
        XCTAssertTrue(rig.engine.timerState?.isPaused == false)
        rig.engine.handle(.giveUp, now: t0.addingTimeInterval(180))
        XCTAssertEqual(rig.engine.stage, .idle)
    }

    func testStartIsIgnoredWhileAnotherSessionIsRunning() throws {
        let rig = try makeRig()
        rig.engine.start(binding: .none, now: t0)
        let id = rig.engine.timerState?.sessionID
        rig.engine.start(binding: .habit(id: UUID(), title: "x"), now: t0.addingTimeInterval(5))
        XCTAssertEqual(rig.engine.timerState?.sessionID, id, "同一时间只有一个专注")
    }

    func testPreferencesPersistAcrossInstances() throws {
        let rig = try makeRig()
        rig.engine.plannedMinutes = 45
        rig.engine.restMinutes = 10
        rig.engine.theme = .tide
        let again = FocusEngine(defaults: rig.defaults, repository: { rig.repo }, notifier: FakeNotifier(), activity: FakeActivity())
        CoreDataTestSupport.retain(again)
        XCTAssertEqual(again.plannedMinutes, 45)
        XCTAssertEqual(again.restMinutes, 10)
        XCTAssertEqual(again.theme, .tide)
    }
}
