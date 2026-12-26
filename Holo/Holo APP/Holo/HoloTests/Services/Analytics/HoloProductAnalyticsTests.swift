//
//  HoloProductAnalyticsTests.swift
//  HoloTests
//
//  产品埋点本地队列与事件名契约测试（2026-10-19 自建埋点方案）
//

import XCTest
import UserNotifications
@testable import Holo

final class HoloProductAnalyticsTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("holo-analytics-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        super.tearDown()
    }

    private func makeQueue(maxQueuedEvents: Int = 1000) -> HoloProductEventQueue {
        HoloProductEventQueue(
            fileURL: tempDir.appendingPathComponent("pending.json"),
            maxQueuedEvents: maxQueuedEvents
        )
    }

    private func makeEvent(
        name: String = "module_view",
        id: String = UUID().uuidString,
        sessionId: String? = "session-test-0001"
    ) -> HoloProductPendingEvent {
        HoloProductPendingEvent(
            id: id,
            name: name,
            timestampMs: 1_700_000_000_000,
            params: ["module": "finance"],
            appVersion: "1.1.3",
            buildChannel: "release",
            sessionId: sessionId
        )
    }

    // 真源 HoloBackend/src/app.js POST /v1/product/events。改任一端必须同步另一端和本文件，
    // 禁止只改字面量迁就客户端。
    func testProductEventsResponseContract() throws {
        let decoder = JSONDecoder()
        let accepted = try decoder.decode(HoloProductAnalytics.UploadResponse.self,
            from: Data(#"{"ok":true,"accepted":3}"#.utf8))
        XCTAssertEqual(accepted.accepted, 3)
        XCTAssertTrue(accepted.ok)
        let disabled = try decoder.decode(HoloProductAnalytics.UploadResponse.self,
            from: Data(#"{"ok":true,"accepted":0,"disabled":true}"#.utf8))
        XCTAssertEqual(disabled.disabled, true)
        XCTAssertThrowsError(try decoder.decode(HoloProductAnalytics.UploadResponse.self,
            from: Data(#"{"ok":true,"accepted":"3"}"#.utf8)))
    }

    func testLaunchClassificationAndOrder() throws {
        let domain = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        func launch(_ build: String) -> [String: String] {
            HoloProductAnalytics.launchFields(defaults: defaults, version: "1.2.3", build: build)
        }
        XCTAssertEqual(launch("68")["kind"], "first_observed")
        XCTAssertEqual(launch("68")["kind"], "returning")
        let upgrade = launch("69")
        XCTAssertEqual(upgrade["kind"], "version_changed")
        XCTAssertEqual(upgrade["previousBuild"], "68")
        defaults.removePersistentDomain(forName: domain)
        defaults.set(true, forKey: "holo.analytics.firstLaunchDone")
        XCTAssertEqual(launch("69")["kind"], "existing_unknown")
        let start = HoloProductAnalytics.makeEvent(.appLaunch, upgrade)
        let root = HoloProductAnalytics.makeEvent(.appLaunch, ["stage": "root_visible"])
        XCTAssertEqual(start.params?["launchId"], root.params?["launchId"])
        XCTAssertNotEqual(start.id, root.id)
        XCTAssertLessThan(try XCTUnwrap(Int(start.params?["seq"] ?? "")), try XCTUnwrap(Int(root.params?["seq"] ?? "")))
    }

    @MainActor func testOnboardingEditorTraceRetriesAndTerminalState() {
        var entries = [[String: String]]()
        let trace = OnboardingEditorTrace(door: .goal, journey: ["journey": "test"]) { entries.append($0) }
        XCTAssertEqual(trace.closeReason, "before_ready")
        trace.record(.ready)
        trace.record(.ready)
        XCTAssertEqual(trace.closeReason, "without_input")
        trace.record(.input)
        trace.record(.input)
        XCTAssertEqual(trace.closeReason, "after_input")
        trace.record(.save)
        trace.record(.failed)
        XCTAssertEqual(trace.closeReason, "after_save_attempt")
        trace.record(.save)
        trace.record(.saved)
        trace.record(.background)
        XCTAssertEqual(entries.compactMap { $0["stage"] }, ["ready", "input", "save", "failed", "save", "saved"])
        XCTAssertEqual(entries.last?["attempt"], "2")
        XCTAssertEqual(Set(entries.compactMap { $0["selection"] }).count, 1)
        XCTAssertNotEqual(trace.context["selection"], OnboardingEditorTrace(door: .goal, journey: [:]).context["selection"])
    }

    @MainActor func testNotificationNoContentAndFollowupWindow() throws {
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = TodoNotificationCategory.task
        content.title = "不应上传"
        let id = UUID().uuidString
        let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(year: 2027, month: 1, day: 1, hour: 10), repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        let fields = try XCTUnwrap(ReminderAnalytics.fields(request))
        XCTAssertEqual(fields["kind"], "task")
        XCTAssertFalse(fields.values.contains(content.title))
        XCTAssertFalse(fields.values.contains(id))
        let now = Date()
        let item = ReminderFollowup(key: "test", kind: "task", openedAt: now)
        XCTAssertFalse(item.matches(.billCreated, now: now))
        XCTAssertFalse(item.matches(.taskCompleted, now: now.addingTimeInterval(601)))
        ReminderFollowup.open(item)
        XCTAssertNotNil(ReminderFollowup.consume(.taskCompleted, now: now))
        XCTAssertNil(ReminderFollowup.consume(.taskCompleted, now: now))
    }

    func testRecoveryDedupAndLegacyBatchProtection() async {
        let queue = makeQueue()
        let event = makeEvent(name: "app_launch", id: "attempt")
        await queue.append(event)
        await queue.append(event)
        await queue.append(makeEvent(name: "bill_created", id: "bill"))
        let batch = await queue.prefix(10)
        XCTAssertEqual(batch.count, 2)
        XCTAssertEqual(HoloProductAnalytics.rejectedIDs(batch), ["attempt"])
        let id = UUID()
        XCTAssertNotEqual(HoloProductAnalytics.operationKey(id), id.uuidString)
        XCTAssertEqual(HoloProductAnalytics.operationKey(id), HoloProductAnalytics.operationKey(id))
    }

    func testAppendPersistsAcrossQueueInstances() async {
        let queue = makeQueue()
        await queue.append(makeEvent(id: "evt-1"))
        await queue.append(makeEvent(id: "evt-2"))

        // 新实例从同一文件加载 = 落盘持久化成立（杀 App 后事件不丢）
        let reloaded = makeQueue()
        let events = await reloaded.prefix(100)
        XCTAssertEqual(events.map(\.id), ["evt-1", "evt-2"])
        let count = await reloaded.count()
        XCTAssertEqual(count, 2)
    }

    func testQueueCapsDroppingOldest() async {
        let queue = makeQueue(maxQueuedEvents: 20)
        for index in 0..<25 {
            await queue.append(makeEvent(id: "evt-\(index)"))
        }
        let events = await queue.prefix(50)
        XCTAssertEqual(events.count, 20)
        // 最旧的 5 条被丢弃，保底最新的
        XCTAssertEqual(events.first?.id, "evt-5")
        XCTAssertEqual(events.last?.id, "evt-24")
    }

    func testRemoveIdsDropsOnlyUploaded() async {
        let queue = makeQueue()
        await queue.append(makeEvent(id: "keep"))
        await queue.append(makeEvent(id: "drop"))
        await queue.remove(ids: ["drop"])
        let events = await queue.prefix(10)
        XCTAssertEqual(events.map(\.id), ["keep"])
    }

    func testRemoveAllClearsPersistedFile() async {
        let queue = makeQueue()
        await queue.append(makeEvent())
        await queue.removeAll()
        let reloaded = makeQueue()
        let count = await reloaded.count()
        XCTAssertEqual(count, 0)
    }

    /// 事件名契约：iOS 枚举 rawValue 必须与后端 PRODUCT_EVENT_NAMES 白名单一一对应；
    /// 不一致时后端按未知事件名拒收整批（客户端 4xx 丢弃）。此测试是双端字典的回归闸。
    func testEventNameContractMatchesBackendWhitelist() {
        let expected: Set<String> = [
            // v1（2026-10-19）
            "app_first_launch",
            "app_session_start",
            "module_view",
            "bill_created",
            "habit_checkin",
            "task_created",
            "paywall_viewed",
            "paywall_purchase_tapped",
            // v2（2026-10-25）
            "ai_conversation_started",
            "ai_message_sent",
            "ai_deep_report_requested",
            "ai_deep_report_viewed",
            "thought_created",
            "habit_created",
            "account_created",
            "receipt_booking_started",
            "export_performed",
            // v2.1（2026-11-07）：第二周留存钩子实验漏斗
            "notification_opened",
            "weekly_review_viewed",
            // v2.2（2026-11-08）：留存漏斗第一环 + 付费转化终点
            "notification_permission",
            "paywall_purchase_completed",
            // v2.3（2026-11-09）：「一个发现」v3 漏斗六事件（随 1.1.7 包上线，后端白名单同步补登记）
            "discovery_enabled",
            "discovery_disabled",
            "discovery_review_opened",
            "discovery_today_shown",
            "discovery_today_action",
            "discovery_pending_action",
            // v2.4（2026-11-22）：管线自观测 + 会话终点 + 漏斗缺口补齐（后端白名单 657ba4482）
            "analytics_flush_failure",
            "app_session_end",
            "receipt_booking_outcome",
            "push_token_registered",
            "notification_settings_changed",
            "widget_engaged",
            // v2.5（2026-12-02）：通知询问漏斗（后端白名单同步）
            "notification_prompt",
            // v2.6（2026-12-05）：新手引导 V6 四扇门漏斗（后端白名单同步）
            "onboarding_door",
            "app_launch",
            "onboarding_editor",
            "task_completed",
            "task_reopened",
            "goal_created",
            "thought_revisited",
            "thought_edited",
            "health_detail_viewed",
            "ai_action_result",
            "notification_schedule",
            "notification_followup",
            "screenshot_capture",
            // v2.8（2026-12-15）：月度积分撞线
            "quota_exceeded",
            // v2.9（2026-12-22）：服务端全链路优化（后端 app.js 白名单同步）
            "ai_chat_interrupted",
            "receipt_first_editable",
        ]
        let actual = Set(HoloProductEventName.allCases.map(\.rawValue))
        XCTAssertEqual(actual, expected)
    }

    /// analytics_flush_failure 去重闸：同一 reason 进程内只放行一次（失败高发期防自刷屏）
    func testFlushFailureDedupReportsEachReasonOncePerProcess() {
        XCTAssertTrue(HoloProductAnalytics.shouldReportFlushFailureOnce(reason: "4xx"))
        XCTAssertFalse(HoloProductAnalytics.shouldReportFlushFailureOnce(reason: "4xx"))
        XCTAssertFalse(HoloProductAnalytics.shouldReportFlushFailureOnce(reason: "4xx"))
        // 不同 reason 互不影响，各放行一次
        XCTAssertTrue(HoloProductAnalytics.shouldReportFlushFailureOnce(reason: "network"))
        XCTAssertFalse(HoloProductAnalytics.shouldReportFlushFailureOnce(reason: "network"))
        XCTAssertTrue(HoloProductAnalytics.shouldReportFlushFailureOnce(reason: "rejected"))
    }

    /// app_session_end 时长来源：beginNew 打点会话起点，consume 取走即清空
    /// （第二次取 nil = 同一会话不重复计时长；重新 begin 再有新起点）
    func testSessionStartTimestampLifecycle() {
        let before = Date()
        HoloAnalyticsSession.beginNew()
        let startedAt = HoloAnalyticsSession.consumeStartedAt()
        XCTAssertNotNil(startedAt)
        XCTAssertGreaterThanOrEqual(startedAt!, before)
        // 已被取走：无新会话时再取为 nil
        XCTAssertNil(HoloAnalyticsSession.consumeStartedAt())
        // 新会话重新打点
        HoloAnalyticsSession.beginNew()
        XCTAssertNotNil(HoloAnalyticsSession.consumeStartedAt())
    }

    /// notification_settings_changed 的 scope 值域（与后端字典口径一致，防手写漂移）
    func testNotificationSettingScopeRawValues() {
        let expected: Set<String> = ["daily", "habit", "weeklyReview", "insight"]
        let actual = Set(HoloProductAnalytics.NotificationSettingScope.allCases.map(\.rawValue))
        XCTAssertEqual(actual, expected)
    }

    /// 习惯仓库被小组件 target 共享，新建/打卡经通知总线送达埋点服务：
    /// 通知名与 userInfo 键是跨 target 的隐式契约，固定在此防改名漂移
    func testHabitNotificationBusContract() {
        XCTAssertEqual(Notification.Name.holoHabitCheckinDidRecord.rawValue, "holo.habit.checkinDidRecord")
        XCTAssertEqual(Notification.Name.holoHabitDidCreate.rawValue, "holo.habit.didCreate")
    }

    /// 会话关联键（前后端链路打通）：beginNew 开新会话并立即可读；
    /// 事件构造时携带当前会话 ID
    func testAnalyticsSessionLifecycle() {
        XCTAssertNil(HoloAnalyticsSession.currentId)
        let first = HoloAnalyticsSession.beginNew()
        XCTAssertEqual(HoloAnalyticsSession.currentId, first)
        let second = HoloAnalyticsSession.beginNew()
        XCTAssertEqual(HoloAnalyticsSession.currentId, second)
        XCTAssertNotEqual(first, second)
    }

    /// 新手引导 V6 四扇门埋点域与上报开关契约：
    /// 线上后端已发版支持 `onboarding_door` 白名单，开关默认开启。
    func testOnboardingDoorEventContractAndUploadGuard() {
        XCTAssertTrue(HoloProductAnalytics.isOnboardingDoorUploadEnabled)
        XCTAssertEqual(
            Set(HoloProductAnalytics.OnboardingDoorStage.allCases.map(\.rawValue)),
            ["shown", "selected", "completed", "skipped", "closed"]
        )
        XCTAssertEqual(
            Set(HoloProductAnalytics.OnboardingDoorKind.allCases.map(\.rawValue)),
            ["thought", "task", "money", "habit", "goal", "none"]
        )
    }

    // MARK: - 崩溃 / 卡顿诊断上报（2026-12-10）
    //
    // 变更义务：诊断上报接口 POST /v1/product/crash-reports 改任一端（后端 app.js
    // normalizeCrashReport 与 context.json 返回体、iOS DiagnosticPayload /
    // DiagnosticUploadResponse）必须同步另一端与本节；禁止为了让测试变绿而单方面
    // 修改字面量迁就 iOS 模型。字面量真源 = HoloBackend/src/app.js。

    private func makeDiagnosticStore(name: String, maxKeptReports: Int = 20) -> HoloDiagnosticPendingStore {
        HoloDiagnosticPendingStore(
            fileURL: tempDir.appendingPathComponent(name),
            maxKeptReports: maxKeptReports
        )
    }

    private func makeDiagnosticReport(id: String) -> HoloDiagnosticReport {
        HoloDiagnosticReport(
            id: id,
            kind: .crash,
            timestampMs: 1_700_000_000_000,
            appVersion: "1.2.1",
            buildChannel: "release",
            deviceModel: "iPhone17,1",
            osVersion: "26.1.0",
            summary: ["exceptionType": "1", "signal": "11"],
            payload: "{\"exceptionType\":1}"
        )
    }

    func testDiagnosticStorePersistsDedupesAndCapsOldest() {
        let store = makeDiagnosticStore(name: "diag.json", maxKeptReports: 3)
        store.append(makeDiagnosticReport(id: "r1"))
        store.append(makeDiagnosticReport(id: "r2"))
        // 系统重复派发同一份诊断：同 id 不重复入队
        store.append(makeDiagnosticReport(id: "r2"))
        store.append(makeDiagnosticReport(id: "r3"))
        store.append(makeDiagnosticReport(id: "r4"))
        XCTAssertEqual(store.count(), 3)
        XCTAssertEqual(store.prefix(10).map(\.id), ["r2", "r3", "r4"])

        // 新实例从同一文件加载 = 杀 App 后待报诊断不丢
        let reloaded = makeDiagnosticStore(name: "diag.json", maxKeptReports: 3)
        XCTAssertEqual(reloaded.prefix(10).map(\.id), ["r2", "r3", "r4"])
        reloaded.remove(ids: ["r3"])
        XCTAssertEqual(reloaded.prefix(10).map(\.id), ["r2", "r4"])
        // 已上报的从文件里消失：再开一个实例也不会把它补报回来
        XCTAssertEqual(makeDiagnosticStore(name: "diag.json").prefix(10).map(\.id), ["r2", "r4"])
    }

    func testDiagnosticStoreRemoveLastReportClearsFile() {
        let fileURL = tempDir.appendingPathComponent("diag.json")
        let store = HoloDiagnosticPendingStore(fileURL: fileURL, maxKeptReports: 20)
        store.append(makeDiagnosticReport(id: "only"))
        store.remove(ids: ["only"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(HoloDiagnosticPendingStore(fileURL: fileURL).count(), 0)
    }

    /// 上报体字段名照抄后端 normalizeCrashReport（HoloBackend/src/app.js）：
    /// id / kind / timestampMs / appVersion / buildChannel / deviceModel / osVersion / summary / payload
    func testDiagnosticUploadRequestContract() throws {
        let request = HoloProductAnalytics.DiagnosticUploadRequest(reports: [
            .init(makeDiagnosticReport(id: "crash-1700000000000-11")),
            .init(HoloDiagnosticReport(
                id: "hang-1700000001000-4200", kind: .hang, timestampMs: 1_700_000_001_000,
                appVersion: "1.2.1", buildChannel: "release", deviceModel: "iPad17,1",
                osVersion: "26.1.0", summary: ["durationMs": "4200"], payload: nil
            )),
        ])
        let json = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(request)) as? [String: Any]
        let reports = try XCTUnwrap(json?["reports"] as? [[String: Any]])
        XCTAssertEqual(reports.count, 2)
        let crash = reports[0]
        XCTAssertEqual(crash["id"] as? String, "crash-1700000000000-11")
        XCTAssertEqual(crash["kind"] as? String, "crash")
        XCTAssertEqual(crash["timestampMs"] as? Int, 1_700_000_000_000)
        XCTAssertEqual(crash["appVersion"] as? String, "1.2.1")
        XCTAssertEqual(crash["buildChannel"] as? String, "release")
        XCTAssertEqual(crash["deviceModel"] as? String, "iPhone17,1")
        XCTAssertEqual(crash["osVersion"] as? String, "26.1.0")
        XCTAssertEqual(crash["summary"] as? [String: String], ["exceptionType": "1", "signal": "11"])
        XCTAssertEqual(crash["payload"] as? String, "{\"exceptionType\":1}")
        XCTAssertEqual(
            Set(crash.keys),
            ["id", "kind", "timestampMs", "appVersion", "buildChannel",
             "deviceModel", "osVersion", "summary", "payload"]
        )
        let hang = reports[1]
        XCTAssertEqual(hang["kind"] as? String, "hang")
        // 没有原文时整键不发（后端按缺省落空值）
        XCTAssertFalse(hang.keys.contains("payload"))
    }

    /// 响应字面量照抄后端 context.json 返回体（app.js /v1/product/crash-reports）
    func testDiagnosticUploadResponseContract() throws {
        let success = try HoloProductAnalytics.decodeDiagnosticUploadResponse(
            Data(#"{"ok":true,"accepted":2}"#.utf8))
        XCTAssertTrue(success.ok)
        XCTAssertEqual(success.accepted, 2)
        XCTAssertNil(success.disabled)

        let disabled = try HoloProductAnalytics.decodeDiagnosticUploadResponse(
            Data(#"{"ok":true,"accepted":0,"disabled":true}"#.utf8))
        XCTAssertTrue(disabled.ok)
        XCTAssertEqual(disabled.accepted, 0)
        XCTAssertEqual(disabled.disabled, true)
    }

    /// MetricKit 诊断原文形状（Apple MXDiagnostic.jsonRepresentation 的键名）：
    /// 崩溃线程 threadAttributed=true，帧由近及远、经 subFrames 嵌套。
    func testDiagnosticSummaryExtractsCrashThreadAndAppFrames() {
        let json = Data("""
        {
          "exceptionType": 1,
          "exceptionCode": "139709740948772",
          "signal": "11",
          "osVersion": "iPhone OS 26.1 (23B85)",
          "appBuild": "64",
          "terminationReason": "CRITICAL_CRASH: SIGSEGV",
          "callStackTree": {
            "callStacks": [
              { "threadAttributed": true, "stackFrames": [
                { "binaryName": "libswiftCore.dylib", "symbolName": "swift_retain", "subFrames": [
                  { "binaryName": "Holo", "symbolName": "HoloHomeView.body.getter", "sourceFile": "HoloHomeView.swift", "lineNumber": "88", "subFrames": [
                    { "binaryName": "Holo", "symbolName": "HomeView.update", "sourceFile": "HomeView.swift", "lineNumber": 40 }
                  ]}
                ]}
              ]},
              { "threadAttributed": false, "stackFrames": [
                { "binaryName": "libsystem_pthread.dylib", "symbolName": "start_wqthread" }
              ]}
            ]
          }
        }
        """.utf8)
        let summary = HoloDiagnosticSummary.make(
            json: json, executableName: "Holo", extra: ["appBuild": "64"])
        XCTAssertEqual(summary["exceptionType"], "1")
        XCTAssertEqual(summary["exceptionCode"], "139709740948772")
        XCTAssertEqual(summary["signal"], "11")
        XCTAssertEqual(summary["terminationReason"], "CRITICAL_CRASH: SIGSEGV")
        XCTAssertEqual(summary["appBuild"], "64")
        XCTAssertEqual(summary["topFrame"], "swift_retain")
        XCTAssertEqual(
            summary["appFrames"],
            "HoloHomeView.body.getter (HoloHomeView.swift:88) > HomeView.update (HomeView.swift:40)")
    }

    func testDiagnosticSummarySurvivesUnparsablePayload() {
        let summary = HoloDiagnosticSummary.make(
            json: Data("not json".utf8), executableName: "Holo", extra: ["durationMs": "4200"])
        XCTAssertEqual(summary, ["durationMs": "4200"])
    }

    /// 单份诊断不带时间属性：取原文 timestamp，缺失或解不出时退回 payload 窗口起点
    func testDiagnosticOccurredDateReadsPayloadTimestampWithWindowFallback() {
        let fallback = Date(timeIntervalSince1970: 1_700_000_000)
        let fractional = HoloDiagnosticSummary.occurredDate(
            json: Data(#"{"timestamp":"2023-11-14T22:15:34.873Z"}"#.utf8), fallback: fallback)
        XCTAssertEqual(fallback.distance(to: fractional), 134.873, accuracy: 0.01)
        let plain = HoloDiagnosticSummary.occurredDate(
            json: Data(#"{"timestamp":"2023-11-14T22:15:34Z"}"#.utf8), fallback: fallback)
        XCTAssertEqual(fallback.distance(to: plain), 134, accuracy: 0.01)
        for json in [#"{"signal":"11"}"#, #"{"timestamp":"yesterday"}"#, "not json"] {
            XCTAssertEqual(
                HoloDiagnosticSummary.occurredDate(json: Data(json.utf8), fallback: fallback), fallback)
        }
    }

    func testDiagnosticReportKindContractMatchesBackendWhitelist() {
        XCTAssertEqual(Set(HoloDiagnosticReportKind.allCases.map(\.rawValue)), ["crash", "hang"])
    }

    // MARK: - 上传节奏器（2026-12-21 后端深度排查 5.1：埋点 429）

    /// 滚动一分钟预算：默认 8 次（服务端分钟限额 10，留 2 次余量），用尽后必须等旧请求滑出窗口
    func testUploadPacerCapsRequestsPerRollingMinute() {
        var pacer = HoloAnalyticsUploadPacer()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for second in 0..<8 {
            XCTAssertTrue(pacer.tryAcquire(now: t0.addingTimeInterval(TimeInterval(second))), "第 \(second + 1) 次应放行")
        }
        XCTAssertFalse(pacer.tryAcquire(now: t0.addingTimeInterval(8)), "第 9 次超出预算")
        XCTAssertFalse(pacer.tryAcquire(now: t0.addingTimeInterval(59)), "窗口内一直不放行")
        // 第 1 次请求（t0）滑出 60 秒窗口后才有新名额
        XCTAssertTrue(pacer.tryAcquire(now: t0.addingTimeInterval(60.5)), "t0 滑出 → 1 个新名额")
        // 第 2 次请求（t0+1）也滑出 → 再得 1 个名额
        XCTAssertTrue(pacer.tryAcquire(now: t0.addingTimeInterval(61)), "t0+1 滑出 → 再 1 个名额")
        // 窗口内已满 8 个（t0+2…t0+7、60.5、61）→ 不放行
        XCTAssertFalse(pacer.tryAcquire(now: t0.addingTimeInterval(61.5)), "窗口内重新满额")
    }

    /// 模拟线上形态：积压 20 批 + 4 批诊断，同一分钟内连续两次前台化 → 修后只发 8 次，不再撞服务端 10 次限额
    func testUploadPacerSimulatesBacklogWithRepeatedForegrounding() {
        var pacer = HoloAnalyticsUploadPacer()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var sent = 0
        for _ in 0..<2 {           // 两次前台化各触发一轮冲刷
            for _ in 0..<14 {      // 每轮最多 4 诊断 + 10 事件
                if pacer.tryAcquire(now: t0.addingTimeInterval(TimeInterval(sent))) { sent += 1 }
            }
        }
        XCTAssertEqual(sent, 8, "一分钟内最多发预算内的次数")
    }

    /// 429 冷却：分钟限额冷却 60 秒；冷却期结束自动恢复
    func testUploadPacerCooldownAfterRateLimit() {
        var pacer = HoloAnalyticsUploadPacer()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(pacer.tryAcquire(now: t0))
        pacer.noteRateLimited(now: t0, dailyLimit: false)
        XCTAssertFalse(pacer.tryAcquire(now: t0.addingTimeInterval(59)), "冷却期内不再发")
        XCTAssertTrue(pacer.tryAcquire(now: t0.addingTimeInterval(61)), "冷却结束后恢复")
        XCTAssertEqual(pacer.requestTimes.count, 1, "冷却清空旧计数，恢复后从新窗口重新累计")
    }

    /// 日限额 429：冷却 15 分钟（不是一分钟一撞）
    func testUploadPacerDailyLimitCooldownIsLonger() {
        var pacer = HoloAnalyticsUploadPacer()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        pacer.noteRateLimited(now: t0, dailyLimit: true)
        XCTAssertFalse(pacer.tryAcquire(now: t0.addingTimeInterval(14 * 60)))
        XCTAssertTrue(pacer.tryAcquire(now: t0.addingTimeInterval(15 * 60 + 1)))
    }

    /// 429 识别：rateLimited / thoughtRateLimited / HTTP 429 都算；网络错误与 5xx 不算
    func testUploadRateLimitDetection() {
        XCTAssertTrue(HoloProductAnalytics.isUploadRateLimit(.rateLimited(nil)))
        XCTAssertTrue(HoloProductAnalytics.isUploadRateLimit(.thoughtRateLimited(code: "RATE_LIMITED", reason: nil, scope: nil, resetAt: nil, message: nil)))
        XCTAssertTrue(HoloProductAnalytics.isUploadRateLimit(.httpError(statusCode: 429, message: "x")))
        XCTAssertTrue(HoloProductAnalytics.isUploadRateLimit(.backendError(statusCode: 429, code: "DAILY_RATE_LIMITED", message: "x", requestId: nil)))
        XCTAssertFalse(HoloProductAnalytics.isUploadRateLimit(.networkUnavailable))
        XCTAssertFalse(HoloProductAnalytics.isUploadRateLimit(.backendError(statusCode: 503, code: "MODEL_UNAVAILABLE", message: "x", requestId: nil)))
        XCTAssertFalse(HoloProductAnalytics.isUploadRateLimit(.httpError(statusCode: 400, message: "x")))
    }
}
