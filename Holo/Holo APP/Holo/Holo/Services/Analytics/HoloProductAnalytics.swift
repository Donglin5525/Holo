//
//  HoloProductAnalytics.swift
//  Holo
//
//  产品埋点（2026-10-19 自建方案，2026-11-22 字典 v2.4）：匿名使用事件本地队列 + 批量上报。
//  事件域 = 会话/模块曝光/记账/打卡/建任务/付费墙漏斗（v1）+ AI 交互/想法·习惯·账户创建/
//  识图记账漏斗/数据导出（v2）+ 通知打开/周回顾查看（v2.1，第二周留存钩子实验漏斗）+
//  推送权限状态/购买结果（v2.2，留存漏斗第一环与付费转化终点），
//  字典与后端 PRODUCT_EVENT_NAMES 白名单一一对应
//  （docs/_common/plans/2026-10-19-产品埋点自建方案/README.md）。
//  隐私契约：不收任何用户内容（金额/标题/备注/习惯名/消息正文一律不进事件），仅枚举参数。
//  管线复刻 HoloAgentTelemetryUploader：冷启动/前台化/进后台批量上报，服务端按
//  事件 UUID INSERT OR IGNORE 幂等；4xx 丢弃批次（未来新事件名被旧后端白名单拒收
//  时防毒丸无限重试），其余失败保留待重试。队列上限 1000 条（超限丢最旧）。
//

import Foundation
import os.log
import UserNotifications

/// 埋点事件名（与后端 PRODUCT_EVENT_NAMES 一一对应；新增事件先发后端白名单再发 iOS）
enum HoloProductEventName: String, CaseIterable {
    // v1（2026-10-19）
    case appFirstLaunch = "app_first_launch"
    case appSessionStart = "app_session_start"
    case moduleView = "module_view"
    case billCreated = "bill_created"
    case habitCheckin = "habit_checkin"
    case taskCreated = "task_created"
    case paywallViewed = "paywall_viewed"
    case paywallPurchaseTapped = "paywall_purchase_tapped"
    // v2（2026-10-25）：AI 交互（AI 是默认首页 tab 不走 module_view 闸口，服务端
    // ai_call_logs 只记技术调用不记用户入口/查看行为）+ 记录动作补齐 + 漏斗/数据安全
    /// 一次分析会话内首条发出的 AI 消息（会话=每次前台激活；与 app_session_start 相除=AI 渗透率）
    case aiConversationStarted = "ai_conversation_started"
    /// 每条发出的 AI 消息；kind=text/image/report_followup
    case aiMessageSent = "ai_message_sent"
    /// 发起一次深度洞察（消耗 Plus 额度）；scenario=AnalysisScenario rawValue
    case aiDeepReportRequested = "ai_deep_report_requested"
    /// 打开一份深度洞察报告详情（生成≠查看）
    case aiDeepReportViewed = "ai_deep_report_viewed"
    /// 想法创建；source=editor（编辑器）/ai（对话建笔记、记心情）。种子与导入不计
    case thoughtCreated = "thought_created"
    /// 新建习惯；type=checkIn/numeric（经 HabitRepository 通知总线，同打卡事件）
    case habitCreated = "habit_created"
    /// 新建财务账户；type=AccountType rawValue
    case accountCreated = "account_created"
    /// 发起识图记账；entry=ReceiptBookingSource rawValue（chat/shortcut*/shareSheet/lockedCamera）
    case receiptBookingStarted = "receipt_booking_started"
    /// 完成一次数据导出；format=csv/json
    case exportPerformed = "export_performed"
    // v2.1（2026-11-07）：第二周留存钩子实验漏斗（推送点开 + 周回顾查看）
    /// 点开一条推送通知进入 App；source=推送来源标识（payload source 或通知
    /// category，取不到 system），target=深链落地面（无路由 none）
    case notificationOpened = "notification_opened"
    /// 查看周回顾内容；weekStart=周一日期 yyyy-MM-dd
    case weeklyReviewViewed = "weekly_review_viewed"

    // 「一个发现」v3（2026-11-08 发版批）：开关/曝光/三键动作
    case discoveryEnabled = "discovery_enabled"
    case discoveryDisabled = "discovery_disabled"
    case discoveryReviewOpened = "discovery_review_opened"
    case discoveryTodayShown = "discovery_today_shown"
    case discoveryTodayAction = "discovery_today_action"
    case discoveryPendingAction = "discovery_pending_action"
    // v2.2（2026-11-08）：留存漏斗第一环 + 付费转化终点
    /// 推送权限状态快照；status=granted/provisional/denied/notDetermined。
    /// 冷启动与授权弹窗返回各查一次，本地按「状态变化才上报」去重（每设备仅几条）
    case notificationPermission = "notification_permission"
    /// 购买流程终点（paywall_purchase_tapped 的下游）；result=purchased/cancelled/pending/failed。
    /// Xcode 沙盒交易不记（与播种模式同理，测试流量不污染漏斗）
    case paywallPurchaseCompleted = "paywall_purchase_completed"
    // v2.4（2026-11-22）：管线自观测 + 会话终点 + 漏斗缺口补齐（留存管道健康度用）
    /// 埋点上报自身失败的自观测；reason=4xx(拒收丢弃)/network(网络与5xx)/rejected(ok=false)，
    /// dropped=本批丢弃条数，queue=剩余队列长度。同一 reason 进程内只报一次（防失败自身刷屏）
    case analyticsFlushFailure = "analytics_flush_failure"
    /// 前台会话终点（与 app_session_start 对称，进后台时补记）；duration=会话秒数整数。
    /// 进程被系统直接杀死收不到此事件，属已知口径局限
    case appSessionEnd = "app_session_end"
    /// 识图记账漏斗的放弃与失败终点（成功侧由 bill_created source=receipt 承接）；
    /// step=capture/extract/review，result=cancelled/failed
    case receiptBookingOutcome = "receipt_booking_outcome"
    /// 推送令牌上报结果；result=success/failed（failed 带 reason 简短错误描述）
    case pushTokenRegistered = "push_token_registered"
    /// 通知设置行开关拨动；scope=daily/habit/weeklyReview/insight，enabled=true/false
    case notificationSettingsChanged = "notification_settings_changed"
    /// 聊天流被中断（2026-12-22 P2-08）；reason=user_stop/superseded/client_timeout/quota/network/server/
    /// cancelled_unknown，received=中断前是否已收到内容。只含受控枚举，不含对话内容
    case aiChatInterrupted = "ai_chat_interrupted"
    /// 截图识别结果首次可编辑的耗时（2026-12-22 P2-09）；elapsed_ms=从发起识别到结果可编辑的毫秒数，
    /// images=图片张数，mode=fast/full。只含耗时与计数，不含图片或文字
    case receiptFirstEditable = "receipt_first_editable"
    /// 小组件点击进入 App；widget=组件族标识（todo/goal/habit/…），action=tap
    case widgetEngaged = "widget_engaged"
    // v2.5（2026-12-02）：通知询问漏斗
    /// 通知询问各阶段；stage=primer_shown/primer_accepted/primer_declined/primer_dismissed/
    /// system_shown/system_granted/system_denied，source=询问入口（NotificationPromptSource）
    case notificationPrompt = "notification_prompt"
    // v2.6（2026-12-05）：新手引导 V6 四扇门漏斗
    /// 引导阶段与门选择；stage=shown/selected/completed/skipped/closed，
    /// door=thought/task/money/habit/none
    case onboardingDoor = "onboarding_door"
    // v2.7：留存分析，旧事件及其计数语义保持不变
    case appLaunch = "app_launch"
    case onboardingEditor = "onboarding_editor"
    case taskCompleted = "task_completed"
    case taskReopened = "task_reopened"
    case goalCreated = "goal_created"
    case thoughtRevisited = "thought_revisited"
    case thoughtEdited = "thought_edited"
    case healthDetailViewed = "health_detail_viewed"
    case aiActionResult = "ai_action_result"
    case notificationSchedule = "notification_schedule"
    case notificationFollowup = "notification_followup"
    case screenshotCapture = "screenshot_capture"
    // v2.8（2026-12-15）：月度积分撞线
    /// 后端因额度用尽拒绝了一次 AI 请求；quotaType=额度类型（credits/vision/asr…），
    /// tier=free/plus，period=额度周期，used/limit/remaining=后端下发的用量，
    /// upgradeAvailable=是否可升级。识图入口同时会有一条 receipt_booking_outcome
    /// reason=failure.quotaExceeded；之后看付费墙/购买走 paywall_viewed/paywall_purchase_completed
    case quotaExceeded = "quota_exceeded"
}

/// 待上报事件（字段与后端 normalizeProductEvent 一一对应）
struct HoloProductPendingEvent: Codable {
    let id: String
    let name: String
    let timestampMs: Int64
    let params: [String: String]?
    let appVersion: String
    let buildChannel: String
    let sessionId: String?
}

/// 当前分析会话 ID：一次前台激活一个 UUID，随所有后端请求头（x-holo-session-id）
/// 与埋点事件上送——服务端 product_events / ai_call_logs / request_logs 统一记录
/// session_id，把前端行为与 AI 调用串成完整用户链路（2026-10-19 东林拍板
/// 「前后端要对得上、用户 ID 一致」）。设备身份沿用 X-Holo-Device-Id 同一体系。
/// 后台任务唤醒的进程没有前台会话 → nil → 不带头 → 服务端空值恰好标记非前台行为。
nonisolated enum HoloAnalyticsSession {
    private static let lock = OSAllocatedUnfairLock(initialState: (id: String?.none, startedAt: Date?.none))

    /// 当前会话 ID；nil = 尚无前台会话（冷启动早期/纯后台唤醒）
    static var currentId: String? {
        lock.withLock { $0.id }
    }

    /// 开启新会话并返回其 ID（每次 session_start 时调用）；同时记会话起点供 session_end 计时长
    static func beginNew() -> String {
        let id = UUID().uuidString
        lock.withLock {
            $0.id = id
            $0.startedAt = Date()
        }
        return id
    }

    /// 取走当前会话起点（进后台补记 session_end 时调用一次）；无前台会话返回 nil
    static func consumeStartedAt() -> Date? {
        lock.withLock { state in
            defer { state.startedAt = nil }
            return state.startedAt
        }
    }
}

/// 本地待上报队列：Application Support 下 JSON 文件持久化，追加即落盘。
/// 服务端总开关关停期间事件照常入队（上限 1000 兜底），开关恢复后自然续传。
nonisolated actor HoloProductEventQueue {
    private(set) var events: [HoloProductPendingEvent] = []
    private var loaded = false
    private let fileURL: URL
    private let maxQueuedEvents: Int

    init(fileURL: URL = HoloProductEventQueue.defaultFileURL, maxQueuedEvents: Int = 1000) {
        self.fileURL = fileURL
        self.maxQueuedEvents = maxQueuedEvents
    }

    /// 测试注入用独立存储位；正式路径固定在 Application Support/Analytics。
    static var defaultFileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Analytics", isDirectory: true)
        return dir.appendingPathComponent("product-events-pending.json")
    }

    func append(_ event: HoloProductPendingEvent) {
        loadIfNeeded()
        guard !events.contains(where: { $0.id == event.id }) else { return }
        events.append(event)
        if events.count > maxQueuedEvents {
            events.removeFirst(events.count - maxQueuedEvents)
        }
        save()
    }

    func prefix(_ maxLength: Int) -> [HoloProductPendingEvent] {
        loadIfNeeded()
        return Array(events.prefix(maxLength))
    }

    func remove(ids: Set<String>) {
        loadIfNeeded()
        events.removeAll { ids.contains($0.id) }
        save()
    }

    func removeAll() {
        loadIfNeeded()
        events.removeAll()
        save()
    }

    func count() -> Int {
        loadIfNeeded()
        return events.count
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL) else { return }
        events = (try? JSONDecoder().decode([HoloProductPendingEvent].self, from: data)) ?? []
    }

    private func save() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(events) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

// MARK: - 诊断报告（崩溃 / 卡顿）待上报队列（2026-12-10 闪退上报）
//
// MetricKit 在崩溃后的下次启动才把诊断交回来（HoloHangDiagnosticCollector 接收），
// 交回即入此队列并立刻尝试上报；失败留在队列，随产品埋点的每次冲刷重试。
// 报告 id 由采集器按「类型 + 发生时刻 + 异常码」确定性生成：系统重复派发同一份
// 诊断时本地去重，服务端 INSERT OR IGNORE 再去重一次。
// 隐私契约同产品埋点：只有异常类型、信号、调用栈、机型与系统版本等技术元数据，
// 不含任何用户内容。

enum HoloDiagnosticReportKind: String, Codable, CaseIterable {
    case crash
    case hang
}

struct HoloDiagnosticReport: Codable, Equatable {
    let id: String
    let kind: HoloDiagnosticReportKind
    let timestampMs: Int64
    let appVersion: String
    let buildChannel: String
    let deviceModel: String
    let osVersion: String
    let summary: [String: String]
    let payload: String?
}

/// 从 MetricKit 诊断原文抽出的短摘要：不解析整份调用栈也能在服务端按
/// 「异常类型 / 信号 / 出事的 App 调用帧」聚合。原文照常整份上送，摘要只为查询方便。
enum HoloDiagnosticSummary {
    static func make(
        json: Data,
        executableName: String?,
        extra: [String: String] = [:]
    ) -> [String: String] {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            return extra
        }
        var summary: [String: String] = extra
        for key in ["exceptionType", "signal", "exceptionCode", "terminationReason"] {
            if let value = text(object[key]) { summary[key] = String(value.prefix(400)) }
        }
        let tree = object["callStackTree"] as? [String: Any]
        let stacks = tree?["callStacks"] as? [[String: Any]] ?? []
        let attributed = stacks.first { ($0["threadAttributed"] as? Bool) == true } ?? stacks.first
        let frames = attributed.map(flattenFrames) ?? []

        if let top = frames.first {
            summary["topFrame"] = clip(describe(top))
        }
        // 出事的 App 调用帧链（由近及远最多 5 帧）：系统帧不带源文件，按可执行文件名认 App 自己的帧
        let appFrames = frames.filter { frame in
            if let executableName {
                return (frame["binaryName"] as? String) == executableName
            }
            return (frame["sourceFile"] as? String)?.isEmpty == false
        }
        if !appFrames.isEmpty {
            summary["appFrames"] = clip(appFrames.prefix(5).map(describe).joined(separator: " > "))
        }
        return summary
    }

    /// 发生时刻：MetricKit 单份诊断不带时间属性，取原文 timestamp（ISO 8601），
    /// 缺失时退回 payload 的 24 小时窗口起点。
    static func occurredDate(json: Data, fallback: Date) -> Date {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let text = object["timestamp"] as? String else { return fallback }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
            ?? ISO8601DateFormatter().date(from: text)
            ?? fallback
    }

    /// 调用树按「本帧 → 子帧」深度优先展开成由近及远的线性序列
    private static func flattenFrames(_ stack: [String: Any]) -> [[String: Any]] {
        var frames: [[String: Any]] = []
        var current = stack["stackFrames"] as? [[String: Any]]
        while let level = current, !level.isEmpty {
            frames.append(contentsOf: level)
            current = level.last?["subFrames"] as? [[String: Any]]
        }
        return frames
    }

    private static func describe(_ frame: [String: Any]) -> String {
        let file = (frame["sourceFile"] as? String) ?? ""
        let line = text(frame["lineNumber"]).map { ":\($0)" } ?? ""
        let location = file.isEmpty ? "" : " (\(file)\(line))"
        return ((frame["symbolName"] as? String) ?? (frame["binaryName"] as? String) ?? "?") + location
    }

    /// MetricKit 原文里数值字段有时是数字有时是字符串，统一取成文本
    private static func text(_ value: Any?) -> String? {
        if let string = value as? String {
            return string.isEmpty ? nil : string
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    private static func clip(_ value: String) -> String {
        String(value.prefix(1200))
    }
}

/// 待上报诊断队列：Application Support/Analytics 下 JSON 文件持久化，追加即落盘。
/// 上限 20 份（超限丢最旧）：单份原文可达数百 KB，不设上限会让启动期补报变重。
nonisolated final class HoloDiagnosticPendingStore {
    private struct State {
        var reports: [HoloDiagnosticReport] = []
        var loaded = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let fileURL: URL
    private let maxKeptReports: Int

    init(fileURL: URL = HoloDiagnosticPendingStore.defaultFileURL, maxKeptReports: Int = 20) {
        self.fileURL = fileURL
        self.maxKeptReports = maxKeptReports
    }

    /// 测试注入用独立存储位；正式路径固定在 Application Support/Analytics。
    static var defaultFileURL: URL {
        HoloProductEventQueue.defaultFileURL.deletingLastPathComponent()
            .appendingPathComponent("diagnostic-reports-pending.json")
    }

    /// 追加一份报告；同 id 已在队列则忽略（系统重复派发同一份诊断）
    func append(_ report: HoloDiagnosticReport) {
        state.withLock { state in
            loadIfNeeded(&state)
            guard !state.reports.contains(where: { $0.id == report.id }) else { return }
            state.reports.append(report)
            if state.reports.count > maxKeptReports {
                state.reports.removeFirst(state.reports.count - maxKeptReports)
            }
            save(state)
        }
    }

    func prefix(_ maxLength: Int) -> [HoloDiagnosticReport] {
        state.withLock { state in
            loadIfNeeded(&state)
            return Array(state.reports.prefix(maxLength))
        }
    }

    func remove(ids: Set<String>) {
        state.withLock { state in
            loadIfNeeded(&state)
            state.reports.removeAll { ids.contains($0.id) }
            save(state)
        }
    }

    func count() -> Int {
        state.withLock { state in
            loadIfNeeded(&state)
            return state.reports.count
        }
    }

    private func loadIfNeeded(_ state: inout State) {
        guard !state.loaded else { return }
        state.loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let reports = try? JSONDecoder().decode([HoloDiagnosticReport].self, from: data) else { return }
        state.reports = reports
    }

    private func save(_ state: State) {
        guard !state.reports.isEmpty else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(state.reports).write(to: fileURL, options: .atomic)
        } catch {
            // 与产品事件队列同口径：落盘失败只影响这一份诊断的补报，不影响运行
        }
    }
}

nonisolated final class HoloProductAnalytics {
    static let shared = HoloProductAnalytics()

    /// 崩溃 / 卡顿诊断待上报队列
    static let diagnosticStore = HoloDiagnosticPendingStore()

    private let logger = Logger(subsystem: "com.holo.app", category: "ProductAnalytics")
    private let baseURL: String
    private let apiClient: APIClient
    private let deviceIdProvider: () -> String
    private let queue: HoloProductEventQueue
    private let maxBatchSize = 100
    /// 单次 flush 最多 10 批：极端积压（换机/长期关开关后恢复）不阻塞前台化链路
    private let maxBatchesPerFlush = 10
    /// 上传节奏器（2026-12-21 后端深度排查 5.1）：服务端对埋点与崩溃诊断共用
    /// 「每设备每分钟 10 次、每天 500 次」的额度；冷启动 / 前后台切换 / 每 5 分钟循环各自触发
    /// 整轮冲刷（单轮最多 14 次请求），有积压时同一分钟内很容易超过 10 次被 429。
    /// 这里在客户端做滚动一分钟的请求预算（默认 8 次，留 2 次余量），诊断排在事件之前；
    /// 收到 429 后整轮停止并进入冷却，而不是每次前台化都再撞一次。队列照旧保留，不丢数据。
    private let uploadPacer = OSAllocatedUnfairLock(initialState: HoloAnalyticsUploadPacer())
    private let firstLaunchDefaultsKey = "holo.analytics.firstLaunchDone"

    init(
        baseURL: String = HoloBackendEnvironment.baseURL,
        apiClient: APIClient = .shared,
        deviceIdProvider: @escaping () -> String = { HoloBackendDeviceIdentity.shared.deviceId },
        queue: HoloProductEventQueue = HoloProductEventQueue()
    ) {
        self.baseURL = baseURL
        self.apiClient = apiClient
        self.deviceIdProvider = deviceIdProvider
        self.queue = queue
        NotificationCenter.default.addObserver(forName: .holoGoalCreated, object: nil, queue: nil) { [queue] note in
            let manual = note.userInfo?["manual"] as? Bool == true
            Self.enqueueEvent(.goalCreated, ["source": manual ? "manual" : "assisted"], into: queue)
        }
        // 习惯打卡/新建事件总线：HabitRepository 被主 App 与小组件两 target 共享编译，
        // 仓库层只能发通知不能直接引用本类（见 HabitRepository 通知定义处注释）
        NotificationCenter.default.addObserver(
            forName: .holoHabitCheckinDidRecord,
            object: nil,
            queue: nil
        ) { [queue] notification in
            let kind = (notification.userInfo?["kind"] as? String) ?? "check"
            let source = (notification.userInfo?["source"] as? String) ?? "manual"
            Self.enqueueEvent(.habitCheckin, ["kind": kind, "source": source], into: queue)
        }
        NotificationCenter.default.addObserver(
            forName: .holoHabitDidCreate,
            object: nil,
            queue: nil
        ) { [queue] notification in
            let type = (notification.userInfo?["type"] as? String) ?? "checkIn"
            Self.enqueueEvent(.habitCreated, ["type": type], into: queue)
        }
    }

    /// 收集闸：XCTest 宿主与截图/模拟器验收播种模式下不产生事件（避免假数据污染）
    static var isCollecting: Bool {
        guard !TestHostEnvironment.isHostedByXCTest else { return false }
        #if DEBUG
        // 播种模式的启动开关都是 MainActor 隔离的启动参数读取，仅主线程时检查
        if Thread.isMainThread, MainActor.assumeIsolated({ Self.debugSeedModesActive }) {
            return false
        }
        #endif
        return true
    }

    #if DEBUG
    @MainActor
    private static var debugSeedModesActive: Bool {
        HoloAppStoreScreenshotSeeder.isRequested
            || HoloMemorySimulatorValidationEnvironment.current != nil
    }
    #endif

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static var buildChannel: String {
        #if DEBUG
        "debug"
        #elseif targetEnvironment(simulator)
        // 模拟器即使跑 Release 配置（无 DEBUG 标记）也强制 debug 渠道：
        // 开发测试数据绝不冒充正式渠道污染生产留存分析（11-06 build36、11-13 两次实踩后的根治）
        "debug"
        #else
        "release"
        #endif
    }

    /// 记录一条事件；fire-and-forget，任何失败静默——埋点绝不影响调用方主流程。
    func track(_ name: HoloProductEventName, _ params: [String: String] = [:]) {
        Self.enqueueEvent(name, params, into: queue)
    }

    private static func enqueueEvent(
        _ name: HoloProductEventName,
        _ params: [String: String],
        into queue: HoloProductEventQueue
    ) {
        guard Self.isCollecting else { return }
        let event = makeEvent(name, params)
        let followup = ReminderFollowup.consume(name).map {
            makeEvent(.notificationFollowup, ["reminder": $0.key, "kind": $0.kind, "event": name.rawValue])
        }
        Task {
            await queue.append(event)
            if let followup { await queue.append(followup) }
        }
    }

    static func makeEvent(_ name: HoloProductEventName, _ params: [String: String]) -> HoloProductPendingEvent {
        var fields = params
        fields["launchId"] = launchID
        fields["seq"] = String(sequence.withLock { $0 += 1; return $0 })
        return HoloProductPendingEvent(
            id: UUID().uuidString,
            name: name.rawValue,
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
            params: fields,
            appVersion: Self.appVersion,
            buildChannel: Self.buildChannel,
            sessionId: HoloAnalyticsSession.currentId
        )
    }

    static let launchID = UUID().uuidString
    private static let sequence = OSAllocatedUnfairLock(initialState: 0)
    @MainActor private var didStartLaunch = false
    @MainActor private var didShowRoot = false

    // 先留轻量启动凭据。若在队列写盘前异常退出，下次按原编号、原时间补报。
    @MainActor func trackLaunchAttempt(background: Bool) {
        guard Self.isCollecting, !didStartLaunch else { return }
        didStartLaunch = true
        let defaults = UserDefaults.standard
        let key = "holo.analytics.launch.pending"
        let prior = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(HoloProductPendingEvent.self, from: $0) }
        var fields = Self.launchFields(defaults: defaults, version: Self.appVersion, build: Self.buildNumber)
        fields["state"] = background ? "background" : "foreground_candidate"
        let attempt = Self.makeEvent(.appLaunch, fields)
        defaults.set(try? JSONEncoder().encode(attempt), forKey: key)
        Task {
            if let prior { await queue.append(prior) }
            await queue.append(attempt)
            defaults.removeObject(forKey: key)
            await uploadIfNeeded()
        }
    }

    @MainActor func trackRootVisible() {
        guard didStartLaunch, !didShowRoot else { return }
        didShowRoot = true
        track(.appLaunch, ["stage": "root_visible"])
    }

    /// 首次启动事件（进程内每次冷启动检查一次 UserDefaults once 标记）
    func trackFirstLaunchIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: firstLaunchDefaultsKey) else { return }
        UserDefaults.standard.set(true, forKey: firstLaunchDefaultsKey)
        track(.appFirstLaunch)
    }

    /// 会话事件；冷启动首激活记 cold，之后每次从后台回前台记 foreground。
    /// 每次会话同时开启新的分析会话 ID（前后端链路关联键，见 HoloAnalyticsSession）。
    func trackSessionStart(cold: Bool) {
        _ = HoloAnalyticsSession.beginNew()
        track(.appSessionStart, ["trigger": cold ? "cold" : "foreground",
                                 "osVersion": Self.diagnosticOSVersion, "build": Self.buildNumber,
                                 "model": Self.diagnosticDeviceModel])
    }

    /// 会话终点（v2.4）：scenePhase 进后台时补记本次前台会话时长，与 trackSessionStart 对称。
    /// 口径局限：进程被系统直接杀死（后台回收/用户强杀）收不到 .background，
    /// 这类会话没有 end 事件，服务端按 session_id 缺失即视为未正常收尾。
    func trackSessionEndIfNeeded() {
        guard let startedAt = HoloAnalyticsSession.consumeStartedAt() else { return }
        let duration = max(0, Int(Date().timeIntervalSince(startedAt)))
        track(.appSessionEnd, ["duration": String(duration)])
        ReminderFollowup.open(nil)
    }

    // MARK: - 通知设置行开关（v2.4）

    /// 通知设置行开关的 scope 值（挂点：NotificationSettingsView 四组行开关；
    /// 枚举固定拼写防手写字面量漂移出后端字典口径）
    enum NotificationSettingScope: String, CaseIterable {
        case daily
        case habit
        case weeklyReview
        case insight
    }

    /// 用户拨动通知设置行开关；enabled 取拨动后的新值
    func trackNotificationSettingsChanged(scope: NotificationSettingScope, enabled: Bool) {
        track(.notificationSettingsChanged, ["scope": scope.rawValue, "enabled": enabled ? "true" : "false"])
    }

    /// 通知询问漏斗：每个询问入口的说明页与系统弹窗结果都经此上报（统一出口见
    /// NotificationPermissionCoordinator），按 source 拆分才看得出哪个入口真在转化
    func trackNotificationPrompt(stage: NotificationPromptStage, source: NotificationPromptSource) {
        track(.notificationPrompt, ["stage": stage.rawValue, "source": source.rawValue])
    }

    // MARK: - 新手引导 V6 四扇门漏斗（v2.6）

    /// 线上后端已于 d207e6c1 发版包含 `onboarding_door` 白名单，已开启上报；
    /// 若需紧急停用可改回 `false`。
    static var isOnboardingDoorUploadEnabled = true

    enum OnboardingDoorStage: String, CaseIterable {
        case shown
        case selected
        case completed
        case skipped
        case closed
    }

    enum OnboardingDoorKind: String, CaseIterable {
        case thought
        case task
        case money
        case habit
        case goal
        case none
    }

    /// 记录新手引导四扇门漏斗事件；受 `isOnboardingDoorUploadEnabled` 总开关保护。
    func trackOnboardingDoor(stage: OnboardingDoorStage, door: OnboardingDoorKind, context: [String: String] = [:]) {
        guard Self.isOnboardingDoorUploadEnabled else { return }
        track(.onboardingDoor, ["stage": stage.rawValue, "door": door.rawValue].merging(context) { old, _ in old })
    }

    // MARK: - 推送权限状态快照（v2.2）

    private let lastPermissionStatusKey = "holo.analytics.lastPermissionStatus"
    private let statusMapping: [UNAuthorizationStatus: String] = [
        .authorized: "granted",
        .provisional: "provisional",
        .denied: "denied",
        .notDetermined: "notDetermined",
    ]

    /// 查一次系统通知权限并按「状态变化才上报」去重记录 notification_permission。
    /// 挂点：冷启动 task（覆盖老用户现状与从系统设置改权限的回流）+
    /// 授权弹窗返回处（即时捕捉授权瞬间）；两处共用本闸，每设备全生命周期仅几条。
    func trackNotificationPermissionSnapshot() async {
        guard Self.isCollecting else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let status = statusMapping[settings.authorizationStatus] ?? "notDetermined"
        let last = UserDefaults.standard.string(forKey: lastPermissionStatusKey)
        guard last != status else { return }
        UserDefaults.standard.set(status, forKey: lastPermissionStatusKey)
        track(.notificationPermission, ["status": status])
    }

    // MARK: - 前台定时上报（收口时间差根治，2026-11-08）

    /// 前台会话期间每 5 分钟增量上报一次：此前只在冷启动/回前台/进后台冲刷，
    /// 晚间持续使用的用户当天事件要到进后台才到达服务端，21 点产出的留存报告
    /// 看到的是缺了当晚数据的假象（DAU 低报/D 悬崖夸大）。scenePhase 驱动启停。
    @MainActor private var foregroundFlushTask: Task<Void, Never>?
    private let foregroundFlushInterval: TimeInterval = 300

    @MainActor func beginForegroundFlushLoop() {
        endForegroundFlushLoop()
        let interval = foregroundFlushInterval
        foregroundFlushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await self?.uploadIfNeeded()
            }
        }
    }

    @MainActor func endForegroundFlushLoop() {
        foregroundFlushTask?.cancel()
        foregroundFlushTask = nil
    }

    /// 取一次上传名额：滚动一分钟预算用尽或处于 429 冷却期 → false（本轮到此为止，数据保留）
    private func acquireUploadSlot() -> Bool {
        uploadPacer.withLock { $0.tryAcquire(now: Date()) }
    }

    /// 收到 429：进入冷却。日限额（DAILY_RATE_LIMITED）冷却更久，分钟限额一分钟后再续。
    private func noteUploadRateLimited(_ error: APIError) {
        let daily: Bool
        if case .backendError(_, let code, _, _) = error, code == "DAILY_RATE_LIMITED" { daily = true } else { daily = false }
        uploadPacer.withLock { $0.noteRateLimited(now: Date(), dailyLimit: daily) }
    }

    /// 是否为「被服务端限流」（rateLimited / HTTP 429）。静态纯函数，便于单测直接断言。
    static func isUploadRateLimit(_ error: APIError) -> Bool {
        switch error {
        case .rateLimited, .thoughtRateLimited: return true
        case .httpError(let statusCode, _), .backendError(let statusCode, _, _, _): return statusCode == 429
        default: return false
        }
    }

    /// 增量上报（冷启动/前台化/进后台调用）；无新事件/失败均静默，下次再试。
    func uploadIfNeeded() async {
        guard Self.isCollecting else { return }
        // 诊断报告先于事件补报：上一次崩溃的报告是这批数据里最要紧的一份
        await uploadPendingDiagnosticsIfNeeded()
        guard Self.isCollecting else { return }
        for _ in 0..<maxBatchesPerFlush {
            guard acquireUploadSlot() else { return }
            let batch = await queue.prefix(maxBatchSize)
            guard !batch.isEmpty else { return }

            let request = APIRequest(
                baseURL: baseURL,
                path: "/v1/product/events",
                method: .post,
                headers: ["X-Holo-Device-Id": deviceIdProvider()],
                body: UploadRequest(events: batch.map(Payload.init))
            )
            do {
                let response: UploadResponse = try await apiClient.send(request)
                guard response.ok else {
                    logger.error("埋点上报被拒绝，保留待重试")
                    await trackFlushFailureOnce(reason: "rejected", dropped: 0)
                    return
                }
                await queue.remove(ids: Set(batch.map(\.id)))
                logger.info("埋点上报成功 accepted=\(response.accepted ?? 0, privacy: .public)")
            } catch let error as APIError {
                // 4xx（旧后端白名单拒收新事件名等）= 本批永久失败：丢弃防毒丸重试；
                // 401/429/网络/5xx 保留，下次前台化续传
                if Self.isPermanentClientError(error) {
                    let dropped = Self.rejectedIDs(batch)
                    await queue.remove(ids: dropped)
                    logger.error("埋点上报被 4xx 拒绝，丢弃 \(dropped.count) 条")
                    await trackFlushFailureOnce(reason: "4xx", dropped: dropped.count)
                    if dropped.count < batch.count { continue }
                } else {
                    if Self.isUploadRateLimit(error) {
                        noteUploadRateLimited(error)
                        logger.info("埋点上报被限流，进入冷却后重试")
                    } else {
                        logger.error("埋点上报失败（下次前台化重试）：\(String(describing: error), privacy: .public)")
                    }
                    await trackFlushFailureOnce(reason: Self.isUploadRateLimit(error) ? "rate_limited" : "network", dropped: 0)
                }
                return
            } catch {
                logger.error("埋点上报失败（下次前台化重试）：\(String(describing: error), privacy: .public)")
                await trackFlushFailureOnce(reason: "network", dropped: 0)
                return
            }
            if batch.count < maxBatchSize { return }
        }
    }

    // MARK: - 上报失败自观测（v2.4）

    /// 同一 reason 进程内只报一次：失败高发期（后端故障/断网）每次前台化都会失败，
    /// 不去重会让失败事件自己刷屏占队列。锁保护静态，同 HoloAnalyticsSession 的做法。
    private static let reportedFlushFailureReasons = OSAllocatedUnfairLock(initialState: Set<String>())

    /// reason 首次出现返回 true（可见性为单测闸口：去重语义直接断言这里）
    static func shouldReportFlushFailureOnce(reason: String) -> Bool {
        Self.reportedFlushFailureReasons.withLock { $0.insert(reason).inserted }
    }

    /// flush 失败自观测入队；dropped=本批丢弃条数（保留重试的批次为 0），
    /// queue=剩余队列长度（服务端归一时截断至 128 字符，值本身是短数字串）
    private func trackFlushFailureOnce(reason: String, dropped: Int) async {
        guard Self.shouldReportFlushFailureOnce(reason: reason) else { return }
        track(.analyticsFlushFailure, [
            "reason": reason,
            "dropped": String(dropped),
            "queue": String(await queue.count()),
        ])
    }

    // 灰度期间旧网关会整批拒绝未识别的名称。仅剔除新字典部分，保留旧漏斗重试。
    static func rejectedIDs(_ batch: [HoloProductPendingEvent]) -> Set<String> {
        let added: Set<String> = [
            HoloProductEventName.appLaunch.rawValue,
            HoloProductEventName.onboardingEditor.rawValue,
            HoloProductEventName.taskCompleted.rawValue,
            HoloProductEventName.taskReopened.rawValue,
            HoloProductEventName.goalCreated.rawValue,
            HoloProductEventName.thoughtRevisited.rawValue,
            HoloProductEventName.thoughtEdited.rawValue,
            HoloProductEventName.healthDetailViewed.rawValue,
            HoloProductEventName.aiActionResult.rawValue,
            HoloProductEventName.notificationSchedule.rawValue,
            HoloProductEventName.notificationFollowup.rawValue,
            HoloProductEventName.screenshotCapture.rawValue,
        ]
        let recent = batch.filter { added.contains($0.name) }
        return Set((recent.isEmpty ? batch : recent).map(\.id))
    }

    private static func isPermanentClientError(_ error: APIError) -> Bool {
        let statusCode: Int
        switch error {
        case .httpError(let code, _), .backendError(let code, _, _, _):
            statusCode = code
        default:
            return false
        }
        switch statusCode {
        case 400...499 where statusCode != 401 && statusCode != 408 && statusCode != 429:
            return true
        default:
            return false
        }
    }

    // MARK: - 诊断报告上报（2026-12-10 闪退上报）

    /// 启动与诊断使用相同机型标识（如 iPhone17,1）与系统版本。
    /// 「只有某机型 / 某系统版本崩」靠它们才能看出来。
    static var diagnosticDeviceModel: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) { machine in
            machine.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { pointer in
                String(cString: pointer)
            }
        }
    }

    static var diagnosticOSVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    private let maxDiagnosticBatchSize = 5

    /// 待上报崩溃 / 卡顿诊断批量补报；队列空/失败均静默，下次冲刷再试。
    /// 不像产品事件那样记「上报失败」事件——这条通道自己失败时不该再产生待报数据。
    func uploadPendingDiagnosticsIfNeeded() async {
        guard Self.isCollecting else { return }
        for _ in 0..<4 {
            guard acquireUploadSlot() else { return }
            let batch = Self.diagnosticStore.prefix(maxDiagnosticBatchSize)
            guard !batch.isEmpty else { return }

            let request = APIRequest(
                baseURL: baseURL,
                path: "/v1/product/crash-reports",
                method: .post,
                headers: ["X-Holo-Device-Id": deviceIdProvider()],
                body: DiagnosticUploadRequest(reports: batch.map(DiagnosticPayload.init))
            )
            do {
                let response: DiagnosticUploadResponse = try await apiClient.send(request)
                guard response.ok else { return }
                Self.diagnosticStore.remove(ids: Set(batch.map(\.id)))
                logger.notice("诊断报告上报成功 accepted=\(response.accepted ?? 0, privacy: .public)")
            } catch let error as APIError {
                if Self.isPermanentClientError(error) {
                    Self.diagnosticStore.remove(ids: Set(batch.map(\.id)))
                    logger.error("诊断报告被 4xx 拒绝，丢弃本批：\(error.errorDescription ?? "", privacy: .public)")
                } else {
                    if Self.isUploadRateLimit(error) {
                        noteUploadRateLimited(error)
                        logger.info("诊断报告上报被限流，进入冷却后重试")
                    } else {
                        logger.error("诊断报告上报失败（下次冲刷重试）：\(String(describing: error), privacy: .public)")
                    }
                }
                return
            } catch {
                logger.error("诊断报告上报失败（下次冲刷重试）：\(String(describing: error), privacy: .public)")
                return
            }
            if batch.count < maxDiagnosticBatchSize { return }
        }
    }

    // MARK: - 上报契约（字段与后端 normalizeProductEvent 一一对应）

    private struct UploadRequest: Encodable {
        let events: [Payload]
    }

    private struct Payload: Encodable {
        let id: String
        let name: String
        let timestampMs: Int64
        let params: [String: String]?
        let appVersion: String
        let buildChannel: String
        let sessionId: String?

        init(_ event: HoloProductPendingEvent) {
            self.id = event.id
            self.name = event.name
            self.timestampMs = event.timestampMs
            self.params = event.params
            self.appVersion = event.appVersion
            self.buildChannel = event.buildChannel
            self.sessionId = event.sessionId
        }
    }

    /// 诊断报告上报体（字段与后端 normalizeCrashReport 一一对应）
    struct DiagnosticUploadRequest: Encodable {
        let reports: [DiagnosticPayload]
    }

    struct DiagnosticPayload: Encodable {
        let id: String
        let kind: String
        let timestampMs: Int64
        let appVersion: String
        let buildChannel: String
        let deviceModel: String
        let osVersion: String
        let summary: [String: String]
        let payload: String?

        init(_ report: HoloDiagnosticReport) {
            self.id = report.id
            self.kind = report.kind.rawValue
            self.timestampMs = report.timestampMs
            self.appVersion = report.appVersion
            self.buildChannel = report.buildChannel
            self.deviceModel = report.deviceModel
            self.osVersion = report.osVersion
            self.summary = report.summary
            self.payload = report.payload
        }
    }

    /// 解码诊断上报响应；成功与总开关关闭两种形状共用（后端 context.json 同一体）
    static func decodeDiagnosticUploadResponse(_ data: Data) throws -> DiagnosticUploadResponse {
        try JSONDecoder().decode(DiagnosticUploadResponse.self, from: data)
    }

    struct DiagnosticUploadResponse: Decodable {
        let ok: Bool
        let accepted: Int
        let disabled: Bool?
    }

    struct UploadResponse: Decodable {
        let ok: Bool
        let accepted: Int?
        let disabled: Bool?
    }
}

// MARK: - 上传节奏器（2026-12-21 后端深度排查 5.1）

/// 埋点与崩溃诊断上传共用的客户端节奏器（纯逻辑，便于单测）。
/// - 滚动 `window` 秒内最多 `maxRequestsPerWindow` 次请求（服务端分钟限额 10，默认留 2 次余量）；
/// - 收到 429 后进入冷却：分钟限额冷却 `rateLimitCooldown`，日限额（dailyLimit）冷却 `dailyLimitCooldown`；
/// - 冷却期内与预算用尽时 `tryAcquire` 返回 false，调用方本轮停止，数据留在队列里下次再传。
struct HoloAnalyticsUploadPacer: Equatable {
    var maxRequestsPerWindow: Int
    var window: TimeInterval
    var rateLimitCooldown: TimeInterval
    var dailyLimitCooldown: TimeInterval
    private(set) var requestTimes: [Date] = []
    private(set) var blockedUntil: Date?

    init(
        maxRequestsPerWindow: Int = 8,
        window: TimeInterval = 60,
        rateLimitCooldown: TimeInterval = 60,
        dailyLimitCooldown: TimeInterval = 15 * 60
    ) {
        self.maxRequestsPerWindow = maxRequestsPerWindow
        self.window = window
        self.rateLimitCooldown = rateLimitCooldown
        self.dailyLimitCooldown = dailyLimitCooldown
        requestTimes = []
        blockedUntil = nil
    }

    mutating func tryAcquire(now: Date) -> Bool {
        requestTimes.removeAll { now.timeIntervalSince($0) >= window }
        if let blockedUntil, now < blockedUntil { return false }
        guard requestTimes.count < maxRequestsPerWindow else { return false }
        requestTimes.append(now)
        return true
    }

    mutating func noteRateLimited(now: Date, dailyLimit: Bool) {
        blockedUntil = now.addingTimeInterval(dailyLimit ? dailyLimitCooldown : rateLimitCooldown)
        requestTimes.removeAll()
    }
}
