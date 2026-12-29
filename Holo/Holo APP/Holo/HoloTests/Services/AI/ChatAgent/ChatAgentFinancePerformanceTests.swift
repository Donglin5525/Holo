//
//  ChatAgentFinancePerformanceTests.swift
//  HoloTests
//
//  HoloAI 财务问答的性能与成本基准（2026-12-27 财务可信度专项 · 追加要求）。
//
//  同一份测试、同一批合成账本（100 / 1000 / 10000 / 50000 笔）、同一组问题，
//  分别在「修复前基线」与「修复后」两份代码上运行，产出可对照的实测数据：
//  - 本地：读取耗时、工具分发耗时、整轮本地耗时、主线程最长阻塞、内存占用、出口核验耗时；
//  - 模型：调用轮次、输入 / 输出 / 缓存命中 Token、首字延迟、整轮耗时、发给模型的字节数。
//
//  默认跳过，显式设置环境变量才执行（不进日常回归、不耗额度）：
//    HOLO_FINANCE_PERF=1                      本地基准
//    HOLO_FINANCE_PERF_MODEL=1                真实模型基准（另需 HOLO_FINANCE_EVAL_ENVELOPE）
//    HOLO_FINANCE_PERF_OUT=<目录>             结果 JSON 落盘目录
//    HOLO_FINANCE_PERF_LABEL=<标签>           写进结果的版本标签（before / after）
//    HOLO_FINANCE_PERF_SIZES=100,1000,10000,50000   只跑指定规模
//    HOLO_FINANCE_PERF_REPS=7                 本地每个场景热态重复次数（冷启动另计 1 次）
//    HOLO_FINANCE_PERF_MODEL_REPS=3           模型每个场景的重复次数
//
//  合成账本落在临时目录的 SQLite 文件里（与正式环境一样走磁盘，不是纯内存库）；
//  两份代码用同一个确定性随机种子，生成的账本逐笔相同。全部为脱敏合成数据。
//  版本之间的接口差异收在 ChatAgentFinancePerfBridge（见同名文件）。
//

import CoreData
import Foundation
import XCTest
@testable import Holo

// 测试目标里另有同名类型，显式指向账本分类实体（与既有测试文件同一做法）
private typealias Category = Holo.Category

// MARK: - 确定性随机（两份代码生成逐笔相同的账本）

nonisolated struct PerfRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func int(_ upper: Int) -> Int { Int(next() % UInt64(max(1, upper))) }
    mutating func double() -> Double { Double(next() >> 11) / Double(UInt64(1) << 53) }
}

// MARK: - 结果形状

nonisolated struct PerfLedgerInfo: Codable {
    var requestedCount: Int
    var transactionRows: Int
    var expenseRows: Int
    var refundRows: Int
    var incomeRows: Int
    var transferRows: Int
    var lineItemRows: Int
    var thisMonthExpenseRows: Int
    var seedMilliseconds: Double
    var generatedAt: Date
}

nonisolated struct PerfLocalRecord: Codable {
    var label: String
    var scenario: String
    var repetition: Int
    var cold: Bool
    /// 只做数据读取的耗时（独立的新读取器：量的是真实读盘成本）
    var fetchMilliseconds: Double
    /// 工具分发耗时（含读取；共用读取器，冷 / 热态在此体现）
    var executeMilliseconds: Double
    /// 整轮本地耗时（脚本化零延迟模型：工具调用 → 本地查账 → 出口核验 → 收口）
    var turnMilliseconds: Double
    /// 出口核验单次耗时（修复前没有出口核验时为 nil）
    var guardMilliseconds: Double?
    /// 工具分发期间主线程最长一次连续阻塞
    var executeMainThreadMaxBlockMilliseconds: Double
    /// 整轮期间主线程最长一次连续阻塞
    var turnMainThreadMaxBlockMilliseconds: Double
    var footprintBeforeBytes: UInt64?
    var footprintPeakBytes: UInt64?
    /// 回传给模型的工具结果字节数
    var modelResultJSONBytes: Int
    /// 读取窗口内的流水行数
    var windowRows: Int
    var ledger: PerfLedgerInfo
}

nonisolated struct PerfStreamRoundRecord: Codable {
    /// 距「这轮对话开始」的毫秒数（传输层在每轮对话开始前创建）
    var firstOutputMilliseconds: Double?
    var firstTextMilliseconds: Double?
    var totalMilliseconds: Double
    var promptTokens: Int
    var cachedTokens: Int
    var completionTokens: Int
    var toolCallCount: Int
    var toolResultBytes: Int
    var requestBytes: Int
}

nonisolated struct PerfModelTurnRecord: Codable {
    var label: String
    var scenario: String
    var repetition: Int
    var turnIndex: Int
    var userInput: String
    var turnMilliseconds: Double
    /// 从开问到第一张卡片就绪（修复后 = 已核验的金额与明细可展示）
    var firstCardMilliseconds: Double?
    /// 出口核验单次耗时（修复前为 nil）
    var guardMilliseconds: Double?
    var rounds: [PerfStreamRoundRecord]
    var droppedSentences: Int
    var finalText: String
    var error: String?
    var ledger: PerfLedgerInfo
}

// MARK: - 计时 / 内存 / 主线程心跳

nonisolated enum PerfClock {
    static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: end)
        return Double(duration.components.attoseconds) / 1e15 + Double(duration.components.seconds) * 1000
    }
}

nonisolated enum PerfMemory {
    /// 进程物理内存占用（与 Xcode 内存仪表、Instruments 的 footprint 同口径）
    static func footprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }
}

/// 每 2 毫秒回主线程报到一次；被同步工作挡住的时间就是两次报到之间的空档。
@MainActor
final class PerfMainThreadHeartbeat {
    private var task: Task<Void, Never>?
    private let clock = ContinuousClock()
    private var lastTick: ContinuousClock.Instant?
    private(set) var maxBlockMilliseconds: Double = 0
    private(set) var peakFootprintBytes: UInt64 = 0

    func start() {
        maxBlockMilliseconds = 0
        peakFootprintBytes = PerfMemory.footprintBytes() ?? 0
        lastTick = clock.now
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tick()
                do { try await Task.sleep(for: .milliseconds(2)) } catch { return }
            }
        }
    }

    private func tick() {
        let now = clock.now
        if let last = lastTick {
            let gapMilliseconds = PerfClock.milliseconds(from: last, to: now)
            // 名义节拍 = 2 毫秒睡眠 + 调度开销；超过 4 毫秒的部分记为被阻塞
            maxBlockMilliseconds = max(maxBlockMilliseconds, max(0, gapMilliseconds - 4))
        }
        lastTick = now
        peakFootprintBytes = max(peakFootprintBytes, PerfMemory.footprintBytes() ?? 0)
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

// MARK: - 脚本化模型（零延迟）：第一轮回工具调用，第二轮回固定正文

private final class ScriptedTransport: ChatAgentTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var pendingToolCall: ChatAgentToolCall?
    private let finalText: String

    init(toolCallArguments: String, finalText: String) {
        pendingToolCall = ChatAgentToolCall(id: "perf-scripted-1", name: "query_life_data", arguments: toolCallArguments)
        self.finalText = finalText
    }

    func streamChatAgentRound(
        messages: [ChatAgentMessageDTO],
        tools: [ChatAgentToolDefinition],
        usageActionId: String,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAgentRoundOutcome {
        lock.lock()
        let call = pendingToolCall
        pendingToolCall = nil
        lock.unlock()
        if let call {
            return ChatAgentRoundOutcome(textContent: "", toolCalls: [call], finishReason: "tool_calls")
        }
        return ChatAgentRoundOutcome(textContent: finalText, toolCalls: [], finishReason: "stop")
    }
}

// MARK: - 直连真实模型（流式）：记录每轮的 Token 用量、首字延迟、请求字节数

private struct PerfEnvelope: Decodable {
    let model: String
    let baseUrl: String
    let apiKey: String
    let temperature: Double
    let maxTokens: Double
    let enableThinking: Bool
    let system: String
}

private final class StreamingDirectTransport: ChatAgentTransport, @unchecked Sendable {
    private let envelope: PerfEnvelope
    /// 这轮对话的起点：首字 / 首个输出都相对它计时（而不是相对某一轮请求）
    private let createdAt = ContinuousClock.now
    private let lock = NSLock()
    private var recorded: [PerfStreamRoundRecord] = []

    init?(envelopePath: String) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: envelopePath)),
              let decoded = try? JSONDecoder().decode(PerfEnvelope.self, from: data) else { return nil }
        envelope = decoded
    }

    var rounds: [PerfStreamRoundRecord] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func streamChatAgentRound(
        messages: [ChatAgentMessageDTO],
        tools: [ChatAgentToolDefinition],
        usageActionId: String,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAgentRoundOutcome {
        let clientMessages = try JSONSerialization.jsonObject(with: JSONEncoder().encode(messages)) as? [[String: Any]] ?? []
        var toolResultBytes = 0
        for message in clientMessages where message["role"] as? String == "tool" {
            if let content = message["content"] as? String {
                toolResultBytes += content.utf8.count
            }
        }
        var body: [String: Any] = [
            "model": envelope.model,
            "messages": [["role": "system", "content": envelope.system]] + clientMessages,
            "temperature": envelope.temperature,
            "max_tokens": Int(envelope.maxTokens),
            "enable_thinking": envelope.enableThinking,
            "tools": try JSONSerialization.jsonObject(with: JSONEncoder().encode(tools)),
            "tool_choice": "auto",
            "parallel_tool_calls": true,
            "stream": true,
            "stream_options": ["include_usage": true],
        ]
        if !usageActionId.isEmpty { body["user"] = usageActionId }
        var request = URLRequest(url: URL(string: envelope.baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(envelope.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("Content-Type", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 180
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        request.httpBody = bodyData

        let start = ContinuousClock.now
        var firstOutput: ContinuousClock.Instant?
        var firstText: ContinuousClock.Instant?
        var promptTokens = 0
        var cachedTokens = 0
        var completionTokens = 0
        var accumulator = ChatAgentSSEAccumulator()

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "PerfDirectUpstream", code: (response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            if let data = payload.data(using: .utf8),
               let chunk = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let usage = chunk["usage"] as? [String: Any] {
                    promptTokens = usage["prompt_tokens"] as? Int ?? 0
                    completionTokens = usage["completion_tokens"] as? Int ?? 0
                    let details = usage["prompt_tokens_details"] as? [String: Any]
                    cachedTokens = details?["cached_tokens"] as? Int ?? 0
                }
                if firstOutput == nil,
                   let choice = (chunk["choices"] as? [[String: Any]])?.first,
                   let delta = choice["delta"] as? [String: Any] {
                    let hasContent = !(delta["content"] as? String ?? "").isEmpty
                    let hasToolCalls = !(delta["tool_calls"] as? [Any] ?? []).isEmpty
                    if hasContent || hasToolCalls { firstOutput = ContinuousClock.now }
                }
            }
            if let delta = accumulator.consume(line: line), !delta.isEmpty {
                if firstText == nil { firstText = ContinuousClock.now }
                await onTextDelta(delta)
            }
        }
        let end = ContinuousClock.now
        let outcome = accumulator.finalize()
        lock.lock()
        recorded.append(PerfStreamRoundRecord(
            firstOutputMilliseconds: firstOutput.map { PerfClock.milliseconds(from: createdAt, to: $0) },
            firstTextMilliseconds: firstText.map { PerfClock.milliseconds(from: createdAt, to: $0) },
            totalMilliseconds: PerfClock.milliseconds(from: start, to: end),
            promptTokens: promptTokens,
            cachedTokens: cachedTokens,
            completionTokens: completionTokens,
            toolCallCount: outcome.toolCalls.count,
            toolResultBytes: toolResultBytes,
            requestBytes: bodyData.count
        ))
        lock.unlock()
        return outcome
    }
}

// MARK: - 合成账本（SQLite 文件，脱敏）

nonisolated struct PerfCatalog {
    /// 叶子分类挂在父分类下（与正式记账一致，交易记在叶子分类上）
    static let expenses: [(parent: String, leaves: [String])] = [
        ("餐饮", ["早餐", "正餐", "外卖"]),
        ("交通", ["公共交通", "打车", "自驾"]),
        ("宠物", ["宠物用品", "宠物医疗"]),
        ("居住", ["房租", "水电物业"]),
        ("娱乐", ["电影演出", "游戏充值"]),
        ("购物", ["超市采购", "服饰日用"]),
        ("医疗健康", ["门诊药品", "体检保健"]),
        ("通讯", ["话费", "宽带"]),
        ("教育", ["书籍", "课程"]),
        ("人情往来", ["红包", "礼物"]),
    ]
    static let incomes = ["工资", "其他收入"]

    static func notes(leaf: String) -> [String] {
        switch leaf {
        case "早餐": return ["早餐豆浆", "包子铺早餐"]
        case "正餐": return ["午饭", "晚饭", "面馆"]
        case "外卖": return ["外卖麻辣烫", "外卖便当"]
        case "公共交通": return ["地铁", "公交"]
        case "打车": return ["打车上班", "深夜打车"]
        case "自驾": return ["加油", "停车费"]
        case "宠物用品": return ["猫砂", "猫粮", "罐头", "宠物玩具"]
        case "宠物医疗": return ["疫苗", "驱虫", "复查"]
        case "房租": return ["房租"]
        case "水电物业": return ["水电煤", "物业费"]
        case "电影演出": return ["电影票", "livehouse"]
        case "游戏充值": return ["游戏点券"]
        case "超市采购": return ["超市采购", "便利店"]
        case "服饰日用": return ["衣服", "日用品"]
        case "门诊药品": return ["挂号", "感冒药"]
        case "体检保健": return ["体检", "维生素"]
        case "话费": return ["话费充值"]
        case "宽带": return ["宽带年费"]
        case "书籍": return ["书籍"]
        case "课程": return ["网课"]
        case "红包": return ["节日红包"]
        default: return ["礼物"]
        }
    }
}

nonisolated struct PerfLedgerStore {
    let context: NSManagedObjectContext
    /// 后台账本上下文（私有队列）：流水读取在这里做，与正式环境一致
    let backgroundContext: NSManagedObjectContext
    let coordinator: NSPersistentStoreCoordinator
    let persistentStore: NSPersistentStore
    let directory: URL
    let info: PerfLedgerInfo
    /// 本月一笔带小票明细的支出，供「指定单笔」场景使用
    let sampleTransactionID: UUID
    let now: Date

    @MainActor
    func close() {
        try? coordinator.remove(persistentStore)
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private func perfSeedLedger(count: Int) throws -> PerfLedgerStore {
    let seedStart = ContinuousClock.now
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("holo-perf-ledger-\(count)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: CoreDataStack.shared.createDataModel())
    let persistentStore = try coordinator.addPersistentStore(
        ofType: NSSQLiteStoreType, configurationName: nil, at: directory.appendingPathComponent("ledger.sqlite"), options: nil
    )
    let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    context.persistentStoreCoordinator = coordinator
    context.undoManager = nil
    let backgroundContext = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    backgroundContext.persistentStoreCoordinator = coordinator

    let now = Date()
    var calendar = Calendar.current
    calendar.timeZone = .current
    var random = PerfRandom(seed: 0x5EED_1227)
    let dayStartOfNow = calendar.startOfDay(for: now)
    let thisMonthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? dayStartOfNow

    func cents(_ value: Double) -> NSDecimalNumber {
        NSDecimalNumber(string: String(format: "%.2f", value))
    }
    func dateDaysBack(_ days: Int) -> Date {
        let dayStart = calendar.date(byAdding: .day, value: -days, to: dayStartOfNow) ?? dayStartOfNow
        let span = days == 0 ? now.timeIntervalSince(dayStart) : 86_400
        return dayStart.addingTimeInterval(random.double() * max(1, span))
    }

    // 账户
    let accountSpecs: [(name: String, type: String)] = [
        ("储蓄卡", "bank"), ("信用卡", "creditCard"), ("微信钱包", "digital"), ("现金", "cash"),
    ]
    var accounts: [Account] = []
    for (index, spec) in accountSpecs.enumerated() {
        let account = context.insertTestObject(Account.self)
        account.id = UUID()
        account.name = spec.name
        account.type = spec.type
        account.color = "#333333"
        account.initialBalance = 10_000
        account.isDefault = index == 0
        account.sortOrder = Int16(index)
        account.isArchived = false
        account.createdAt = now
        account.updatedAt = now
        accounts.append(account)
    }

    // 分类
    var leaves: [Category] = []
    for (index, group) in PerfCatalog.expenses.enumerated() {
        let parent = context.insertTestObject(Category.self)
        parent.id = UUID()
        parent.name = group.parent
        parent.type = "expense"
        parent.icon = "circle"
        parent.color = "#888888"
        parent.sortOrder = Int16(index)
        parent.isSystem = true
        for (leafIndex, leafName) in group.leaves.enumerated() {
            let leaf = context.insertTestObject(Category.self)
            leaf.id = UUID()
            leaf.name = leafName
            leaf.type = "expense"
            leaf.icon = "circle"
            leaf.color = "#888888"
            leaf.sortOrder = Int16(leafIndex)
            leaf.parentId = parent.id
            leaf.isSystem = true
            leaves.append(leaf)
        }
    }
    var incomeCategories: [Category] = []
    for (index, name) in PerfCatalog.incomes.enumerated() {
        let category = context.insertTestObject(Category.self)
        category.id = UUID()
        category.name = name
        category.type = "income"
        category.icon = "circle"
        category.color = "#888888"
        category.sortOrder = Int16(index)
        category.isSystem = true
        incomeCategories.append(category)
    }

    var rows = 0
    var expenseRows = 0
    var refundRows = 0
    var incomeRows = 0
    var transferRows = 0
    var lineItemRows = 0
    var nextSaveAt = 4_000
    var pool: [(id: UUID, date: Date, amount: Double)] = []
    var sampleTransactionID: UUID?

    func baseFields(_ tx: Transaction, id: UUID, amount: NSDecimalNumber, type: String, date: Date, account: Account) {
        tx.id = id
        tx.amount = amount
        tx.type = type
        tx.date = date
        tx.account = account
        tx.createdAt = date
        tx.updatedAt = date
        tx.isAICreated = false
        tx.installmentIndex = 1
        tx.installmentTotal = 1
    }

    for _ in 0..<count {
        // 三成流水落在最近一年，其余均匀摊在三年里
        let daysBack = random.double() < 0.3 ? random.int(366) : random.int(1096)
        let date = dateDaysBack(daysBack)
        let account = accounts[random.int(accounts.count)]
        let roll = random.double()

        if roll < 0.84 {
            // 支出
            let leaf = leaves[random.int(leaves.count)]
            let amountValue = 3 + pow(random.double(), 3) * 600 + (random.double() < 0.005 ? random.double() * 9_000 : 0)
            let amount = cents(amountValue)
            let id = UUID()
            let tx = context.insertTestObject(Transaction.self)
            baseFields(tx, id: id, amount: amount, type: "expense", date: date, account: account)
            let notes = PerfCatalog.notes(leaf: leaf.name)
            tx.note = notes[random.int(notes.count)]
            tx.category = leaf
            rows += 1
            expenseRows += 1
            pool.append((id, date, amountValue))
            // 三成 ≥ ¥20 的支出带小票明细（商品金额加总等于账单金额）
            if amountValue >= 20, random.double() < 0.3 {
                let meta = context.insertTestObject(TransactionReceiptMeta.self)
                meta.id = UUID()
                meta.transactionId = id
                meta.merchant = "商户\(random.int(40))"
                meta.listTotal = amount
                meta.shippingFee = 0
                meta.discountTotal = 0
                meta.paidTotal = amount
                meta.allocationModeRaw = "exact"
                meta.residualAmount = 0
                meta.createdAt = date
                meta.updatedAt = date
                let itemCount = 1 + random.int(4)
                var remainingCents = Int((amountValue * 100).rounded())
                for itemIndex in 0..<itemCount {
                    let isLast = itemIndex == itemCount - 1
                    let shareCents = isLast ? remainingCents : Int((Double(remainingCents) * random.double() * 0.7).rounded())
                    remainingCents -= shareCents
                    let item = context.insertTestObject(TransactionLineItem.self)
                    item.id = UUID()
                    item.transactionId = id
                    item.sortOrder = Int32(itemIndex)
                    item.rawName = "商品\(random.int(60))"
                    item.normalizedName = "商品\(random.int(60))"
                    item.listAmount = cents(Double(shareCents) / 100)
                    item.paidAmount = cents(Double(shareCents) / 100)
                    item.quantity = 1
                    item.standardAmount = 1
                    item.unitPricePerStandard = Double(shareCents) / 100
                    item.categoryId = leaf.id
                    item.needsReview = false
                    item.purchasedAt = date
                    item.createdAt = date
                    item.updatedAt = date
                    lineItemRows += 1
                }
                if date >= thisMonthStart, sampleTransactionID == nil {
                    sampleTransactionID = id
                }
            }
        } else if roll < 0.90 {
            // 退款：指向更早的一笔支出；四十分之一指向不存在的原单（孤儿退款）
            guard !pool.isEmpty else { continue }
            let recent = min(pool.count, 200)
            let original = pool[pool.count - 1 - random.int(recent)]
            let isOrphan = random.int(40) == 0
            let refundAmount = cents(original.amount * (0.2 + random.double() * 0.8))
            let refundDate = min(now, original.date.addingTimeInterval(Double(1 + random.int(20)) * 86_400))
            let refund = context.insertTestObject(Transaction.self)
            baseFields(refund, id: UUID(), amount: refundAmount, type: "income", date: refundDate, account: account)
            refund.note = "退款"
            refund.category = incomeCategories[1]
            refund.refundOfTransactionId = isOrphan ? UUID() : original.id
            rows += 1
            refundRows += 1
        } else if roll < 0.93 {
            // 收入：每月 10 日发工资，其余为零星收入
            let isSalary = calendar.component(.day, from: date) == 10
            let amount = cents(isSalary ? 12_000 : 200 + random.double() * 1_800)
            let tx = context.insertTestObject(Transaction.self)
            baseFields(tx, id: UUID(), amount: amount, type: "income", date: date, account: account)
            tx.note = isSalary ? "工资" : "零星收入"
            tx.category = incomeCategories[isSalary ? 0 : 1]
            rows += 1
            incomeRows += 1
        } else if roll < 0.97 {
            // 转账两条腿
            let group = UUID()
            let amount = cents(100 + random.double() * 2_000)
            for (legIndex, type) in ["expense", "income"].enumerated() {
                let leg = context.insertTestObject(Transaction.self)
                let legDate = date.addingTimeInterval(Double(legIndex))
                baseFields(leg, id: UUID(), amount: amount, type: type, date: min(now, legDate), account: account)
                leg.note = "转账"
                leg.category = type == "expense" ? leaves[0] : incomeCategories[1]
                leg.transferGroupId = group
                rows += 1
                transferRows += 1
            }
        } else {
            // 对账调整
            let tx = context.insertTestObject(Transaction.self)
            baseFields(tx, id: UUID(), amount: cents(1 + random.double() * 50), type: "expense", date: date, account: account)
            tx.note = "对账调整"
            tx.category = leaves[0]
            tx.isReconciliationAdjustment = true
            rows += 1
        }

        if rows >= nextSaveAt {
            try context.save()
            nextSaveAt += 4_000
        }
    }
    try context.save()
    context.refreshAllObjects()

    let monthRequest = Transaction.fetchRequest()
    monthRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
        NSPredicate(format: "date >= %@", thisMonthStart as NSDate),
        NSPredicate(format: "date <= %@", now as NSDate),
        NSPredicate(format: "type == %@", "expense"),
        NSPredicate(format: "deletedAt == nil"),
    ])
    let thisMonthExpenseRows = try context.count(for: monthRequest)
    let info = PerfLedgerInfo(
        requestedCount: count, transactionRows: rows, expenseRows: expenseRows, refundRows: refundRows,
        incomeRows: incomeRows, transferRows: transferRows, lineItemRows: lineItemRows,
        thisMonthExpenseRows: thisMonthExpenseRows,
        seedMilliseconds: PerfClock.milliseconds(from: seedStart, to: ContinuousClock.now),
        generatedAt: now
    )
    guard let sample = sampleTransactionID else {
        throw NSError(domain: "PerfLedger", code: 1, userInfo: [NSLocalizedDescriptionKey: "账本里没有带小票明细的本月支出"])
    }
    return PerfLedgerStore(
        context: context, backgroundContext: backgroundContext, coordinator: coordinator,
        persistentStore: persistentStore, directory: directory, info: info, sampleTransactionID: sample, now: now
    )
}

// MARK: - 基准测试

final class ChatAgentFinancePerformanceTests: XCTestCase {

    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    private func enabled(_ key: String) -> Bool { environment[key] == "1" }

    private var label: String { environment["HOLO_FINANCE_PERF_LABEL"] ?? "unlabeled" }

    private var outDirectory: String { environment["HOLO_FINANCE_PERF_OUT"] ?? NSTemporaryDirectory() }

    private var sizes: [Int] {
        (environment["HOLO_FINANCE_PERF_SIZES"] ?? "100,1000,10000,50000")
            .split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    private var repetitions: Int { Int(environment["HOLO_FINANCE_PERF_REPS"] ?? "7") ?? 7 }

    private var modelRepetitions: Int { Int(environment["HOLO_FINANCE_PERF_MODEL_REPS"] ?? "3") ?? 3 }

    private func makeOutDirectory() throws -> URL {
        let url = URL(fileURLWithPath: outDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 给出口核验计时用的正文：带一堆数字，模拟模型的真实输出长度
    private var guardProbeText: String {
        "本月餐饮支出实付 1,234.56，共 18 笔，日均 45.72。比上个月多了 236.8，主要多在外卖上。"
        + "其中 12 月 5 日午饭花了 32 元，12 月 18 日外卖 58.5 元。早餐占比 21.3%，晚饭占比 38.6%。"
    }

    // MARK: 本地基准

    private struct PerfLocalScenario {
        let id: String
        let arguments: String
        let userInput: String
        /// 读取窗口起点（与分发器按 time_scope 解析出的窗口一致；nil = 全部时间）
        let usesAllTime: Bool
        /// 对比期：窗口起点再往前推一个月
        let includesCompareMonth: Bool
        /// 紧接着在同一读取器上再问一轮（追问）
        let followUpArguments: String?
        let followUpInput: String?
    }

    @MainActor
    private func perfLocalScenarios(sampleID: UUID) -> [PerfLocalScenario] {
        [
            PerfLocalScenario(
                id: "summary_month",
                arguments: #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"餐饮"}"#,
                userInput: "这个月餐饮花了多少钱？", usesAllTime: false, includesCompareMonth: false,
                followUpArguments: nil, followUpInput: nil
            ),
            PerfLocalScenario(
                id: "list_month",
                arguments: #"{"domain":"finance","time_scope":"this_month","query_mode":"list"}"#,
                userInput: "把本月明细全部列出来", usesAllTime: false, includesCompareMonth: false,
                followUpArguments: nil, followUpInput: nil
            ),
            PerfLocalScenario(
                id: "compare_month",
                arguments: #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","compare_scope":"last_month"}"#,
                userInput: "这个月支出比上个月多了还是少了？多多少？", usesAllTime: false, includesCompareMonth: true,
                followUpArguments: nil, followUpInput: nil
            ),
            PerfLocalScenario(
                id: "followup",
                arguments: #"{"domain":"finance","time_scope":"this_month","query_mode":"summary","keyword":"宠物"}"#,
                userInput: "这个月宠物花了多少钱？", usesAllTime: false, includesCompareMonth: false,
                followUpArguments: #"{"domain":"finance","time_scope":"this_month","query_mode":"list","keyword":"宠物"}"#,
                followUpInput: "把明细全部列出来"
            ),
            PerfLocalScenario(
                id: "search_all_time",
                arguments: #"{"domain":"finance","time_scope":"all","query_mode":"summary","keyword":"猫砂"}"#,
                userInput: "我买过几次猫砂？一共花了多少钱？", usesAllTime: true, includesCompareMonth: false,
                followUpArguments: nil, followUpInput: nil
            ),
            PerfLocalScenario(
                id: "single_receipt",
                arguments: #"{"domain":"finance","transaction_id":"\#(sampleID.uuidString)","query_mode":"summary","analysis_focus":"receipt_items"}"#,
                userInput: "这张小票里都有什么？", usesAllTime: true, includesCompareMonth: false,
                followUpArguments: nil, followUpInput: nil
            ),
        ]
    }

    @MainActor
    private func perfWindowStart(_ scenario: PerfLocalScenario, now: Date) -> Date? {
        if scenario.usesAllTime { return nil }
        var calendar = Calendar.current
        calendar.timeZone = .current
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        if scenario.includesCompareMonth {
            return calendar.date(byAdding: .month, value: -1, to: monthStart) ?? monthStart
        }
        return monthStart
    }

    @MainActor
    func testLocalFinanceQueryPerformance() async throws {
        try XCTSkipUnless(enabled("HOLO_FINANCE_PERF"), "性能基准按需运行：设置 HOLO_FINANCE_PERF=1")
        let outURL = try makeOutDirectory().appendingPathComponent("local-\(label).json")
        var records: [PerfLocalRecord] = []

        for size in sizes {
            let store = try perfSeedLedger(count: size)
            let now = store.now
            // HOLO_FINANCE_PERF_SCENARIOS=summary_month,list_month 可只跑指定场景（定位热点用）
            let only = Set((environment["HOLO_FINANCE_PERF_SCENARIOS"] ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
            for scenario in perfLocalScenarios(sampleID: store.sampleTransactionID) where only.isEmpty || only.contains(scenario.id) {
                // 同一读取器贯穿整个场景（与正式环境一致：全 App 共用一个数据提供者）
                let provider = ChatAgentFinancePerfBridge.makeProvider(context: store.context, backgroundContext: store.backgroundContext)
                let toolCall = ChatAgentToolCall(id: "perf-local", name: "query_life_data", arguments: scenario.arguments)
                let windowStart = perfWindowStart(scenario, now: now)
                let scriptedFinalText = "已经帮你查好了，具体见下方。"

                func blankRecord(cold: Bool, repetition: Int, scenarioID: String) -> PerfLocalRecord {
                    PerfLocalRecord(
                        label: label, scenario: scenarioID, repetition: repetition, cold: cold,
                        fetchMilliseconds: 0, executeMilliseconds: 0, turnMilliseconds: 0, guardMilliseconds: nil,
                        executeMainThreadMaxBlockMilliseconds: 0, turnMainThreadMaxBlockMilliseconds: 0,
                        footprintBeforeBytes: PerfMemory.footprintBytes(), footprintPeakBytes: nil,
                        modelResultJSONBytes: 0, windowRows: 0, ledger: store.info
                    )
                }

                /// ① 冷读 ② 工具分发 ③ 整轮本地
                func measure(cold: Bool, repetition: Int) async -> (record: PerfLocalRecord, scopeJSON: String?) {
                    var record = blankRecord(cold: cold, repetition: repetition, scenarioID: scenario.id)
                    if cold {
                        // 账本刚被改动：与正式环境同款的变更通知，让一切缓存失效
                        NotificationCenter.default.post(name: .financeDataDidChange, object: nil)
                        await Task.yield()
                    }

                    let freshProvider = ChatAgentFinancePerfBridge.makeProvider(context: store.context, backgroundContext: store.backgroundContext)
                    let readHeartbeat = PerfMainThreadHeartbeat()
                    readHeartbeat.start()
                    let readStart = ContinuousClock.now
                    if let dataset = try? await freshProvider.fetchFinance(
                        startDate: windowStart, endDate: now, asOf: now, budgetKeyword: nil
                    ) {
                        record.windowRows = dataset.transactions.count
                    }
                    record.fetchMilliseconds = PerfClock.milliseconds(from: readStart, to: ContinuousClock.now)
                    readHeartbeat.stop()

                    let dispatcher = ChatAgentFinancePerfBridge.makeDispatcher(
                        provider: provider, now: { now }, userInput: scenario.userInput, scopeJSON: nil
                    )
                    let executeHeartbeat = PerfMainThreadHeartbeat()
                    executeHeartbeat.start()
                    let executeStart = ContinuousClock.now
                    let output = await dispatcher.execute(toolCall: toolCall)
                    record.executeMilliseconds = PerfClock.milliseconds(from: executeStart, to: ContinuousClock.now)
                    executeHeartbeat.stop()
                    record.executeMainThreadMaxBlockMilliseconds = executeHeartbeat.maxBlockMilliseconds
                    record.modelResultJSONBytes = output.modelResultJSON.utf8.count

                    let turnHeartbeat = PerfMainThreadHeartbeat()
                    turnHeartbeat.start()
                    let outcome = await ChatAgentFinancePerfBridge.runTurn(
                        runtime: ChatAgentRuntime(
                            transport: ScriptedTransport(toolCallArguments: scenario.arguments, finalText: scriptedFinalText),
                            dispatcher: ChatAgentFinancePerfBridge.makeDispatcher(
                                provider: provider, now: { now }, userInput: scenario.userInput, scopeJSON: nil
                            )
                        ),
                        history: [], userInput: scenario.userInput, scopeJSON: nil
                    )
                    record.turnMilliseconds = outcome.wallMilliseconds
                    turnHeartbeat.stop()
                    record.turnMainThreadMaxBlockMilliseconds = turnHeartbeat.maxBlockMilliseconds
                    record.footprintPeakBytes = max(record.footprintBeforeBytes ?? 0, turnHeartbeat.peakFootprintBytes)
                    if let box = outcome.factRecordBox {
                        record.guardMilliseconds = ChatAgentFinancePerfBridge.guardMilliseconds(
                            factRecordBox: box, modelText: guardProbeText
                        )
                    }
                    return (record, outcome.scopeJSON)
                }

                let cold = await measure(cold: true, repetition: -1)
                records.append(cold.record)
                var scopeJSON = cold.scopeJSON
                for repetition in 0..<repetitions {
                    let warm = await measure(cold: false, repetition: repetition)
                    records.append(warm.record)
                    scopeJSON = warm.scopeJSON
                }

                // 追问：紧接着在同一读取器上再问一轮（新的对话轮次，继承上一轮条件）
                if let followUpArguments = scenario.followUpArguments, let followUpInput = scenario.followUpInput {
                    let heartbeat = PerfMainThreadHeartbeat()
                    heartbeat.start()
                    let start = ContinuousClock.now
                    let outcome = await ChatAgentFinancePerfBridge.runTurn(
                        runtime: ChatAgentRuntime(
                            transport: ScriptedTransport(toolCallArguments: followUpArguments, finalText: scriptedFinalText),
                            dispatcher: ChatAgentFinancePerfBridge.makeDispatcher(
                                provider: provider, now: { now }, userInput: followUpInput, scopeJSON: scopeJSON
                            )
                        ),
                        history: [], userInput: followUpInput, scopeJSON: scopeJSON
                    )
                    heartbeat.stop()
                    var followUp = blankRecord(cold: false, repetition: 0, scenarioID: "followup_second_turn")
                    followUp.turnMilliseconds = outcome.wallMilliseconds
                    followUp.turnMainThreadMaxBlockMilliseconds = heartbeat.maxBlockMilliseconds
                    followUp.footprintPeakBytes = heartbeat.peakFootprintBytes
                    if let box = outcome.factRecordBox {
                        followUp.guardMilliseconds = ChatAgentFinancePerfBridge.guardMilliseconds(
                            factRecordBox: box, modelText: guardProbeText
                        )
                    }
                    records.append(followUp)
                }
                try JSONEncoder().encode(records).write(to: outURL)
            }
            print("PERF_LOCAL_DONE size=\(store.info.requestedCount) seed_ms=\(Int(store.info.seedMilliseconds)) records=\(records.count)")
            store.close()
        }

        print(perfLocalSummary(records: records, sizes: sizes))
        XCTAssertFalse(records.isEmpty)
    }

    @MainActor
    private func perfLocalSummary(records: [PerfLocalRecord], sizes: [Int]) -> String {
        func percentile(_ values: [Double], _ fraction: Double) -> String {
            guard !values.isEmpty else { return "-" }
            let sorted = values.sorted()
            return String(format: "%.1f", sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))])
        }
        func coldValue(_ records: [PerfLocalRecord], _ key: (PerfLocalRecord) -> Double) -> String {
            records.map(key).first.map { String(format: "%.1f", $0) } ?? "-"
        }
        var lines = ["\n===== 本地基准 · \(label) ====="]
        lines.append("规模\t场景\t读取ms 冷/P50/P95\t分发ms 冷/P50/P95\t整轮ms 冷/P50/P95\t分发主线程最长阻塞ms P95\t峰值内存MB")
        for size in sizes {
            let scenarioIDs = Array(Set(records.filter { $0.ledger.requestedCount == size }.map(\.scenario))).sorted()
            for scenario in scenarioIDs {
                let all = records.filter { $0.ledger.requestedCount == size && $0.scenario == scenario }
                let cold = all.filter(\.cold)
                let warm = all.filter { !$0.cold }
                lines.append(
                    "\(size)\t\(scenario)\t"
                    + "\(coldValue(cold, \.fetchMilliseconds))/\(percentile(warm.map(\.fetchMilliseconds), 0.5))/\(percentile(warm.map(\.fetchMilliseconds), 0.95))\t"
                    + "\(coldValue(cold, \.executeMilliseconds))/\(percentile(warm.map(\.executeMilliseconds), 0.5))/\(percentile(warm.map(\.executeMilliseconds), 0.95))\t"
                    + "\(coldValue(cold, \.turnMilliseconds))/\(percentile(warm.map(\.turnMilliseconds), 0.5))/\(percentile(warm.map(\.turnMilliseconds), 0.95))\t"
                    + percentile(warm.map(\.executeMainThreadMaxBlockMilliseconds), 0.95) + "\t"
                    + (all.compactMap(\.footprintPeakBytes).max().map { String(format: "%.0f", Double($0) / 1_048_576) } ?? "-")
                )
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: 真实模型基准

    private let modelScenarios: [(id: String, turns: [String])] = [
        ("plain_query", ["这个月餐饮花了多少钱？"]),
        ("full_detail", ["把本月餐饮的明细全部列出来"]),
        ("month_compare", ["这个月支出比上个月多了还是少了？多多少？"]),
        ("multi_turn_followup", ["这个月宠物花了多少钱？", "上个月呢？", "把明细全部列出来", "去掉大额的还剩多少？"]),
        ("deep_analysis", ["对比一下这个月和上个月的支出结构，哪个分类涨得最多？为什么？"]),
    ]

    @MainActor
    func testRealModelCostPerformance() async throws {
        try XCTSkipUnless(enabled("HOLO_FINANCE_PERF_MODEL"), "真实模型基准按需运行：设置 HOLO_FINANCE_PERF_MODEL=1")
        guard let envelopePath = environment["HOLO_FINANCE_EVAL_ENVELOPE"],
              StreamingDirectTransport(envelopePath: envelopePath) != nil else {
            return XCTFail("缺少信封：先运行 export-upstream-envelope.mjs 并设置 HOLO_FINANCE_EVAL_ENVELOPE")
        }
        let outURL = try makeOutDirectory().appendingPathComponent("model-\(label).json")
        var records: [PerfModelTurnRecord] = []

        for size in sizes {
            let store = try perfSeedLedger(count: size)
            let now = store.now
            for scenario in modelScenarios {
                for repetition in 0..<modelRepetitions {
                    var entries: [ChatAgentHistoryEntry] = []
                    var scopeJSON: String?
                    for (turnIndex, text) in scenario.turns.enumerated() {
                        let provider = ChatAgentFinancePerfBridge.makeProvider(context: store.context, backgroundContext: store.backgroundContext)
                        guard let transport = StreamingDirectTransport(envelopePath: envelopePath) else { continue }
                        let start = ContinuousClock.now
                        var record = PerfModelTurnRecord(
                            label: label, scenario: scenario.id, repetition: repetition, turnIndex: turnIndex,
                            userInput: text, turnMilliseconds: 0, firstCardMilliseconds: nil, guardMilliseconds: nil,
                            rounds: [], droppedSentences: 0, finalText: "", error: nil, ledger: store.info
                        )
                        do {
                            let dispatcher = ChatAgentFinancePerfBridge.makeDispatcher(
                                provider: provider, now: { now }, userInput: text, scopeJSON: scopeJSON
                            )
                            let outcome = try await ChatAgentFinancePerfBridge.runTurn(
                                runtime: ChatAgentRuntime(transport: transport, dispatcher: dispatcher),
                                history: ChatViewModel.buildChatAgentHistoryMessages(from: entries),
                                userInput: text, scopeJSON: scopeJSON
                            )
                            record.turnMilliseconds = PerfClock.milliseconds(from: start, to: ContinuousClock.now)
                            record.firstCardMilliseconds = outcome.firstCardMilliseconds
                            record.droppedSentences = outcome.droppedSentences
                            record.finalText = outcome.text
                            record.guardMilliseconds = outcome.factRecordBox.map { box in
                                ChatAgentFinancePerfBridge.guardMilliseconds(factRecordBox: box, modelText: guardProbeText)
                            } ?? nil
                            scopeJSON = outcome.scopeJSON
                        } catch {
                            record.turnMilliseconds = PerfClock.milliseconds(from: start, to: ContinuousClock.now)
                            record.error = String(describing: error)
                        }
                        record.rounds = transport.rounds
                        records.append(record)
                        try? JSONEncoder().encode(records).write(to: outURL)
                        let prompt = record.rounds.reduce(0) { $0 + $1.promptTokens }
                        let cached = record.rounds.reduce(0) { $0 + $1.cachedTokens }
                        let completion = record.rounds.reduce(0) { $0 + $1.completionTokens }
                        print("PERF_MODEL size=\(size) \(scenario.id)#\(repetition) turn\(turnIndex) rounds=\(record.rounds.count) ms=\(Int(record.turnMilliseconds)) prompt=\(prompt) cached=\(cached) completion=\(completion) err=\(record.error?.prefix(60) ?? "-")")
                        if record.error != nil { break }
                        entries.append(ChatAgentHistoryEntry(role: "user", content: text, intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false))
                        entries.append(ChatAgentHistoryEntry(role: "assistant", content: record.finalText, intent: nil, hasExecutionBatch: false, hasExecutedBatch: false, hasAppliedWriteFlag: false))
                    }
                }
            }
            print("PERF_MODEL_DONE size=\(size) records=\(records.count)")
            store.close()
        }
        XCTAssertFalse(records.isEmpty)
    }
}
