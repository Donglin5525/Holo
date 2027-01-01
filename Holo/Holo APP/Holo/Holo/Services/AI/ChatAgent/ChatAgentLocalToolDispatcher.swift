//
//  ChatAgentLocalToolDispatcher.swift
//  Holo
//
//  Holo 1.2.3+ 原生 Tool Calling 本地工具调度器（iOS + Mac 共享核心）。
//  职责：
//  1. 确定性规则归代码：时间范围换算、截至当前已发生截断、净额聚合、隐私过滤全部在本地完成。
//  2. 全 Holo 用户数据全域可查：
//     - 分域深度查询：tasks / habits / anniversaries / finance / goals / thoughts / health / focus / overview
//     - 跨模块全域检索：all（一次横扫全部模块，含备注/子步骤/标签/对象/项目/主题/历史记录）
//  3. 统一 V2 纸面查询卡：有真实命中时产出编辑部纸面卡，查无数据时不贴空卡。
//  4. 深度分析闸门：透传 explicit_request 供上层按「明确直启 / 模糊先弹确认卡」执行。
//  5. 写操作热插拔：预留 writeHandler 接入 M3 三档风险门控与无损撤销引擎。
//

import Foundation

final class ChatAgentLocalToolDispatcher: ChatAgentToolDispatcher, @unchecked Sendable {
    typealias WriteHandler = @Sendable (ChatAgentToolName, [String: Any], ChatAgentToolCall) async -> ChatAgentToolExecutionOutput
    typealias MemorySearchHandler = @Sendable (String, Int) async -> [ChatThinkingMemoryRef]

    private let writeHandler: WriteHandler?
    private let dataProvider: any ChatAgentLifeDataProviding
    private let nowProvider: @Sendable () -> Date
    private let memorySearchHandler: MemorySearchHandler
    private let fulfilledReminderChecker: (@Sendable ([String], Date, [String: String]) async -> [FulfilledReplenishmentMatch])?

    /// 本轮对话内是否已发出过「改写想法需用户确认」。
    /// 同一轮对话里用户没有机会回复：此后带 confirmed 的 update_note 只能是模型替用户点的头，一律拦下。
    /// 只管 update_note——删除类另有卡片按钮这条确认路径，且契约测试以同一实例串起「请求确认 → 确认」两步。
    private var noteUpdateAwaitingUser = false

    /// 本轮对话内是否刚输出过补货建议。
    /// 同一轮对话里用户没有机会确认：此时模型哪怕自填 confirmed:true 发起补货提醒也一律拦下。
    private var replenishmentSuggestionOfferedInTurn = false

    private let currentUserInput: String?
    private let turnId: UUID
    private let enforceReplenishmentConfirmationGate: Bool
    private var receiptContextState: ChatAgentReceiptContextState
    private var consumedProposalIds: Set<UUID>
    /// 上一轮已确认的财务查询范围（追问只继承条件，不继承数字）；本轮查过账后更新为最新范围
    private var financeScopeState: ChatAgentFinanceQueryScope?
    /// 上一轮助手刚问过「要给这个习惯打卡吗」：本轮用户明确答复时才用，用完即弃
    private var carriedHabitConfirmation: PendingHabitCheckIn?

    init(
        writeHandler: WriteHandler? = nil,
        dataProvider: any ChatAgentLifeDataProviding = LiveChatAgentLifeDataProvider.shared,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        memorySearchHandler: MemorySearchHandler? = nil,
        fulfilledReminderChecker: (@Sendable ([String], Date, [String: String]) async -> [FulfilledReplenishmentMatch])? = nil,
        currentUserInput: String? = nil,
        turnId: UUID = UUID(),
        initialReceiptContext: ChatAgentReceiptContextState? = nil,
        initialPendingReplenishmentProposal: PendingReplenishmentProposal? = nil,
        initialConsumedProposalIds: Set<UUID> = [],
        enforceReplenishmentConfirmationGate: Bool = true,
        initialFinanceScope: ChatAgentFinanceQueryScope? = nil
    ) {
        self.writeHandler = writeHandler
        self.dataProvider = dataProvider
        self.nowProvider = nowProvider
        self.memorySearchHandler = memorySearchHandler ?? { query, limit in
            await ChatMemoryRecallCoordinator.deepSearchMemories(query: query, limit: limit)
        }
        self.fulfilledReminderChecker = fulfilledReminderChecker
        self.currentUserInput = currentUserInput
        self.turnId = turnId
        self.enforceReplenishmentConfirmationGate = enforceReplenishmentConfirmationGate
        var ctx = initialReceiptContext ?? ChatAgentReceiptContextState()
        // 待确认习惯只活一轮：先取出来备用，本轮对外发布的上下文只带本轮新产生的
        carriedHabitConfirmation = ctx.pendingHabitCheckIn
        ctx.pendingHabitCheckIn = nil
        if let initialPendingReplenishmentProposal {
            ctx.pendingReplenishmentProposal = initialPendingReplenishmentProposal
        }
        let mergedConsumed = Set(ctx.consumedProposalIds).union(initialConsumedProposalIds)
        ctx.consumedProposalIds = mergedConsumed.map(\.uuidString).sorted().compactMap(UUID.init(uuidString:))
        self.receiptContextState = ctx
        self.consumedProposalIds = mergedConsumed
        self.financeScopeState = initialFinanceScope
    }

    // MARK: - 财务补查与追问条件继承（2026-12-27 财务可信度专项）

    /// 模型跳过查账却要报账本数字时的本地补查：先沿用上一轮已确认的条件；没有可继承的条件时，
    /// 从原话确定时间范围，关键词只认账本里真实存在的对象标签或分类名；确定不了就返回 nil，由上层如实澄清。
    func fallbackFinanceQuery(userInput: String, previousScope: ChatAgentFinanceQueryScope?) async -> ChatAgentToolExecutionOutput? {
        let now = nowProvider()
        let calendar = Calendar.current
        let wantsList = ChatAgentFinanceScopeContinuity.requestsList(userInput)
        if let previous = previousScope {
            return await queryFinance(
                timeScope: previous.timeScope,
                queryMode: wantsList ? "list" : previous.queryMode,
                keyword: previous.keyword,
                excludeKeyword: previous.excludeKeyword,
                itemKeyword: previous.itemKeyword,
                merchant: previous.merchant,
                account: previous.account,
                category: previous.category,
                compareScope: previous.compareScope,
                receiptScope: nil
            )
        }
        guard ChatAgentFinanceAnswerGuard.userInputTouchesFinance(userInput) else { return nil }
        let timeScope = ChatAgentFinanceScopeContinuity.timeScope(from: userInput, now: now, calendar: calendar)
        let keyword = await Self.financeFallbackKeyword(
            userInput,
            dataProvider: dataProvider,
            now: now
        )
        return await queryFinance(
            timeScope: timeScope,
            queryMode: wantsList ? "list" : "summary",
            keyword: keyword,
            receiptScope: nil
        )
    }

    /// 追问预取：上一轮查过账、这一句是没带入新条件的短追问（「上个月呢」「把明细全部列出来」「那实际是多少钱」），
    /// 直接沿用上一轮条件（用户点了新的期就用新的期）把账先查好放进对话，
    /// 模型不必再来一轮「先调工具再回答」——每轮对话省一次模型往返（约一半输入 Token、约一秒等待）。
    /// 只在原话去掉时间词、明细词、口头填充词和上一轮的对象名后不再剩下别的内容时才预取：
    /// 剩下任何内容（「从现金」「餐饮」「大额」）都说明带了新的账户 / 对象 / 排除条件，交给模型正常调工具。
    func prefetchFollowUpFinanceQuery(userInput: String, previousScope: ChatAgentFinanceQueryScope) async -> ChatAgentToolExecutionOutput? {
        let now = nowProvider()
        let namedScope = ChatAgentFinanceScopeContinuity.explicitTimeScope(in: userInput, now: now, calendar: .current)
        let asksAboutLedger = ChatAgentFinanceScopeContinuity.requestsList(userInput) || namedScope != nil
            || ChatAgentFinanceAnswerGuard.userInputTouchesFinance(userInput)
            || Self.followUpFinanceCues.contains { userInput.contains($0) }
        let previousSubjects = [previousScope.keyword, previousScope.category].compactMap { $0 }
        guard ChatAgentFinanceScopeContinuity.isShortFollowUp(userInput),
              !Self.negationWords.contains(where: { userInput.contains($0) }),
              asksAboutLedger,
              Self.isDimensionFreeFollowUp(userInput, previousSubjects: previousSubjects) else { return nil }
        let wantsList = ChatAgentFinanceScopeContinuity.requestsList(userInput)
        return await queryFinance(
            timeScope: namedScope ?? previousScope.timeScope,
            queryMode: wantsList ? "list" : previousScope.queryMode,
            keyword: previousScope.keyword,
            excludeKeyword: previousScope.excludeKeyword,
            itemKeyword: previousScope.itemKeyword,
            merchant: previousScope.merchant,
            account: previousScope.account,
            category: previousScope.category,
            compareScope: namedScope == nil ? previousScope.compareScope : nil,
            receiptScope: nil,
            comparisonSubjects: previousScope.comparisonSubjects
        )
    }

    /// 「那实际是多少钱」「多花了多少」这类追问不一定带「花了」，用这些词认出它仍在问账
    private static let followUpFinanceCues = ["多少", "金额", "实际", "花", "消费", "支出", "合计", "总共", "总"]

    private static let followUpTimeWords = [
        "去年同期", "上个月", "上月", "这个月", "本月", "当月", "这月", "这个季度", "本季度", "上个季度", "上季度",
        "去年", "今年", "昨天", "今天", "今日", "前天", "这周", "本周", "上周", "近7天", "近七天", "最近一周",
        "最近一个月", "最近30天", "最近", "上半年", "下半年", "年以来", "月底", "月初",
    ]
    private static let followUpListWords = [
        "列出", "列表", "明细", "逐笔", "一笔一笔", "都有哪些", "具体是哪", "哪几笔", "给我看", "原始记录", "记录",
        "排一下", "排序", "从高到低", "从低到高", "按日期", "按时间", "全部", "所有", "来", "出",
    ]
    private static let followUpFillers = [
        "那", "呢", "吧", "吗", "啊", "呀", "哦", "嗯", "的", "了", "着", "是", "在", "把", "将", "给", "我", "你", "您",
        "可以", "能不能", "能否", "能", "帮", "麻烦", "请", "看", "看看", "查", "查查", "一下", "还", "也", "再", "又", "就",
        "到底", "实际上", "实际", "其实", "究竟", "具体", "多少", "多", "少", "钱", "花", "花费", "消费", "支出",
        "情况", "怎么样", "如何", "总", "总共", "共", "都",
    ]

    /// 短追问去掉时间词、明细词、口头填充词与上一轮的对象名后是否不再剩下内容。
    /// 真模型评测第六轮实锤：「这个月从现金花了多少？」被当成同一对象的追问预取，答的不是现金——所以剩下任何内容都不预取。
    static func isDimensionFreeFollowUp(_ input: String, previousSubjects: [String]) -> Bool {
        var rest = input
        let strips = followUpTimeWords + followUpListWords + followUpFillers + previousSubjects
        var changed = true
        while changed {
            changed = false
            for word in strips where !word.isEmpty {
                if let range = rest.range(of: word) {
                    rest.removeSubrange(range)
                    changed = true
                }
            }
        }
        let punctuation: Set<Character> = ["\u{FF0C}", "\u{3002}", "\u{FF01}", "\u{FF1F}", "\u{FF1B}", "\u{FF1A}", "\u{3001}", "\u{002C}", "\u{002E}", "\u{0021}", "\u{003F}", "\u{003B}", "\u{003A}", "\u{2026}", "\u{201C}", "\u{201D}", "\"", "\u{0027}", "\u{FF08}", "\u{FF09}", "\u{0028}", "\u{0029}", "\u{300A}", "\u{300B}", "\u{003C}", "\u{003E}"]
        return rest.allSatisfy { $0.isWhitespace || punctuation.contains($0) }
    }

    /// 用户原话里点名做比较的两个对象 / 分类（恰好两个才返回；只认账本里真实存在的名字）
    static func namedComparisonSubjects(_ input: String?, dataset: ChatAgentFinanceDataset) -> [String]? {
        guard let input, !input.isEmpty else { return nil }
        var names = dataset.categoryNamesByID.isEmpty
            ? Set(dataset.transactions.map(\.categoryName))
            : Set(dataset.categoryNamesByID.values)
        names.formUnion(dataset.transactions.compactMap(\.parentCategoryName))
        names.formUnion(dataset.objectTagNames)
        let mentioned = names.filter { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count >= 2 && input.contains(trimmed)
        }
        let maximal = mentioned.filter { name in !mentioned.contains { $0 != name && $0.count > name.count && $0.contains(name) } }
        let ordered = maximal.sorted { a, b in
            (input.range(of: a)?.lowerBound ?? input.startIndex) < (input.range(of: b)?.lowerBound ?? input.startIndex)
        }
        return ordered.count == 2 ? ordered : nil
    }

    /// 用户问的是另一个期（如「那上个月呢」），模型却没查：沿用上一轮条件、按用户点到的期补查
    func supplementaryFinanceQuery(timeScope: String, previousScope: ChatAgentFinanceQueryScope?) async -> ChatAgentToolExecutionOutput? {
        await queryFinance(
            timeScope: timeScope,
            queryMode: "summary",
            keyword: previousScope?.keyword,
            excludeKeyword: previousScope?.excludeKeyword,
            itemKeyword: previousScope?.itemKeyword,
            merchant: previousScope?.merchant,
            account: previousScope?.account,
            category: previousScope?.category,
            compareScope: nil,
            receiptScope: nil
        )
    }

    private static let negationWords = ["除了", "去掉", "除去", "不算", "不包括", "剔除", "排除", "撇开"]

    /// 用户原话里「恰好只点到账本里一个对象 / 分类名」时返回它；点到多个或一个都没有返回 nil。
    /// 只认账本里真实存在的名字（对象标签、分类、父分类），不从常识猜。
    static func userNamedLedgerSubject(
        _ input: String?,
        dataProvider: any ChatAgentLifeDataProviding,
        now: Date
    ) async -> String? {
        guard let input, !input.isEmpty else { return nil }
        guard !negationWords.contains(where: { input.contains($0) }) else { return nil }
        let dataset: ChatAgentFinanceDataset
        do {
            dataset = try await dataProvider.fetchFinance(
                startDate: calendarQuarterAgo(now), endDate: now, asOf: now, budgetKeyword: nil
            )
        } catch {
            return nil
        }
        let names = dataset.objectTagNames
            .union(dataset.transactions.map(\.categoryName))
            .union(dataset.transactions.compactMap(\.parentCategoryName))
        let mentioned = names.filter { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count >= 2 && input.contains(trimmed)
        }
        // 「宠物医疗」与「宠物」同时被点到时只算点到「宠物」一个
        let maximal = mentioned.filter { name in !mentioned.contains { $0 != name && $0.count > name.count && $0.contains(name) } }
        return maximal.count == 1 ? maximal.first : nil
    }

    /// 原话里点到的名字，只有恰好是账本里的对象标签或分类名时才拿来当筛选词
    private static func financeFallbackKeyword(
        _ userInput: String,
        dataProvider: any ChatAgentLifeDataProviding,
        now: Date
    ) async -> String? {
        let dataset: ChatAgentFinanceDataset
        do {
            dataset = try await dataProvider.fetchFinance(
                startDate: calendarQuarterAgo(now),
                endDate: now,
                asOf: now,
                budgetKeyword: nil
            )
        } catch {
            return nil
        }
        let names = dataset.objectTagNames
            .union(dataset.transactions.map(\.categoryName))
            .union(dataset.transactions.compactMap(\.parentCategoryName))
        return names
            .filter { name in
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.count >= 2 && userInput.contains(trimmed)
            }
            .max { $0.count < $1.count }
    }

    private static func calendarQuarterAgo(_ now: Date) -> Date {
        Calendar.current.date(byAdding: .month, value: -3, to: now) ?? now
    }

    /// 追问继承条件：模型本轮没有传任何范围维度、且用户这句是短追问时，沿用上一轮的维度与时间范围。
    /// 传了的维度以本轮为准（「那上个月呢」由模型自己传新的 time_scope）。
    private func resolveFinanceScope(
        timeScope: String,
        timeScopeWasExplicit: Bool,
        queryMode: String,
        keyword: String?,
        excludeKeyword: String?,
        itemKeyword: String?,
        merchant: String?,
        account: String?,
        category: String?,
        compareScope: String?
    ) -> ChatAgentFinanceQueryScope {
        guard let previous = financeScopeState,
              let input = currentUserInput,
              ChatAgentFinanceScopeContinuity.isShortFollowUp(input) else {
            return ChatAgentFinanceQueryScope(
                timeScope: timeScope, queryMode: queryMode, keyword: keyword, excludeKeyword: excludeKeyword,
                itemKeyword: itemKeyword, merchant: merchant, account: account, category: category,
                compareScope: compareScope, analysisFocus: nil, asOf: nowProvider()
            )
        }
        // 用户这句没点新的时间（「全部列出来」「还有吗」）→ 沿用上一轮的时间范围，哪怕模型自己换了一个
        let userNamedPeriod = ChatAgentFinanceScopeContinuity.explicitTimeScope(in: input, now: nowProvider(), calendar: .current) != nil
        let merged = ChatAgentFinanceScopeContinuity.merge(
            previous: previous,
            timeScope: timeScope,
            timeScopeWasExplicit: timeScopeWasExplicit && userNamedPeriod,
            keyword: keyword,
            excludeKeyword: excludeKeyword,
            itemKeyword: itemKeyword,
            merchant: merchant,
            account: account,
            category: category,
            compareScope: compareScope
        )
        return ChatAgentFinanceQueryScope(
            timeScope: merged.timeScope, queryMode: queryMode, keyword: merged.keyword, excludeKeyword: merged.excludeKeyword,
            itemKeyword: merged.itemKeyword, merchant: merged.merchant, account: merged.account, category: merged.category,
            compareScope: merged.compareScope, analysisFocus: nil, asOf: nowProvider()
        )
    }

    func statusHint(for toolCall: ChatAgentToolCall) -> String {
        guard let name = ChatAgentToolName(rawValue: toolCall.function.name) else {
            return "正在处理你的请求…"
        }
        let args = Self.parseArguments(toolCall.function.arguments) ?? [:]
        switch name {
        case .queryLifeData:
            let domain = ((args["domain"] as? String) ?? "").lowercased()
            switch domain {
            case "finance": return "正在查看账单、账户与预算…"
            case "tasks": return "正在查看日程与任务详情…"
            case "habits": return "正在查看习惯与打卡记录…"
            case "anniversaries": return "正在查看纪念日…"
            case "goals": return "正在查看目标与进度…"
            case "thoughts": return "正在检索想法与主题…"
            case "health": return "正在查看健康与睡眠数据…"
            case "focus": return "正在查看专注记录…"
            case "memory": return "正在翻看相关记忆…"
            case "matters": return "正在查看长期事情与待解事项…"
            case "calendar": return "正在查看日历日程…"
            case "all": return "正在全模块检索相关记录…"
            default: return "正在查看今日生活概览…"
            }
        case .manageTasks:
            return "正在处理任务日程…"
        case .manageFinance:
            return "正在处理账单记录…"
        case .manageLifeRecords:
            return "正在记录生活数据…"
        case .manageFocusAndContext:
            return "正在处理专注与上下文…"
        case .launchDeepAnalysis:
            return "正在准备深度分析…"
        }
    }

    func stepDomainLabel(for toolCall: ChatAgentToolCall) -> String? {
        guard let name = ChatAgentToolName(rawValue: toolCall.function.name) else { return nil }
        let args = Self.parseArguments(toolCall.function.arguments) ?? [:]
        switch name {
        case .queryLifeData:
            let domain = ((args["domain"] as? String) ?? "overview").lowercased()
            switch domain {
            case "finance": return "账单"
            case "tasks": return "日程"
            case "habits": return "习惯"
            case "anniversaries": return "纪念日"
            case "goals": return "目标"
            case "thoughts": return "想法"
            case "health": return "健康"
            case "focus": return "专注"
            case "memory": return "记忆"
            case "matters": return "事情"
            case "calendar": return "日历"
            case "all": return "全模块"
            default: return "生活概览"
            }
        case .manageTasks: return "日程"
        case .manageFinance: return "账单"
        case .manageLifeRecords: return "生活记录"
        case .manageFocusAndContext: return "专注与记忆"
        case .launchDeepAnalysis: return "深度分析"
        }
    }

    func execute(toolCall: ChatAgentToolCall) async -> ChatAgentToolExecutionOutput {
        guard let toolName = ChatAgentToolName(rawValue: toolCall.function.name) else {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "error",
                    "reason": "unknown_tool",
                    "message": "未知工具名 \(toolCall.function.name)，请仅使用已声明的 5 个工具。",
                ]),
                isError: true
            )
        }

        guard let args = Self.parseArguments(toolCall.function.arguments) else {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "error",
                    "reason": "invalid_arguments_json",
                    "message": "工具参数不是合法 JSON，请修正参数后重试或直接用自然语言回复。",
                ]),
                isError: true
            )
        }

        let rawOutput: ChatAgentToolExecutionOutput
        switch toolName {
        case .queryLifeData:
            rawOutput = await executeQueryLifeData(args: args)
        case .launchDeepAnalysis:
            rawOutput = executeLaunchDeepAnalysis(args: args)
        case .manageTasks, .manageFinance, .manageLifeRecords, .manageFocusAndContext:
            if let writeHandler {
                rawOutput = await executeWrite(
                    writeHandler: writeHandler,
                    toolName: toolName,
                    args: args,
                    toolCall: toolCall
                )
            } else {
                rawOutput = ChatAgentToolExecutionOutput(
                    modelResultJSON: Self.encodeJSON([
                        "status": "pending_confirmation",
                        "message": "写操作执行器尚未挂载，请温和提示用户可在对应模块确认操作。",
                    ])
                )
            }
        }
        let enriched = Self.enrichTraceMetadata(output: rawOutput, toolCall: toolCall, domainLabel: stepDomainLabel(for: toolCall))
        return trackPendingHabitCheckIn(enriched)
    }

    /// 习惯打卡因原话找不到依据被拦下时，记下「正在向用户确认哪个习惯」，供下一轮明确答复后落库
    private func trackPendingHabitCheckIn(_ output: ChatAgentToolExecutionOutput) -> ChatAgentToolExecutionOutput {
        guard let data = output.modelResultJSON.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pending = json["pending_habit_check_in"] as? [String: Any],
              let habitID = (pending["habit_id"] as? String).flatMap(UUID.init(uuidString:)),
              let habitName = pending["name"] as? String else {
            return output
        }
        receiptContextState.pendingHabitCheckIn = PendingHabitCheckIn(habitId: habitID, habitName: habitName)
        return ChatAgentToolExecutionOutput(
            modelResultJSON: output.modelResultJSON,
            paperCard: output.paperCard,
            writtenAction: output.writtenAction,
            focusCard: output.focusCard,
            actionReceipt: output.actionReceipt,
            dangerConfirm: output.dangerConfirm,
            deepAnalysisRequest: output.deepAnalysisRequest,
            receiptContextUpdate: receiptContextState,
            stepDetail: output.stepDetail,
            dataSource: output.dataSource,
            recalledMemories: output.recalledMemories,
            inference: output.inference,
            isError: output.isError,
            didApplyWrite: output.didApplyWrite,
            financeFacts: output.financeFacts
        )
    }

    // MARK: - 写工具执行与「改写想法」同轮确认闸

    /// 执行写工具；对 update_note 额外守住一条事实：同一轮对话里等不到用户回复，
    /// 本轮已发出过确认请求之后，带 confirmed 的再次调用不执行，直接退回「等待用户确认」。
    private func executeWrite(
        writeHandler: WriteHandler,
        toolName: ChatAgentToolName,
        args: [String: Any],
        toolCall: ChatAgentToolCall
    ) async -> ChatAgentToolExecutionOutput {
        // 补货提醒强绑定确认门控（不信任模型 confirmed: true 布尔值）
        if Self.isReplenishmentAction(toolName: toolName, args: args) {
            return await executeReplenishmentWriteWithGate(
                writeHandler: writeHandler,
                toolName: toolName,
                args: args,
                toolCall: toolCall
            )
        }
        guard let confirmedFlag = Self.noteUpdateConfirmedFlag(toolName: toolName, args: args) else {
            var approvedArgs = args
            // 上一轮刚问过「要给这个习惯打卡吗」+ 用户本轮明确答复「好/是的」→ 该习惯视为已确认
            if toolName == .manageLifeRecords,
               let carried = carriedHabitConfirmation,
               ((args["action"] as? String) ?? "").lowercased() == "check_in_habit",
               ChatAgentHabitWriteGuard.isBareConfirmation(currentUserInput ?? "") {
                approvedArgs["confirmed_habit_id"] = carried.habitId.uuidString
            }
            return await writeHandler(toolName, approvedArgs, toolCall)
        }
        if confirmedFlag, noteUpdateAwaitingUser {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "yellow",
                    "action": "update_note",
                    "persisted": false,
                    "card_rendered": false,
                    "message": "用户还没看到并回复确认——同一轮对话里等不到用户回复，已拦下、尚未修改。本轮只用文字向用户确认要改哪条想法、改成什么，不要再次调用本操作。",
                ])
            )
        }
        let output = await writeHandler(toolName, args, toolCall)
        if !confirmedFlag, Self.jsonStatus(output.modelResultJSON) == "awaiting_user_confirmation" {
            noteUpdateAwaitingUser = true
        }
        return output
    }

    private func executeReplenishmentWriteWithGate(
        writeHandler: WriteHandler,
        toolName: ChatAgentToolName,
        args: [String: Any],
        toolCall: ChatAgentToolCall
    ) async -> ChatAgentToolExecutionOutput {
        let action = ((args["action"] as? String) ?? "create").lowercased()
        let rawItemName = ((args["item_name"] as? String) ?? (args["target_keyword"] as? String) ?? (args["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let now = nowProvider()
        let rawDueStr = args["due_date"] as? String
        let rawFirstReminderStr = (args["reminder_times"] as? [String])?.first
        let hasExplicitClockTime = (rawFirstReminderStr?.contains(":") == true) || (rawDueStr?.contains(":") == true)
        let requestedDate = (rawFirstReminderStr ?? rawDueStr).flatMap {
            ChatAgentLocalWriteAdapter.parseDateTimeString($0, referenceDate: now)
        }

        // 同轮内刚给出补货建议时，用户尚未回复确认：严禁同轮自动创建/修改/关闭补货提醒
        if replenishmentSuggestionOfferedInTurn {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "awaiting_user_confirmation",
                    "risk_tier": "yellow",
                    "action": action,
                    "reminder_kind": "replenishment",
                    "persisted": false,
                    "reminder_scheduled": false,
                    "message": "本轮刚给出补货建议，用户还没看到并确认商品和时间——同一轮对话里不能自动创建补货提醒。请先用文字向用户确认商品和日期，待下一轮确认后再创建。",
                ]),
                receiptContextUpdate: receiptContextState
            )
        }

        var approvedArgs = args
        approvedArgs["_reference_now_epoch"] = now.timeIntervalSince1970

        var matchedProposalId: UUID? = nil
        if enforceReplenishmentConfirmationGate {
            let decision = ReplenishmentConfirmationGate.evaluate(
                action: action,
                requestedItemName: rawItemName,
                requestedDueDate: requestedDate,
                hasExplicitClockTime: hasExplicitClockTime,
                currentUserInput: currentUserInput,
                currentTurnId: turnId,
                pendingProposal: receiptContextState.pendingReplenishmentProposal,
                consumedProposalIds: consumedProposalIds,
                now: now
            )

            switch decision {
            case .allowed(let proposalId, let autoGrantReschedule):
                matchedProposalId = proposalId
                approvedArgs["confirmed"] = true
                if autoGrantReschedule {
                    approvedArgs["reschedule_confirmed"] = true
                }
            case .blockedSameTurn(let message):
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: Self.encodeJSON([
                        "status": "awaiting_user_confirmation",
                        "risk_tier": "yellow",
                        "action": action,
                        "reminder_kind": "replenishment",
                        "persisted": false,
                        "reminder_scheduled": false,
                        "message": message,
                    ]),
                    receiptContextUpdate: receiptContextState
                )
            case .needsNewProposal(let proposal, let status, let message):
                receiptContextState.pendingReplenishmentProposal = proposal
                if !rawItemName.isEmpty { receiptContextState.lastItemKeyword = rawItemName }
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: Self.encodeJSON([
                        "status": status,
                        "risk_tier": "yellow",
                        "action": action,
                        "reminder_kind": "replenishment",
                        "persisted": false,
                        "reminder_scheduled": false,
                        "item_name": rawItemName,
                        "message": message,
                    ]),
                    receiptContextUpdate: receiptContextState
                )
            case .declinedByUser(let proposalId, let message):
                consumeProposal(proposalId)
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: Self.encodeJSON([
                        "status": "declined_by_user",
                        "action": action,
                        "reminder_kind": "replenishment",
                        "persisted": false,
                        "reminder_scheduled": false,
                        "message": message,
                    ]),
                    receiptContextUpdate: receiptContextState
                )
            case .topicChanged(let proposalId, let message):
                consumeProposal(proposalId)
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: Self.encodeJSON([
                        "status": "proposal_expired_topic_changed",
                        "action": action,
                        "reminder_kind": "replenishment",
                        "persisted": false,
                        "reminder_scheduled": false,
                        "message": message,
                    ]),
                    receiptContextUpdate: receiptContextState
                )
            case .proposalMismatch(let reason, let message):
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: Self.encodeJSON([
                        "status": "proposal_mismatch",
                        "reason": reason,
                        "action": action,
                        "reminder_kind": "replenishment",
                        "persisted": false,
                        "reminder_scheduled": false,
                        "message": message,
                    ]),
                    receiptContextUpdate: receiptContextState
                )
            case .replayBlocked(_, let message):
                return ChatAgentToolExecutionOutput(
                    modelResultJSON: Self.encodeJSON([
                        "status": "replay_blocked",
                        "action": action,
                        "reminder_kind": "replenishment",
                        "persisted": false,
                        "reminder_scheduled": false,
                        "message": message,
                    ]),
                    receiptContextUpdate: receiptContextState
                )
            }
        }

        let output = await writeHandler(toolName, approvedArgs, toolCall)
        let status = Self.jsonStatus(output.modelResultJSON)
        if status == "existing_reminder_conflict",
           let data = output.modelResultJSON.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let existingId = (dict["existing_task_id"] as? String).flatMap(UUID.init(uuidString:))
            let reqDate = (dict["requested_due_date"] as? String).flatMap {
                ChatAgentLocalWriteAdapter.parseDateTimeString($0, referenceDate: now)
            } ?? requestedDate
            let key = ReceiptReplenishmentReminderService.normalizedItemKey(for: rawItemName)
            receiptContextState.pendingReplenishmentProposal = PendingReplenishmentProposal(
                operation: .reschedule,
                itemName: rawItemName,
                normalizedItemKey: key,
                proposedDueDate: reqDate,
                hasExplicitClockTime: hasExplicitClockTime,
                existingTaskId: existingId,
                offeredInTurnId: turnId,
                offeredAt: now
            )
            replenishmentSuggestionOfferedInTurn = true
        } else if status == "applied" || status == "already_exists" {
            if let matchedProposalId {
                consumeProposal(matchedProposalId)
            }
        }
        return ChatAgentToolExecutionOutput(
            modelResultJSON: output.modelResultJSON,
            paperCard: output.paperCard,
            writtenAction: output.writtenAction,
            focusCard: output.focusCard,
            actionReceipt: output.actionReceipt,
            dangerConfirm: output.dangerConfirm,
            deepAnalysisRequest: output.deepAnalysisRequest,
            receiptContextUpdate: receiptContextState,
            stepDetail: output.stepDetail,
            dataSource: output.dataSource,
            recalledMemories: output.recalledMemories,
            inference: output.inference,
            isError: output.isError,
            didApplyWrite: output.didApplyWrite
        )
    }

    private func consumeProposal(_ proposalId: UUID) {
        consumedProposalIds.insert(proposalId)
        if receiptContextState.pendingReplenishmentProposal?.proposalId == proposalId {
            receiptContextState.pendingReplenishmentProposal = nil
        }
        receiptContextState.consumedProposalIds = Array(consumedProposalIds.suffix(24))
    }

    private static func isReplenishmentAction(toolName: ChatAgentToolName, args: [String: Any]) -> Bool {
        guard toolName == .manageTasks else { return false }
        let action = ((args["action"] as? String) ?? "").lowercased()
        guard ["create", "update", "complete", "delete", "cancel_replenishment"].contains(action) else { return false }
        let kind = ((args["reminder_kind"] as? String) ?? "").lowercased()
        let itemName = (args["item_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return kind == "replenishment" || !itemName.isEmpty || action == "cancel_replenishment"
    }

    /// 该调用是否为「改写想法」（update_note）；是则返回它是否自带 confirmed，其他动作返回 nil
    private static func noteUpdateConfirmedFlag(toolName: ChatAgentToolName, args: [String: Any]) -> Bool? {
        guard toolName == .manageLifeRecords,
              ((args["action"] as? String) ?? "").lowercased() == "update_note" else {
            return nil
        }
        return (args["confirmed"] as? Bool) == true
    }

    private static func jsonStatus(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return dict["status"] as? String
    }

    // MARK: - 1. 统一生活数据查询路由

    private func executeQueryLifeData(args: [String: Any]) async -> ChatAgentToolExecutionOutput {
        let domain = ((args["domain"] as? String) ?? "overview").lowercased()
        let timeScope = ((args["time_scope"] as? String) ?? "today").lowercased()
        let queryMode = ((args["query_mode"] as? String) ?? "summary").lowercased()
        let rawKeyword = (args["keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyword = (rawKeyword?.isEmpty == false) ? rawKeyword : nil
        let rawExclude = (args["exclude_keyword"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let excludeKeyword = (rawExclude?.isEmpty == false) ? rawExclude : nil
        let itemKeyword = Self.cleanOptionalArg(args["item_keyword"])
        let merchant = Self.cleanOptionalArg(args["merchant"])
        let account = Self.cleanOptionalArg(args["account"])
        let category = Self.cleanOptionalArg(args["category"])
        let analysisFocus = Self.cleanOptionalArg(args["analysis_focus"])?.lowercased()
        let compareScope = Self.cleanOptionalArg(args["compare_scope"])?.lowercased()
        let topN: Int = {
            if let v = args["top_n"] as? Int, v > 0 { return min(v, 50) }
            if let n = args["top_n"] as? NSNumber, n.intValue > 0 { return min(n.intValue, 50) }
            return 10
        }()
        let rawTxId = Self.cleanOptionalArg(args["transaction_id"])
        let transactionId = rawTxId.flatMap(UUID.init(uuidString:))
        let receiptScope = Self.cleanOptionalArg(args["receipt_scope"])?.lowercased()

        switch domain {
        case "tasks":
            return await queryTasks(timeScope: timeScope, queryMode: queryMode, keyword: keyword)
        case "habits":
            return await queryHabits(timeScope: timeScope, queryMode: queryMode, keyword: keyword)
        case "anniversaries":
            return await queryAnniversaries(timeScope: timeScope, keyword: keyword)
        case "finance":
            // 用户原话点名了账本里唯一的某个对象 / 分类（「给小石头花了多少」「宠物和餐饮哪个多」不算），模型却没传任何筛选：
            // 以用户的话为准，补上这个筛选词。带「除了 / 去掉 / 不算」这类否定词时不补。
            var keyword = keyword
            if keyword == nil, category == nil, itemKeyword == nil, merchant == nil, account == nil,
               transactionId == nil, analysisFocus == nil,
               let named = await Self.userNamedLedgerSubject(currentUserInput, dataProvider: dataProvider, now: nowProvider()) {
                keyword = named
            }
            let continuity = resolveFinanceScope(
                timeScope: timeScope,
                timeScopeWasExplicit: args["time_scope"] != nil,
                queryMode: queryMode,
                keyword: keyword,
                excludeKeyword: excludeKeyword,
                itemKeyword: itemKeyword,
                merchant: merchant,
                account: account,
                category: category,
                compareScope: compareScope
            )
            return await queryFinance(
                timeScope: continuity.timeScope,
                queryMode: queryMode,
                keyword: continuity.keyword ?? keyword,
                excludeKeyword: continuity.excludeKeyword,
                itemKeyword: continuity.itemKeyword,
                merchant: continuity.merchant,
                account: continuity.account,
                category: continuity.category,
                analysisFocus: analysisFocus,
                compareScope: continuity.compareScope,
                topN: topN,
                transactionId: transactionId,
                invalidTransactionId: rawTxId != nil && transactionId == nil,
                receiptScope: receiptScope
            )
        case "goals":
            return await queryGoals(keyword: keyword)
        case "thoughts":
            return await queryThoughts(timeScope: timeScope, queryMode: queryMode, keyword: keyword)
        case "health":
            return await queryHealth(timeScope: timeScope, keyword: keyword)
        case "focus":
            return await queryFocus(timeScope: timeScope, keyword: keyword)
        case "memory":
            return await queryMemories(keyword: keyword)
        case "matters":
            return await queryMatters(keyword: keyword)
        case "calendar":
            return await queryCalendar(timeScope: timeScope, keyword: keyword)
        case "overview":
            return await queryOverview(timeScope: timeScope, queryMode: queryMode, keyword: keyword)
        case "all":
            if let keyword {
                return await queryAllDomains(keyword: keyword, timeScope: timeScope)
            }
            return await queryOverview(timeScope: timeScope, queryMode: queryMode, keyword: nil)
        default:
            if let keyword {
                return await queryAllDomains(keyword: keyword, timeScope: timeScope)
            }
            return await queryOverview(timeScope: timeScope, queryMode: queryMode, keyword: nil)
        }
    }

    // MARK: - 1.1 任务（含备注/子步骤/清单/优先级/已完成历史）

    private func queryTasks(
        timeScope: String,
        queryMode: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let lowerKw = keyword?.lowercased()
        let wantsHistoryOrAll = Self.shouldIncludeCompletedTasks(timeScope: timeScope, queryMode: queryMode, keyword: keyword)
        let allTasks = await dataProvider.fetchTasks(includeArchived: wantsHistoryOrAll || lowerKw != nil, now: now)

        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        let isExplicitDateWindow = (timeScope != "all")

        func matchesKeyword(_ task: ChatAgentTaskSnapshot) -> Bool {
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            if task.title.lowercased().contains(lowerKw) { return true }
            if task.desc?.lowercased().contains(lowerKw) == true { return true }
            if task.listName?.lowercased().contains(lowerKw) == true { return true }
            if task.goalTitle?.lowercased().contains(lowerKw) == true { return true }
            if task.tags.contains(where: { $0.lowercased().contains(lowerKw) }) { return true }
            if task.subtasks.contains(where: { $0.title.lowercased().contains(lowerKw) }) { return true }
            return false
        }

        let keywordMatched = allTasks.filter(matchesKeyword)
        var scoped = Self.filterTasksByWindow(
            keywordMatched,
            timeScope: timeScope,
            window: window,
            includeCompleted: wantsHistoryOrAll,
            now: now,
            calendar: calendar
        )

        var expandedToAllTime = false
        if scoped.isEmpty, lowerKw != nil, isExplicitDateWindow {
            scoped = keywordMatched
            expandedToAllTime = !scoped.isEmpty
        }

        let sortedTasks = scoped.sorted { lhs, rhs in
            if lhs.completed != rhs.completed { return !lhs.completed }
            let lDate = lhs.completed ? (lhs.completedAt ?? lhs.dueDate ?? .distantPast) : (lhs.dueDate ?? .distantFuture)
            let rDate = rhs.completed ? (rhs.completedAt ?? rhs.dueDate ?? .distantPast) : (rhs.dueDate ?? .distantFuture)
            return lhs.completed ? (lDate > rDate) : (lDate < rDate)
        }

        let pendingTasks = sortedTasks.filter { !$0.completed }
        let completedTasks = sortedTasks.filter(\.completed)
        let startOfToday = calendar.startOfDay(for: now)
        let overdueCount = pendingTasks.filter { ($0.dueDate ?? .distantFuture) < startOfToday }.count

        let taskItemsJSON: [[String: Any]] = sortedTasks.prefix(20).map { task in
            Self.serializeTask(task, now: now, calendar: calendar)
        }

        // 生成 V2 纸面卡（有真实命中才挂卡，查无数据时不贴空卡）
        let cardPayload = Self.buildTaskPaperCard(
            tasks: sortedTasks,
            timeScope: timeScope,
            queryMode: queryMode,
            keyword: keyword,
            scopeLabel: expandedToAllTime ? "全部时间" : window.label,
            now: now,
            calendar: calendar
        )
        let finalCard = cardPayload.isEmpty ? nil : cardPayload

        var result: [String: Any] = [
            "status": "ok",
            "domain": "tasks",
            "time_scope": timeScope,
            "scope_label": expandedToAllTime ? "全部时间" : window.label,
            "keyword": keyword ?? "",
            "card_rendered": finalCard != nil,
            "total_count": sortedTasks.count,
            "returned_count": taskItemsJSON.count,
            "tasks_truncated": sortedTasks.count > taskItemsJSON.count,
            "pending_count": pendingTasks.count,
            "completed_count": completedTasks.count,
            "overdue_count": overdueCount,
            "tasks": taskItemsJSON,
        ]
        if expandedToAllTime {
            result["expanded_to_all_time"] = true
        }
        let scopeText = expandedToAllTime ? "全部时间" : window.label
        let taskFacts = ChatAgentDomainFactRecord(
            domain: "tasks",
            scopeLabel: scopeText,
            programCaption: "\(scopeText)共 \(sortedTasks.count) 项任务（待办 \(pendingTasks.count) 项，已完成 \(completedTasks.count) 项，逾期 \(overdueCount) 项）。",
            allowedMetrics: [Double(sortedTasks.count), Double(pendingTasks.count), Double(completedTasks.count), Double(overdueCount)],
            totalCount: sortedTasks.count,
            returnedCount: finalCard != nil ? min(sortedTasks.count, 12) : taskItemsJSON.count,
            isTruncated: sortedTasks.count > (finalCard != nil ? 12 : taskItemsJSON.count)
        )
        return ChatAgentToolExecutionOutput(
            modelResultJSON: Self.encodeJSON(result),
            paperCard: finalCard,
            domainFacts: taskFacts
        )
    }

    // MARK: - 1.2 习惯（含备注/完成率/历史打卡与打卡备注）

    private func queryHabits(
        timeScope: String,
        queryMode: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        // 统一遵循习惯统计页的周起始日设置（周一 vs 周日），消除「本周/上周」跨页 1 天偏差
        let calendar = await MainActor.run { HabitStatsDisplaySettings.shared.weekCalendar }
        // 不再静默把 today 篡改为 recent_30d 导致 time_scope 与 scope_label 打架
        let effectiveScope = timeScope
        let window = Self.resolveDateWindow(timeScope: effectiveScope, now: now, calendar: calendar)
        let allHabits = await dataProvider.fetchHabits(windowStart: window.start ?? calendar.startOfDay(for: now), windowEnd: window.end, now: now)

        let lowerKw = keyword?.lowercased()
        let filtered = allHabits.filter { habit in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            if habit.name.lowercased().contains(lowerKw) { return true }
            if habit.descriptionText?.lowercased().contains(lowerKw) == true { return true }
            if habit.recentRecords.contains(where: { $0.note?.lowercased().contains(lowerKw) == true }) { return true }
            return false
        }

        let completedTodayCount = filtered.filter(\.isCompletedToday).count
        let habitsJSON: [[String: Any]] = filtered.prefix(15).map { habit in
            Self.serializeHabit(habit)
        }

        let cardItems: [TaskQueryCardItem] = filtered.prefix(12).map { habit in
            var subtitleParts: [String] = []
            if habit.streakDays > 0 { subtitleParts.append("连续 \(habit.streakDays) 天") }
            subtitleParts.append("近7天 \(Int(habit.completionRate7d.rounded()))%")
            if let desc = Self.clip(habit.descriptionText, max: 24) {
                subtitleParts.append(desc)
            }
            return TaskQueryCardItem(
                id: habit.id.uuidString,
                entityID: habit.id.uuidString,
                kind: .habit,
                title: habit.name,
                timeText: habit.isCompletedToday ? "今日已打卡" : "今日未打卡",
                isImportant: false,
                reminderText: nil,
                isCompleted: habit.isCompletedToday,
                isOverdue: false,
                subtitleTag: subtitleParts.joined(separator: " · ")
            )
        }

        let paperCard: TaskQueryCardPayload? = cardItems.isEmpty ? nil : TaskQueryCardPayload(
            kicker: "习惯打卡 · \(window.label)",
            title: keyword != nil ? "「\(keyword!)」相关习惯" : "当前习惯",
            heroValue: "\(completedTodayCount)/\(filtered.count)",
            heroUnit: "今日完成",
            heroAccent: completedTodayCount > 0,
            progressRatio: filtered.isEmpty ? nil : Double(completedTodayCount) / Double(filtered.count),
            sections: [
                TaskQueryCardSection(id: "habits", title: "习惯状态与近况", countText: "\(filtered.count) 项", items: cardItems),
            ],
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "共 \(filtered.count) 个习惯，今日已完成 \(completedTodayCount) 个。",
            groupVoiceLabel: "习惯"
        )

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "habits",
            "time_scope": effectiveScope,
            "scope_label": window.label,
            "keyword": keyword ?? "",
            "card_rendered": paperCard != nil,
            "total_count": filtered.count,
            "returned_count": habitsJSON.count,
            "habits_truncated": filtered.count > habitsJSON.count,
            "completed_today_count": completedTodayCount,
            "habits": habitsJSON,
        ])

        var habitBindings: [ChatAgentDomainFactRecord.DayMetricBinding] = []
        var habitAllowedMetrics: [Double] = [Double(filtered.count), Double(completedTodayCount)]
        for habit in filtered {
            habitAllowedMetrics.append(contentsOf: [
                Double(habit.streakDays),
                habit.completionRate7d,
                habit.completionRate30d,
                Double(habit.windowCompletedDays),
                Double(habit.windowRecordedDays),
                Double(habit.windowDaysCount),
                Double(habit.totalRecordCountInWindow),
            ])
            if let totalVal = habit.windowTotalValue { habitAllowedMetrics.append(totalVal) }
            if let avgVal = habit.windowDailyAverage { habitAllowedMetrics.append(avgVal) }
            for rec in habit.recentRecords {
                if let val = rec.value {
                    habitAllowedMetrics.append(val)
                    if habit.isNumeric && !habit.isMeasureType {
                        let comps = calendar.dateComponents([.month, .day], from: rec.date)
                        if let m = comps.month, let d = comps.day {
                            habitBindings.append(.init(month: m, day: d, kind: .habitValue, value: val))
                        }
                    }
                }
            }
        }
        let habitFacts = ChatAgentDomainFactRecord(
            domain: "habits",
            scopeLabel: window.label,
            programCaption: "\(window.label)共 \(filtered.count) 个习惯，今日已完成 \(completedTodayCount) 个。",
            allowedMetrics: habitAllowedMetrics,
            dayBindings: habitBindings,
            totalCount: filtered.count,
            returnedCount: habitsJSON.count,
            isTruncated: filtered.count > habitsJSON.count
        )
        return ChatAgentToolExecutionOutput(
            modelResultJSON: summaryJSON,
            paperCard: paperCard,
            domainFacts: habitFacts
        )
    }

    // MARK: - 1.3 纪念日（含备注/原始年份/周年数）

    private func queryAnniversaries(
        timeScope: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let allAnniversaries = await dataProvider.fetchAnniversaries(now: now)
        let lowerKw = keyword?.lowercased()

        let filtered = allAnniversaries.filter { ann in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return ann.title.lowercased().contains(lowerKw)
                || (ann.note?.lowercased().contains(lowerKw) == true)
                || ann.typeLabel.lowercased().contains(lowerKw)
        }
        .sorted { lhs, rhs in
            abs(lhs.daysFromToday) < abs(rhs.daysFromToday)
        }

        let itemsJSON: [[String: Any]] = filtered.prefix(15).map { ann in
            Self.serializeAnniversary(ann)
        }

        let dateFmt = Self.shortDateFormatter
        let cardItems: [TaskQueryCardItem] = filtered.prefix(12).map { ann in
            let dayDesc: String
            if ann.daysFromToday == 0 {
                dayDesc = "就是今天"
            } else if ann.daysFromToday > 0 {
                dayDesc = "还有 \(ann.daysFromToday) 天"
            } else {
                dayDesc = "已过 \(-ann.daysFromToday) 天"
            }
            var tagParts: [String] = [ann.typeLabel, dateFmt.string(from: ann.nextOccurrenceDate)]
            if ann.repeatYearly && ann.anniversaryNumber > 0 {
                tagParts.append("\(ann.originalYear)年起 · 第\(ann.anniversaryNumber)周年")
            }
            if let note = Self.clip(ann.note, max: 20) {
                tagParts.append(note)
            }
            return TaskQueryCardItem(
                id: ann.id.uuidString,
                entityID: ann.id.uuidString,
                kind: .anniversary,
                title: ann.title,
                timeText: dayDesc,
                isImportant: ann.daysFromToday >= 0 && ann.daysFromToday <= 7,
                reminderText: ann.reminderEnabled ? "已设提醒" : nil,
                isCompleted: false,
                isOverdue: false,
                subtitleTag: tagParts.joined(separator: " · ")
            )
        }

        let paperCard: TaskQueryCardPayload? = cardItems.isEmpty ? nil : TaskQueryCardPayload(
            kicker: "纪念日与重要日期",
            title: keyword != nil ? "「\(keyword!)」相关纪念日" : "纪念日清单",
            heroValue: "\(filtered.count)",
            heroUnit: "个",
            heroAccent: filtered.contains(where: { $0.daysFromToday >= 0 && $0.daysFromToday <= 7 }),
            progressRatio: nil,
            sections: [
                TaskQueryCardSection(id: "anniversaries", title: nil, countText: "\(filtered.count)", items: cardItems),
            ],
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "共找到 \(filtered.count) 个纪念日。",
            groupVoiceLabel: "纪念日"
        )

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "anniversaries",
            "time_scope": timeScope,
            "keyword": keyword ?? "",
            "card_rendered": paperCard != nil,
            "count": filtered.count,
            "anniversaries": itemsJSON,
        ])
        return ChatAgentToolExecutionOutput(modelResultJSON: summaryJSON, paperCard: paperCard)
    }

    // MARK: - 1.4 财务（含明细/备注/账户余额/项目/标签与对象/预算，严守 asOf: now）

    private func queryFinance(
        timeScope: String,
        queryMode: String,
        keyword: String?,
        excludeKeyword: String? = nil,
        itemKeyword: String? = nil,
        merchant: String? = nil,
        account: String? = nil,
        category: String? = nil,
        analysisFocus: String? = nil,
        compareScope: String? = nil,
        topN: Int = 10,
        transactionId: UUID? = nil,
        invalidTransactionId: Bool = false,
        receiptScope: String? = nil,
        comparisonSubjects: [String]? = nil
    ) async -> ChatAgentToolExecutionOutput {
        if invalidTransactionId {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "not_found",
                    "domain": "finance",
                    "receipt_scope_resolved": "single_receipt",
                    "message": "提供的 transaction_id 格式无效，未合并其他账单，请核对后重试。",
                ])
            )
        }
        let now = nowProvider()
        let calendar = Calendar.current
        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        let cappedEnd = min(window.end, now)

        // 若需要跨期对比（compare_scope 或结构对比），按需拉取覆盖对比期的最早起点
        let compareWindow: ResolvedDateWindow? = {
            if transactionId != nil { return nil }
            if let compareScope, !compareScope.isEmpty {
                return Self.resolveDateWindow(timeScope: compareScope, now: now, calendar: calendar)
            }
            if analysisFocus == "item_structure", let start = window.start {
                let prevEnd = start.addingTimeInterval(-1)
                let prevStart = calendar.date(byAdding: .month, value: -1, to: start) ?? start.addingTimeInterval(-30 * 86_400)
                return ResolvedDateWindow(start: prevStart, end: prevEnd, label: "对比期")
            }
            return nil
        }()

        // 显式指定 transaction_id 时放宽拉取窗口至全历史，避免跨日/重启后默认 today 窗漏掉该单
        let fetchStart: Date? = {
            if transactionId != nil { return nil }
            guard let wStart = window.start else { return nil }
            guard let cStart = compareWindow?.start else { return wStart }
            return min(wStart, cStart)
        }()
        let fetchEnd = (transactionId != nil) ? now : max(cappedEnd, min(compareWindow?.end ?? cappedEnd, now))

        let dataset: ChatAgentFinanceDataset
        do {
            if let transactionId {
                // 指定单笔：只读这一笔（及其退款、小票明细），不把整本账读进内存
                dataset = try await dataProvider.fetchFinanceTransaction(id: transactionId, asOf: now)
            } else {
                dataset = try await dataProvider.fetchFinance(
                    startDate: fetchStart,
                    endDate: fetchEnd,
                    asOf: now,
                    budgetKeyword: keyword ?? merchant ?? category
                )
            }
        } catch {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "error",
                    "domain": "finance",
                    "message": "读取本地账单失败，请稍后重试。",
                ])
            )
        }

        let currentWindowTransactions = dataset.transactions.filter { tx in
            if let transactionId {
                return tx.id == transactionId
            }
            if let start = window.start, tx.date < start { return false }
            return tx.date <= cappedEnd
        }

        if let transactionId, currentWindowTransactions.isEmpty {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "not_found",
                    "domain": "finance",
                    "requested_transaction_id": transactionId.uuidString,
                    "receipt_scope_resolved": "single_receipt",
                    "has_receipt_line_items": false,
                    "receipt_coverage": [
                        "total_expense_transactions": 0,
                        "transactions_with_line_items": 0,
                        "transactions_without_line_items": 0,
                        "disclaimer": "未找到该笔账单（可能已被删除或不在当前账本中），未合并其他账单。",
                    ],
                    "message": "未找到指定的单笔小票或账单，没有合并其他账单。",
                ])
            )
        }

        // 模型把「网购」这类说法放进分类参数、账本里没有同名分类（含父级 / 商品分类）时，
        // 这个词按关键词（备注 / 标签 / 项目）匹配，而不是查空
        var keyword = keyword
        var category = category
        if let categoryTerm = category, !categoryTerm.isEmpty, keyword == nil, transactionId == nil, itemKeyword == nil,
           !currentWindowTransactions.contains(where: { Self.matchesCategoryTerm($0, lowerTerm: categoryTerm.lowercased(), categoryNamesByID: dataset.categoryNamesByID) }) {
            keyword = categoryTerm
            category = nil
        }

        let lowerKw = keyword?.lowercased()
        let lowerAccountRaw = account?.lowercased()
        let lowerCategory = category?.lowercased()
        let excludeTerms = Self.parseExcludeTerms(excludeKeyword)

        // 若模型偶发将商店/商家名（如「山姆」）误填进 account，且账本中无任何匹配账户或项目时，自动回落为商家筛选
        let accountMatchesAnyRealAccountOrProject: Bool = {
            guard let lowerAccountRaw, !lowerAccountRaw.isEmpty else { return false }
            let accHit = dataset.accounts.contains { $0.name.lowercased().contains(lowerAccountRaw) }
            let projHit = dataset.projects.contains { $0.name.lowercased().contains(lowerAccountRaw) }
            return accHit || projHit
        }()
        let shouldFallbackAccountToMerchant = (merchant == nil && account != nil && !accountMatchesAnyRealAccountOrProject)
        let effectiveMerchant = shouldFallbackAccountToMerchant ? account : merchant
        let lowerAccount = shouldFallbackAccountToMerchant ? nil : lowerAccountRaw

        var excludedTransactions: [ChatAgentTransactionSnapshot] = []
        // 筛选条件抽成局部函数：主窗口与对比期复用同一套条件（继承的是条件，不是上一轮的数字）
        func applyFilters(_ tx: ChatAgentTransactionSnapshot, excluded: inout [ChatAgentTransactionSnapshot]) -> Bool {
            if let transactionId {
                return tx.id == transactionId
            }
            if let lowerKw, !lowerKw.isEmpty, !Self.transactionMatches(tx, lowerKeyword: lowerKw) {
                return false
            }
            if let effectiveMerchant, !effectiveMerchant.isEmpty {
                let hay = [tx.receiptMeta?.merchant, tx.note, tx.remark].compactMap { $0 }
                if !hay.contains(where: { ReceiptMerchantNormalizer.merchantMatches(text: $0, query: effectiveMerchant) }) {
                    return false
                }
            }
            if let lowerAccount, !lowerAccount.isEmpty {
                let hay = [tx.accountName, tx.projectName].compactMap { $0?.lowercased() }
                if !hay.contains(where: { $0.contains(lowerAccount) }) { return false }
            }
            if let lowerCategory, !lowerCategory.isEmpty,
               !Self.matchesCategoryTerm(tx, lowerTerm: lowerCategory, categoryNamesByID: dataset.categoryNamesByID) {
                return false
            }
            if let itemKeyword, !itemKeyword.isEmpty {
                let matchesItem: Bool
                if !tx.lineItems.isEmpty {
                    matchesItem = tx.lineItems.contains { item in
                        let ledgerItem = ReceiptLedgerItem.make(
                            from: item,
                            fallbackMerchant: tx.receiptMeta?.merchant ?? tx.note,
                            categoryNamesByID: dataset.categoryNamesByID
                        )
                        return ReceiptItemIdentityMatcher.matchesKeyword(ledgerItem, keyword: itemKeyword, aliases: dataset.itemAliases)
                    }
                } else {
                    // 兜底历史老账单与手动/语音记账（无小账明细时，按备注/标签精确包含匹配物品词及别名，不从纯商户名瞎猜）
                    let lowerItemKw = itemKeyword.lowercased()
                    let aliasTarget = dataset.itemAliases[lowerItemKw]?.lowercased()
                    let hay = [tx.note, tx.remark].compactMap { $0?.lowercased() } + tx.tags.map { $0.lowercased() }
                    matchesItem = hay.contains { text in
                        text.contains(lowerItemKw) || (aliasTarget.map { text.contains($0) } ?? false)
                    }
                }
                if !matchesItem { return false }
            }
            if !excludeTerms.isEmpty,
               excludeTerms.contains(where: { Self.transactionMatches(tx, lowerKeyword: $0) }) {
                excluded.append(tx)
                return false
            }
            return true
        }
        var filteredTransactions = currentWindowTransactions
            .filter { applyFilters($0, excluded: &excludedTransactions) }
            .sorted { $0.date > $1.date }

        // ===== 对象归属证据分级（2026-12-27 财务可信度专项）=====
        // 关键词是「对象标签」时，只有明确绑定该标签的消费才计入对象合计；
        // 备注里提到名字的、只是同分类未标注的，单独列出，不混进对象小计。
        var objectAttribution: FinanceFactCalculator.ObjectAttribution?
        var objectConfirmedIDs: Set<UUID>?
        if let keyword, !keyword.isEmpty, dataset.objectTagNames.contains(keyword), transactionId == nil {
            let windowFactByID = Dictionary(dataset.financeFacts.expenses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let windowFactRows = currentWindowTransactions.filter(\.isExpense).compactMap { windowFactByID[$0.id] }
            let attribution = FinanceFactCalculator.attribute(
                expenses: windowFactRows,
                objectName: keyword,
                objectTagNames: dataset.objectTagNames
            )
            let confirmedIDs = Set(attribution.confirmed.map(\.id))
            filteredTransactions = filteredTransactions.filter { !$0.isExpense || confirmedIDs.contains($0.id) }
            objectAttribution = attribution
            objectConfirmedIDs = confirmedIDs
        }

        let matchedAccounts = dataset.accounts.filter { acc in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return acc.name.lowercased().contains(lowerKw)
                || acc.typeLabel.lowercased().contains(lowerKw)
                || (acc.notes?.lowercased().contains(lowerKw) == true)
        }

        let matchedProjects = dataset.projects.filter { proj in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return proj.name.lowercased().contains(lowerKw)
                || (proj.note?.lowercased().contains(lowerKw) == true)
        }

        let expenseItems = filteredTransactions.filter(\.isExpense)
        let refundItems = filteredTransactions.filter(\.isRefund)
        let incomeItems = filteredTransactions.filter(\.isIncome)

        // 单票指代（receipt_scope == "single"）且未传 transaction_id 时，若命中多张支出账单：
        // 严禁默认合并！返回候选列表让用户先选定具体哪一张。
        let resolvedReceiptScope: String
        var resolvedTxId: UUID? = transactionId
        if let transactionId {
            resolvedReceiptScope = "single_receipt"
            resolvedTxId = transactionId
        } else if receiptScope == "single" && expenseItems.count > 1 {
            let timeFmt = DateFormatter()
            timeFmt.dateFormat = "HH:mm"
            let candidates: [[String: Any]] = expenseItems.prefix(12).map { tx in
                let netAmt = Self.round2(max(0.0, tx.amount - tx.refundedAmount))
                let merchantName = ReceiptPrivacySanitizer.sanitizeText(tx.receiptMeta?.merchant ?? tx.note) ?? tx.categoryName
                var c: [String: Any] = [
                    "transaction_id": tx.id.uuidString,
                    "date": Self.fullDateFormatter.string(from: tx.date),
                    "time": timeFmt.string(from: tx.date),
                    "merchant": merchantName,
                    "category": tx.categoryName,
                    "net_amount": netAmt,
                    "has_line_items": !tx.lineItems.isEmpty,
                    "line_item_count": tx.lineItems.count,
                ]
                if let acc = tx.accountName, !acc.isEmpty { c["account"] = acc }
                if let proj = tx.projectName, !proj.isEmpty { c["project"] = proj }
                if !tx.lineItems.isEmpty {
                    let preview = tx.lineItems
                        .sorted { $0.paidAmount > $1.paidAmount }
                        .prefix(3)
                        .map { ReceiptPrivacySanitizer.sanitizeItemName($0.normalizedName) }
                    c["top_items_preview"] = preview
                }
                return c
            }
            let refs: [ChatAgentReceiptRef] = expenseItems.prefix(12).map { tx in
                ChatAgentReceiptRef(
                    transactionId: tx.id.uuidString,
                    date: Self.fullDateFormatter.string(from: tx.date),
                    time: timeFmt.string(from: tx.date),
                    merchant: ReceiptPrivacySanitizer.sanitizeText(tx.receiptMeta?.merchant ?? tx.note) ?? tx.categoryName,
                    account: tx.accountName,
                    amount: Self.round2(max(0.0, tx.amount - tx.refundedAmount)),
                    lineItemCount: tx.lineItems.count
                )
            }
            receiptContextState.recentReceipts = refs
            receiptContextState.lockedTransactionId = nil
            if let effectiveMerchant, !effectiveMerchant.isEmpty {
                receiptContextState.lastMerchant = effectiveMerchant
            }
            if let itemKeyword { receiptContextState.lastItemKeyword = itemKeyword }
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "needs_disambiguation",
                    "domain": "finance",
                    "needs_receipt_disambiguation": true,
                    "receipt_scope_resolved": "ambiguous_single_receipt",
                    "candidate_count": expenseItems.count,
                    "candidate_receipts": candidates,
                    "message": "命中了 \(expenseItems.count) 张符合条件的账单，为避免混算，已暂不合并。请向用户列出候选（时间、金额、账户、是否有明细）让用户选定具体哪一张，下一轮传对应的 transaction_id。",
                ]),
                receiptContextUpdate: receiptContextState
            )
        } else if receiptScope == "single" && expenseItems.count == 1 {
            resolvedReceiptScope = "single_receipt"
            resolvedTxId = expenseItems[0].id
        } else {
            resolvedReceiptScope = "multi_receipt"
        }
        // ===== 财务事实：全部金额走统一真源（Decimal · 退款按原单归集 · 同一快照派生全部指标）=====
        // 2026-12-27 财务可信度专项。此前总额扣退款、分类与占比却按原价算、笔数含全退、卡片行显示原价。
        let factByID = Dictionary(dataset.financeFacts.expenses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let incomeFactByID = Dictionary(dataset.financeFacts.incomes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let factRows: [FinanceFactExpense] = expenseItems.compactMap { factByID[$0.id] }
        let incomeRows: [FinanceFactIncome] = incomeItems.compactMap { incomeFactByID[$0.id] }
        // 账单行与事实行必须一一对应；对不上说明快照不一致，阻断全部金额结论而不是猜
        guard factRows.count == expenseItems.count, incomeRows.count == incomeItems.count else {
            return Self.financeIntegrityFailureOutput
        }
        let metrics = FinanceFactCalculator.metrics(expenses: factRows, incomes: incomeRows)
        guard FinanceFactCalculator.verify(expenses: factRows, metrics: metrics).isEmpty else {
            return Self.financeIntegrityFailureOutput
        }
        let grossExpense = metrics.grossExpense
        let totalRefund = metrics.refundedTotal
        let totalExpense = metrics.netExpense
        let totalIncome = metrics.incomeTotal
        let expenseCount = metrics.consumptionCount

        // 落在本窗口、原单在窗口外（如上月）的退款：归回原消费期，不扣本期支出——单独说明给模型
        let expenseIDSet = Set(expenseItems.map(\.id))
        let crossPeriodRefunds = refundItems.filter { tx in
            guard let originalID = tx.refundOfTransactionId else { return false }
            return !expenseIDSet.contains(originalID)
        }
        let crossPeriodRefundTotal = crossPeriodRefunds.reduce(Decimal(0)) { $0 + Decimal(string: String(format: "%.2f", $1.amount))! }

        // 被排除词剔除的部分同样按净额统计
        let excludedExpenseItems = excludedTransactions.filter(\.isExpense)
        let excludedMetrics = FinanceFactCalculator.metrics(
            expenses: excludedExpenseItems.compactMap { factByID[$0.id] }
        )
        let excludedExpenseTotal = excludedMetrics.netExpense

        // 确定性日均支出：基于时间窗真实天数（如 10 月 = 31 天；当月截至今）
        let windowDays: Int = {
            guard let start = window.start else { return 0 }
            let startDay = calendar.startOfDay(for: start)
            let endDay = calendar.startOfDay(for: cappedEnd)
            let diff = calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0
            return max(1, diff + 1)
        }()
        let dailyAvgExpense = FinanceFactCalculator.average(of: totalExpense, count: windowDays) ?? 0

        // 分类汇总：按实付（净额）与有效消费笔数；占比分母 = 本范围净支出，分母为 0 不报比例
        let categoryBreakdownJSON: [[String: Any]] = metrics.categories.map { slice in
            [
                "category": slice.name,
                "amount": Self.jsonNumber(slice.netAmount),
                "count": slice.consumptionCount,
                "ratio_percent": slice.ratioPercent.map(Self.jsonNumber) ?? NSNull(),
            ] as [String: Any]
        }

        // 同期对比（compare_scope）：两边同一套筛选条件、同一份快照，方向与幅度由程序判定
        var baselineMetrics: FinanceFactCalculator.Metrics?
        var baselineExpenseRows: [FinanceFactExpense] = []
        var periodComparison: FinanceFactCalculator.Comparison?
        var baselineScopeText = ""
        if let compareWindow, let compareStart = compareWindow.start, resolvedTxId == nil {
            let compareEnd = min(compareWindow.end, now)
            var baselineExcluded: [ChatAgentTransactionSnapshot] = []
            baselineExpenseRows = dataset.transactions
                .filter { $0.date >= compareStart && $0.date <= compareEnd }
                .filter { applyFilters($0, excluded: &baselineExcluded) }
                .filter(\.isExpense)
                .compactMap { factByID[$0.id] }
            if let objectConfirmedIDs {
                baselineExpenseRows = baselineExpenseRows.filter { objectConfirmedIDs.contains($0.id) }
            }
            baselineMetrics = FinanceFactCalculator.metrics(expenses: baselineExpenseRows)
            periodComparison = FinanceFactCalculator.compare(current: totalExpense, baseline: baselineMetrics!.netExpense)
            baselineScopeText = ChatAgentFinanceCaption.scopeText(
                label: compareWindow.label, start: compareStart, end: compareEnd, asOf: now, calendar: calendar
            )
        }

        let dateFmt = Self.shortDateFormatter
        let isIncomeFocus = factRows.isEmpty && !incomeRows.isEmpty
        let displayTransactions = isIncomeFocus ? incomeItems : expenseItems
        let cardLimit = 12
        let cardItems: [TaskQueryCardItem] = displayTransactions
            .prefix(cardLimit)
            .map { tx in
                let fallbackTitle = isIncomeFocus ? "收入" : "支出"
                let title = Self.clip(tx.note, max: 32) ?? tx.categoryName
                var subParts: [String] = [dateFmt.string(from: tx.date)]
                if let fact = factByID[tx.id], fact.refundedAmount > 0 {
                    subParts.append("已退 ¥\(FinanceFactMoney.fixed2(fact.refundedAmount))")
                }
                subParts.append(tx.categoryName)
                if let account = tx.accountName, !account.isEmpty { subParts.append(account) }
                if let project = tx.projectName, !project.isEmpty { subParts.append("项目:\(project)") }
                if tx.lineItems.count >= 2 { subParts.append("含 \(tx.lineItems.count) 件商品") }
                if !tx.tags.isEmpty { subParts.append(tx.tags.prefix(2).joined(separator: "/")) }
                // 卡片行金额 = 实付（已扣除累计退款），不再是原价
                let amountText: String
                if let fact = factByID[tx.id] {
                    amountText = "¥\(FinanceFactMoney.fixed2(fact.netAmount))"
                } else if let income = incomeFactByID[tx.id] {
                    amountText = "¥\(FinanceFactMoney.fixed2(income.amount))"
                } else {
                    amountText = "¥\(String(format: "%.2f", tx.amount))"
                }
                return TaskQueryCardItem(
                    id: tx.id.uuidString,
                    entityID: tx.id.uuidString,
                    kind: .transaction,
                    title: title.isEmpty ? fallbackTitle : title,
                    timeText: amountText,
                    isImportant: false,
                    reminderText: nil,
                    isCompleted: false,
                    isOverdue: false,
                    subtitleTag: subParts.joined(separator: " · ")
                )
            }

        let titlePrefix = (keyword != nil) ? "\(window.label)「\(keyword!)」" : window.label
        let excludeSuffix = (excludeKeyword != nil && !excludedExpenseItems.isEmpty)
            ? "（已剔除「\(excludeKeyword!)」\(excludedExpenseItems.count) 笔）"
            : ""
        let heroAmountText = FinanceFactMoney.compact2(isIncomeFocus ? totalIncome : totalExpense)
        let heroUnitCount = isIncomeFocus ? incomeRows.count : expenseCount
        let kindLabel = isIncomeFocus ? "收入" : "支出"

        // ===== 程序陈述：范围、笔数、原价、退款、实付，全部由事实包生成 =====
        let scopeText = ChatAgentFinanceCaption.scopeText(
            label: window.label, start: window.start, end: cappedEnd, asOf: now, calendar: calendar
        )
        // 查询主体：分类 / 对象 / 商品 / 关键词。范围级数字（总额、退款、笔数…）都属于它，
        // 正文把这些数字安到别的主体头上会被出口核验拦下
        let captionFilter = keyword ?? category ?? itemKeyword
        var programCaption: String
        if isIncomeFocus {
            let incomeTotal = incomeRows.reduce(Decimal(0)) { $0 + $1.amount }
            programCaption = "\(scopeText)\(captionFilter.map { "「\($0)」" } ?? "")收入共 \(incomeRows.count) 笔，合计 ¥\(FinanceFactMoney.grouped(incomeTotal))。"
        } else {
            programCaption = ChatAgentFinanceCaption.summary(
                scopeText: scopeText, filterText: captionFilter, metrics: metrics,
                dailyAverage: FinanceFactCalculator.average(of: totalExpense, count: windowDays)
            )
        }
        if let periodComparison, baselineMetrics != nil {
            programCaption += " " + ChatAgentFinanceCaption.comparison(periodComparison, baselineText: baselineScopeText)
        }
        if let objectAttribution, let keyword {
            programCaption += " " + ChatAgentFinanceCaption.objectAttribution(objectName: keyword, attribution: objectAttribution)
        }
        var caveats: [String] = []
        let orphanRefundsInWindow = dataset.financeFacts.orphanRefunds
            .filter { refund in
                guard let start = window.start else { return true }
                return refund.date >= start && refund.date <= cappedEnd
            }
        if !orphanRefundsInWindow.isEmpty {
            let orphanTotal = orphanRefundsInWindow.reduce(Decimal(0)) { $0 + $1.amount }
            let text = "有 \(orphanRefundsInWindow.count) 笔退款（¥\(FinanceFactMoney.grouped(orphanTotal))）的原消费已不在账本里，未计入本期支出。"
            caveats.append(text)
            programCaption += text
        }
        if !excludedExpenseItems.isEmpty {
            programCaption += "已剔除「\(excludeKeyword ?? "")」\(excludedExpenseItems.count) 笔 ¥\(FinanceFactMoney.grouped(excludedExpenseTotal))。"
        }
        // 用户原话在要明细时，无论模型把 query_mode 传成什么，都按明细模式处理（正文只留无数字叙述）
        let isListMode = queryMode == "list" || ChatAgentFinanceScopeContinuity.requestsList(currentUserInput ?? "")
        if isListMode, !displayTransactions.isEmpty {
            programCaption += " 明细按时间从新到旧列在下方，已扣除退款。"
        }

        // 仅在查到真实账单明细时展示默认纸面卡，查无数据时不贴空卡
        let paperCard: TaskQueryCardPayload? = cardItems.isEmpty ? nil : TaskQueryCardPayload(
            kicker: dataset.budgetSummary != nil ? "财务与预算 · 截至今天" : "财务轻查询 · 截至今天",
            title: "\(titlePrefix)\(kindLabel)\(excludeKeyword != nil ? "（已剔除\(excludeKeyword!)）" : "")",
            heroValue: "¥\(heroAmountText)",
            heroUnit: "\(heroUnitCount) 笔",
            heroAccent: (isIncomeFocus ? totalIncome : totalExpense) > 0,
            progressRatio: dataset.budgetSummary?.progressRatio,
            sections: [
                TaskQueryCardSection(
                    id: "finance-recent",
                    title: "近期明细",
                    countText: "\(displayTransactions.count) 笔",
                    items: cardItems
                ),
            ],
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: programCaption,
            groupVoiceLabel: "\(titlePrefix)账单",
            financeDetail: ChatAgentFinanceCardDetail(
                orderedTransactionIDs: displayTransactions.prefix(ChatAgentFinanceCardDetail.maxOrderedTransactionIDs).map { $0.id.uuidString },
                totalCount: displayTransactions.count,
                scopeText: scopeText,
                asOfDayText: ChatAgentFinanceCaption.asOfDayText(now, calendar: calendar),
                isListMode: isListMode
            )
        )

        // 模型拿到的逐行数据按用途收紧：
        // - 单票回查 / 购物小账分析 / 关键词检索：保留完整行（含备注、项目、对象、商品明细），
        //   这些数字全部登记为已核验事实，正文复述必须精确一致；
        // - 明细请求（list）：不给任何行——明细由客户端按事实包原样渲染，模型无从复述更无从编造；
        // - 其余汇总类：只给实付最高的 5 行（无 transaction_id），供模型做定性解释。
        let needsFullRows = resolvedTxId != nil || analysisFocus != nil || queryMode == "search"
        let transactionsJSON: [[String: Any]]
        if needsFullRows {
            transactionsJSON = filteredTransactions.prefix(20).map { tx in
                Self.serializeTransaction(
                    tx,
                    objectTagNames: dataset.objectTagNames,
                    categoryNamesByID: dataset.categoryNamesByID
                )
            }
        } else if queryMode == "list" || ChatAgentFinanceScopeContinuity.requestsList(currentUserInput ?? "") {
            transactionsJSON = []
        } else if isIncomeFocus {
            transactionsJSON = incomeRows.sorted { $0.amount > $1.amount }.prefix(5).map { income in
                var dict: [String: Any] = [
                    "date": Self.fullDateFormatter.string(from: income.date),
                    "type": "收入",
                    "category": income.categoryName,
                    "amount": Self.jsonNumber(income.amount),
                ]
                if let note = Self.clip(ReceiptPrivacySanitizer.sanitizeText(income.note), max: 40) { dict["note"] = note }
                return dict
            }
        } else {
            let topRows = FinanceFactCalculator.page(factRows, sort: .largestNetFirst, offset: 0, limit: 5).rows
            transactionsJSON = topRows.map { fact in
                var dict: [String: Any] = [
                    "date": Self.fullDateFormatter.string(from: fact.date),
                    "type": "支出",
                    "category": fact.displayCategory,
                    "net_amount": Self.jsonNumber(fact.netAmount),
                ]
                if let note = Self.clip(ReceiptPrivacySanitizer.sanitizeText(fact.note), max: 40) { dict["note"] = note }
                if fact.refundedAmount > 0 {
                    dict["gross_amount"] = Self.jsonNumber(fact.amount)
                    dict["refunded_amount"] = Self.jsonNumber(fact.refundedAmount)
                }
                return dict
            }
        }
        let accountsJSON: [[String: Any]] = matchedAccounts.prefix(10).map { acc in
            var dict: [String: Any] = [
                "name": acc.name,
                "type": acc.typeLabel,
                "balance": Self.round2(acc.balance),
                "is_default": acc.isDefault,
            ]
            if let notes = Self.clip(acc.notes, max: 80) {
                dict["notes"] = notes
            }
            return dict
        }
        let projectsJSON: [[String: Any]] = matchedProjects.prefix(8).map { proj in
            var dict: [String: Any] = [
                "name": proj.name,
                "status": proj.statusLabel,
                "total_expense": Self.round2(proj.totalExpense),
                "total_income": Self.round2(proj.totalIncome),
            ]
            if let budget = proj.budgetAmount { dict["budget"] = Self.round2(budget) }
            if let note = Self.clip(proj.note, max: 80) { dict["note"] = note }
            return dict
        }

        // 购物小账统一确定性分析（与深度分析共用 ReceiptLineItemAnalyticsEngine）。
        // 这部分是纯计算，且随窗口行数线性增长（几万行时要几百毫秒）——放到后台线程算，不占主线程
        let receiptSource = (resolvedTxId != nil) ? expenseItems : currentWindowTransactions
        let receiptCategoryNames = dataset.categoryNamesByID
        let receiptAliases = dataset.itemAliases
        let receiptFilter = ReceiptQueryFilter(
            startDate: resolvedTxId != nil ? nil : window.start,
            endDate: resolvedTxId != nil ? nil : cappedEnd,
            transactionId: resolvedTxId,
            merchantKeyword: resolvedTxId != nil ? nil : effectiveMerchant,
            accountOrProjectKeyword: resolvedTxId != nil ? nil : (shouldFallbackAccountToMerchant ? nil : account),
            categoryKeyword: resolvedTxId != nil ? nil : category,
            itemKeyword: itemKeyword,
            generalKeyword: resolvedTxId != nil ? nil : keyword,
            excludeKeywords: resolvedTxId != nil ? [] : excludeTerms
        )
        let (currentLedgerTxs, receiptQueryResult) = await Task.detached(priority: .userInitiated) {
            () -> ([ReceiptLedgerTransaction], ReceiptQueryResult) in
            let ledger = Self.buildReceiptLedgerTransactions(from: receiptSource, categoryNamesByID: receiptCategoryNames)
            let result = ReceiptLineItemAnalyticsEngine.queryReceipts(
                transactions: ledger, filter: receiptFilter, aliases: receiptAliases
            )
            return (ledger, result)
        }.value
        let hasAnyReceiptData = receiptQueryResult.coverage.transactionsWithLineItems > 0
        var receiptAnalyticsJSON: [String: Any]? = nil
        var receiptAutoSummaryJSON: [String: Any]? = nil
        var fulfilledReminderMatches: [FulfilledReplenishmentMatch] = []
        let effectiveItemKw = itemKeyword ?? ((analysisFocus == "item_frequency" || analysisFocus == "item_price" || analysisFocus == "item_replenishment") ? keyword : nil)

        if let focus = analysisFocus {
            var payload: [String: Any] = ["focus": focus]
            switch focus {
            case "receipt_items":
                payload["receipts"] = receiptQueryResult.receipts.prefix(20).map(Self.serializeTraceableReceipt)
                if let resolvedTxId {
                    let singleStructFilter = ReceiptQueryFilter(transactionId: resolvedTxId)
                    let singleStructure = ReceiptLineItemAnalyticsEngine.analyzeStructure(
                        currentTransactions: currentLedgerTxs,
                        filter: singleStructFilter,
                        aliases: dataset.itemAliases,
                        topN: topN,
                        calendar: calendar
                    )
                    payload["structure"] = Self.serializeStructure(singleStructure)
                }
            case "item_frequency":
                if let kw = effectiveItemKw {
                    let freqFilter = ReceiptQueryFilter(
                        startDate: window.start,
                        endDate: cappedEnd,
                        merchantKeyword: effectiveMerchant,
                        accountOrProjectKeyword: shouldFallbackAccountToMerchant ? nil : account,
                        categoryKeyword: category,
                        excludeKeywords: excludeTerms
                    )
                    let freq = ReceiptLineItemAnalyticsEngine.analyzeFrequency(
                        transactions: currentLedgerTxs,
                        filter: freqFilter,
                        itemKeyword: kw,
                        aliases: dataset.itemAliases,
                        calendar: calendar
                    )
                    payload["frequency"] = Self.serializeFrequency(freq)
                    receiptContextState.lastItemKeyword = kw
                }
            case "item_price":
                if let kw = effectiveItemKw {
                    let priceFilter = ReceiptQueryFilter(
                        startDate: window.start,
                        endDate: cappedEnd,
                        merchantKeyword: merchant,
                        accountOrProjectKeyword: account,
                        categoryKeyword: category,
                        excludeKeywords: excludeTerms
                    )
                    let price = ReceiptLineItemAnalyticsEngine.analyzePriceHistory(
                        transactions: currentLedgerTxs,
                        filter: priceFilter,
                        itemKeyword: kw,
                        aliases: dataset.itemAliases
                    )
                    payload["price_history"] = Self.serializePriceHistory(price)
                }
            case "item_structure":
                let prevLedgerTxs: [ReceiptLedgerTransaction]? = (resolvedTxId != nil) ? nil : compareWindow.map { cw in
                    let prevTxs = dataset.transactions.filter { tx in
                        if let s = cw.start, tx.date < s { return false }
                        return tx.date <= min(cw.end, now)
                    }
                    return Self.buildReceiptLedgerTransactions(
                        from: prevTxs,
                        categoryNamesByID: dataset.categoryNamesByID
                    )
                }
                let structFilter = ReceiptQueryFilter(
                    startDate: resolvedTxId != nil ? nil : window.start,
                    endDate: resolvedTxId != nil ? nil : cappedEnd,
                    transactionId: resolvedTxId,
                    merchantKeyword: resolvedTxId != nil ? nil : merchant,
                    accountOrProjectKeyword: resolvedTxId != nil ? nil : account,
                    categoryKeyword: resolvedTxId != nil ? nil : category,
                    excludeKeywords: resolvedTxId != nil ? [] : excludeTerms
                )
                let structure = ReceiptLineItemAnalyticsEngine.analyzeStructure(
                    currentTransactions: currentLedgerTxs,
                    previousTransactions: prevLedgerTxs,
                    filter: structFilter,
                    aliases: dataset.itemAliases,
                    topN: topN,
                    calendar: calendar
                )
                payload["structure"] = Self.serializeStructure(structure)
            case "item_replenishment":
                if let kw = effectiveItemKw {
                    let freqFilter = ReceiptQueryFilter(
                        startDate: window.start,
                        endDate: cappedEnd,
                        merchantKeyword: merchant,
                        accountOrProjectKeyword: account,
                        categoryKeyword: category,
                        excludeKeywords: excludeTerms
                    )
                    let freq = ReceiptLineItemAnalyticsEngine.analyzeFrequency(
                        transactions: currentLedgerTxs,
                        filter: freqFilter,
                        itemKeyword: kw,
                        aliases: dataset.itemAliases,
                        calendar: calendar
                    )
                    let suggestion = ReceiptLineItemAnalyticsEngine.suggestReplenishment(
                        frequency: freq,
                        now: now,
                        calendar: calendar
                    )
                    payload["frequency"] = Self.serializeFrequency(freq)
                    payload["replenishment"] = Self.serializeReplenishment(suggestion)
                    // 标记本轮已提供补货建议，拦住同轮内模型擅自自动创建提醒
                    replenishmentSuggestionOfferedInTurn = true
                    if suggestion.canSuggestDefaultDate, let suggestedDate = suggestion.suggestedRestockDate {
                        let normalizedDate = ReceiptReplenishmentReminderService.applyingDefaultDaytimeIfNeeded(
                            suggestedDate,
                            hasExplicitClockTime: false,
                            calendar: calendar
                        ).date
                        let itemKey = ReceiptReplenishmentReminderService.normalizedItemKey(for: kw, aliases: dataset.itemAliases)
                        receiptContextState.pendingReplenishmentProposal = PendingReplenishmentProposal(
                            operation: .create,
                            itemName: kw,
                            normalizedItemKey: itemKey,
                            proposedDueDate: normalizedDate,
                            hasExplicitClockTime: false,
                            offeredInTurnId: turnId,
                            offeredAt: now
                        )
                    }
                    receiptContextState.lastItemKeyword = kw
                }
            default:
                break
            }
            receiptAnalyticsJSON = payload
        } else if hasAnyReceiptData {
            // 普通财务查询即使模型未显式传 analysis_focus，也自动附带确定性摘要，杜绝手工数截断前 20 笔
            var autoSummary: [String: Any] = [
                "note": "以下为全量确定性统计摘要，请直接采用，勿自行累加前 20 笔截断列表。",
            ]
            if let kw = itemKeyword ?? keyword, !kw.isEmpty {
                let freqFilter = ReceiptQueryFilter(
                    startDate: window.start,
                    endDate: cappedEnd,
                    merchantKeyword: merchant,
                    accountOrProjectKeyword: account,
                    categoryKeyword: category,
                    excludeKeywords: excludeTerms
                )
                let freqAliases = dataset.itemAliases
                let freq = await Task.detached(priority: .userInitiated) {
                    ReceiptLineItemAnalyticsEngine.analyzeFrequency(
                        transactions: currentLedgerTxs, filter: freqFilter, itemKeyword: kw, aliases: freqAliases, calendar: calendar
                    )
                }.value
                if freq.purchaseCount > 0 {
                    autoSummary["matched_item_frequency"] = [
                        "keyword": freq.keyword,
                        "purchase_count": freq.purchaseCount,
                        "purchase_day_count": freq.purchaseDayCount,
                        "total_quantity": freq.totalQuantity,
                        "total_paid": freq.totalPaid,
                        "median_interval_days": freq.medianIntervalDays as Any,
                    ]
                }
            }
            let structFilter = ReceiptQueryFilter(
                startDate: resolvedTxId != nil ? nil : window.start,
                endDate: resolvedTxId != nil ? nil : cappedEnd,
                transactionId: resolvedTxId,
                merchantKeyword: resolvedTxId != nil ? nil : merchant,
                accountOrProjectKeyword: resolvedTxId != nil ? nil : account,
                categoryKeyword: resolvedTxId != nil ? nil : category,
                excludeKeywords: resolvedTxId != nil ? [] : excludeTerms
            )
            let structAliases = dataset.itemAliases
            let autoStruct = await Task.detached(priority: .userInitiated) {
                ReceiptLineItemAnalyticsEngine.analyzeStructure(
                    currentTransactions: currentLedgerTxs, filter: structFilter, aliases: structAliases, topN: 5, calendar: calendar
                )
            }.value
            if !autoStruct.topItems.isEmpty {
                autoSummary["top_items"] = autoStruct.topItems.map { entry -> [String: Any] in
                    [
                        "name": entry.displayTitle,
                        "total_paid": entry.totalPaid,
                        "purchase_count": entry.purchaseCount,
                        "share_of_scoped_expense_percent": entry.shareOfScopedExpensePercent,
                    ]
                }
                autoSummary["top3_paid_total"] = autoStruct.top3PaidTotal
                autoSummary["top3_share_of_scoped_expense_percent"] = autoStruct.top3ShareOfScopedExpensePercent
                if autoStruct.excludedAncillaryCount > 0 {
                    autoSummary["excluded_ancillary_count"] = autoStruct.excludedAncillaryCount
                    autoSummary["excluded_ancillary_paid"] = autoStruct.excludedAncillaryPaid
                }
            }
            receiptAutoSummaryJSON = autoSummary
        }

        // 若近期已买过新货但仍存在活跃补货提醒，仅在明确查询补货或明细时提示用户选择完成或顺延
        if analysisFocus == "item_replenishment" || analysisFocus == "receipt_items" {
            let recentPurchasedNames: [String] = {
                if let kw = effectiveItemKw, !kw.isEmpty { return [kw] }
                let names = receiptQueryResult.receipts.flatMap { $0.lineItems.filter { !$0.isAncillaryFee }.map(\.name) }
                return Array(Set(names)).prefix(20).map { $0 }
            }()
            if !recentPurchasedNames.isEmpty {
                if let checker = fulfilledReminderChecker {
                    fulfilledReminderMatches = await checker(recentPurchasedNames, now, dataset.itemAliases)
                } else if dataProvider is LiveChatAgentLifeDataProvider,
                          (dataProvider as? LiveChatAgentLifeDataProvider) === LiveChatAgentLifeDataProvider.shared {
                    fulfilledReminderMatches = await MainActor.run {
                        ReceiptReplenishmentReminderService.detectFulfilledReminders(
                            forPurchasedItems: recentPurchasedNames,
                            purchasedAt: now,
                            aliases: dataset.itemAliases
                        )
                    }
                }
            }
        }
        // 若检测到活跃旧提醒，登记 .completeOrRollover 待确认提案，绑定下一轮用户确认
        if let firstFulfilled = fulfilledReminderMatches.first,
           receiptContextState.pendingReplenishmentProposal?.operation != .create {
            receiptContextState.pendingReplenishmentProposal = PendingReplenishmentProposal(
                operation: .completeOrRollover,
                itemName: firstFulfilled.purchasedItemName,
                normalizedItemKey: firstFulfilled.existingReminder.itemKey,
                proposedDueDate: firstFulfilled.existingReminder.dueDate,
                hasExplicitClockTime: false,
                existingTaskId: firstFulfilled.existingReminder.taskId,
                offeredInTurnId: turnId,
                offeredAt: now
            )
            replenishmentSuggestionOfferedInTurn = true
        }

        // 更新跨轮/重启持久化上下文（单票引用、最近商品词与商家）
        let timeFmtForRef = DateFormatter()
        timeFmtForRef.dateFormat = "HH:mm"
        let receiptRefsToSave: [ChatAgentReceiptRef] = expenseItems.prefix(8).map { tx in
            ChatAgentReceiptRef(
                transactionId: tx.id.uuidString,
                date: Self.fullDateFormatter.string(from: tx.date),
                time: timeFmtForRef.string(from: tx.date),
                merchant: ReceiptPrivacySanitizer.sanitizeText(tx.receiptMeta?.merchant ?? tx.note) ?? tx.categoryName,
                account: tx.accountName,
                amount: Self.round2(max(0.0, tx.amount - tx.refundedAmount)),
                lineItemCount: tx.lineItems.count
            )
        }
        if !receiptRefsToSave.isEmpty {
            receiptContextState.recentReceipts = receiptRefsToSave
        }
        receiptContextState.lockedTransactionId = resolvedTxId?.uuidString
        if let kw = effectiveItemKw, !kw.isEmpty {
            receiptContextState.lastItemKeyword = kw
        }
        if let effectiveMerchant, !effectiveMerchant.isEmpty {
            receiptContextState.lastMerchant = effectiveMerchant
        }

        let isTrulyEmpty = filteredTransactions.isEmpty
            && (keyword != nil ? (matchedAccounts.isEmpty && matchedProjects.isEmpty) : dataset.accounts.isEmpty)

        var summaryDict: [String: Any] = [
            "status": "ok",
            "domain": "finance",
            "time_scope": timeScope,
            "scope_label": window.label,
            "query_mode": queryMode,
            "keyword": keyword ?? "",
            "exclude_keyword": excludeKeyword ?? "",
            "excluded_count": excludedExpenseItems.count,
            "excluded_expense_total": Self.jsonNumber(excludedExpenseTotal),
            "card_rendered": paperCard != nil,
            "expense_basis": "net_of_refunds",
            "expense_total": Self.jsonNumber(totalExpense),
            "gross_expense_total": Self.jsonNumber(grossExpense),
            "refund_total": Self.jsonNumber(totalRefund),
            "expense_count": expenseCount,
            "expense_record_count": metrics.recordCount,
            "fully_refunded_count": metrics.fullyRefundedCount,
            "refund_count": metrics.refundCount,
            "expense_avg": Self.jsonNumber(metrics.averageExpense ?? 0),
            "daily_avg_expense": Self.jsonNumber(dailyAvgExpense),
            "window_days": windowDays,
            "income_total": Self.jsonNumber(totalIncome),
            "income_count": incomeRows.count,
            "category_breakdown": categoryBreakdownJSON,
            "category_basis": "net_of_refunds",
            "transactions_total_count": isIncomeFocus ? incomeRows.count : factRows.count,
            "transactions_truncated": needsFullRows ? filteredTransactions.count > 20 : false,
            "detail_rendered_by_client": paperCard != nil,
            "is_empty": isTrulyEmpty,
            "transactions": transactionsJSON,
            "as_of": ChatAgentFinanceCaption.asOfDayText(now, calendar: calendar),
            "scope_text": scopeText,
            "program_statement": programCaption,
            "data_caveats": caveats,
            "has_receipt_line_items": hasAnyReceiptData,
            "receipt_coverage": Self.serializeCoverage(receiptQueryResult.coverage),
            "receipt_scope_resolved": resolvedReceiptScope,
        ]
        if let resolvedTxId {
            summaryDict["resolved_transaction_id"] = resolvedTxId.uuidString
        }
        if dataset.excludedReceiptCount > 0 {
            summaryDict["excluded_receipt_count"] = dataset.excludedReceiptCount
        }
        if !crossPeriodRefunds.isEmpty {
            summaryDict["cross_month_refunds_attributed_to_original_month"] = [
                "count": crossPeriodRefunds.count,
                "amount": Self.jsonNumber(crossPeriodRefundTotal),
                "note": "以上退款对应窗口外（如上月）的原消费，已按规则归回原消费月份，未重复扣减本期支出。",
            ]
        }
        if let periodComparison, let baselineMetrics {
            var comparisonJSON: [String: Any] = [
                "baseline_scope": compareScope ?? "",
                "baseline_net": Self.jsonNumber(baselineMetrics.netExpense),
                "baseline_count": baselineMetrics.consumptionCount,
                "delta": Self.jsonNumber(periodComparison.delta),
                "direction": periodComparison.direction.label,
            ]
            if let growth = periodComparison.growthPercent {
                comparisonJSON["growth_percent"] = Self.jsonNumber(growth)
            } else {
                comparisonJSON["growth_percent"] = NSNull()
                comparisonJSON["growth_note"] = "基期没有支出，只能说「新增」，不能说增长率。"
            }
            summaryDict["period_comparison"] = comparisonJSON
            // 分类级净额变化：方向由程序判定，模型只做定性解释
            let baselineByCategory = Dictionary(
                baselineMetrics.categories.compactMap { slice in slice.id.map { ($0, slice) } },
                uniquingKeysWith: { first, _ in first }
            )
            summaryDict["category_deltas"] = metrics.categories.map { slice -> [String: Any] in
                let baselineNet = slice.id.flatMap { baselineByCategory[$0]?.netAmount } ?? 0
                let delta = FinanceFactMoney.rounded(slice.netAmount - baselineNet)
                return [
                    "category": slice.name,
                    "current_net": Self.jsonNumber(slice.netAmount),
                    "baseline_net": Self.jsonNumber(baselineNet),
                    "delta": Self.jsonNumber(delta),
                    "direction": delta > 0 ? "up" : (delta < 0 ? "down" : "flat"),
                ]
            }
        }
        if let objectAttribution, let keyword {
            let sharedRows = objectAttribution.confirmed.filter { $0.evidence == .confirmedSharedTag }
            let shared = sharedRows.reduce(Decimal(0)) { $0 + $1.expense.netAmount }
            let mentionedTotal = objectAttribution.noteMentioned.reduce(Decimal(0)) { $0 + $1.expense.netAmount }
            let candidateTotal = objectAttribution.candidates.reduce(Decimal(0)) { $0 + $1.expense.netAmount }
            summaryDict["object_attribution"] = [
                "object": keyword,
                "confirmed_count": objectAttribution.confirmed.count,
                "confirmed_net_total": Self.jsonNumber(objectAttribution.confirmedNetTotal + shared),
                "shared_count": sharedRows.count,
                "note_mentioned_count": objectAttribution.noteMentioned.count,
                "note_mentioned_net_total": Self.jsonNumber(mentionedTotal),
                "candidate_count": objectAttribution.candidates.count,
                "candidate_net_total": Self.jsonNumber(candidateTotal),
                "note": "confirmed = 明确绑定对象标签的消费，是唯一计入对象合计的部分；note_mentioned = 备注明确提到名字但未加标签，单独列出；candidate = 仅同分类未标注，不是该对象的消费，不得计入或说成该对象的花销。",
            ] as [String: Any]
        }
        if let receiptAnalyticsJSON {
            summaryDict["receipt_analytics"] = receiptAnalyticsJSON
        }
        if let receiptAutoSummaryJSON {
            summaryDict["receipt_auto_summary"] = receiptAutoSummaryJSON
        }
        if !fulfilledReminderMatches.isEmpty {
            summaryDict["fulfilled_replenishment_reminders"] = fulfilledReminderMatches.map { m -> [String: Any] in
                [
                    "task_id": m.existingReminder.taskId.uuidString,
                    "title": m.existingReminder.title,
                    "purchased_item_name": m.purchasedItemName,
                    "due_date": m.existingReminder.dueDate.map(Self.fullDateFormatter.string(from:)) ?? "",
                    "prompt_message": m.promptMessage,
                ]
            }
        }
        if !accountsJSON.isEmpty {
            summaryDict["accounts"] = accountsJSON
            summaryDict["total_net_balance"] = Self.round2(dataset.accounts.reduce(0.0) { $0 + $1.balance })
        }
        if !projectsJSON.isEmpty {
            summaryDict["projects"] = projectsJSON
        }
        if let budget = dataset.budgetSummary {
            summaryDict["budget_limit"] = Self.round2(budget.limit)
            summaryDict["budget_remaining"] = Self.round2(budget.remaining)
            summaryDict["budget_exceeded"] = budget.remaining < 0
            summaryDict["budget_scope"] = budget.label
        } else if queryMode == "budget" {
            summaryDict["budget_configured"] = false
        }

        // ===== 已核验事实包：本轮程序算出的全部数字均带业务角色登记在册，正文只允许引用对应角色的数字 =====
        var factAccumulator = ChatAgentFinanceFactAccumulator()
        factAccumulator.add(.amount, metrics.grossExpense, subject: captionFilter, role: .gross)
        factAccumulator.add(.amount, metrics.refundedTotal, subject: captionFilter, role: .refund)
        factAccumulator.add(.amount, metrics.netExpense, subject: captionFilter, role: .net)
        factAccumulator.add(.amount, metrics.incomeTotal, subject: captionFilter, role: .income)
        factAccumulator.add(.amount, metrics.netBalance, subject: captionFilter, role: .balance)
        factAccumulator.add(.amount, -metrics.netBalance, subject: captionFilter, role: .balance)
        if let average = metrics.averageExpense { factAccumulator.add(.amount, average, subject: captionFilter, role: .dailyAverage) }
        if windowDays > 0, let daily = FinanceFactCalculator.average(of: totalExpense, count: windowDays) {
            factAccumulator.add(.amount, daily, subject: captionFilter, role: .dailyAverage)
        }
        factAccumulator.add(.count, Decimal(metrics.recordCount), subject: captionFilter)
        factAccumulator.add(.count, Decimal(metrics.consumptionCount), subject: captionFilter)
        factAccumulator.add(.count, Decimal(metrics.fullyRefundedCount), subject: captionFilter)
        factAccumulator.add(.count, Decimal(metrics.refundCount), subject: captionFilter)
        factAccumulator.add(.count, Decimal(incomeRows.count), subject: captionFilter)
        for slice in metrics.categories {
            factAccumulator.add(.amount, slice.netAmount, subject: slice.name, role: .net)
            factAccumulator.add(.amount, slice.grossAmount, subject: slice.name, role: .gross)
            factAccumulator.add(.count, Decimal(slice.consumptionCount), subject: slice.name)
            if let ratio = slice.ratioPercent { factAccumulator.add(.percent, ratio, subject: slice.name) }
        }
        // 父分类合计：「宠物」= 宠物医疗 + 宠物用品（叶子分类名里的「父/子」取父级）
        var parentTotals: [String: Decimal] = [:]
        var parentGrossTotals: [String: Decimal] = [:]
        for slice in metrics.categories {
            let parent = slice.name.components(separatedBy: "/").first ?? slice.name
            parentTotals[parent, default: 0] += slice.netAmount
            parentGrossTotals[parent, default: 0] += slice.grossAmount
        }
        for (parent, total) in parentTotals {
            factAccumulator.add(.amount, total, subject: parent, role: .net)
        }
        for (parent, gross) in parentGrossTotals {
            factAccumulator.add(.amount, gross, subject: parent, role: .gross)
        }
        // 「宠物和餐饮哪个多 / 多多少」：顶层分类两两之差（最多前 8 个分类，28 对）
        let rankedParents = parentTotals.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(8)
        for (i, a) in rankedParents.enumerated() {
            for b in rankedParents.dropFirst(i + 1) {
                factAccumulator.add(.amount, a.value - b.value, scope: .neutral, role: .delta)
            }
        }
        // 用户点名的两个对象 / 分类：程序直接算好实付与差额给模型引用（模型自己相减容易算错或说成约数）
        // 追问「多多少」沿用上一轮点名的两个；本轮原话点到恰好两个时以本轮为准
        let comparisonPair = comparisonSubjects ?? Self.namedComparisonSubjects(currentUserInput, dataset: dataset)
        var comparisonSubjectsForScope: [String] = []
        if let pair = comparisonPair, pair.count == 2 {
            func netOf(_ name: String) -> (found: Bool, net: Decimal) {
                var total: Decimal = 0
                var found = false
                for slice in metrics.categories where slice.name == name || slice.name.hasPrefix(name + "/") {
                    total += slice.netAmount
                    found = true
                }
                return (found, total)
            }
            let first = netOf(pair[0])
            let second = netOf(pair[1])
            // 两个都在本次结果里有账单才给差额（只查了其中一个分类时，另一个的 0 不是真实数字）
            if first.found, second.found {
                let difference = first.net - second.net
                summaryDict["category_comparison"] = [
                    "subjects": [pair[0], pair[1]],
                    "net": [Self.jsonNumber(first.net), Self.jsonNumber(second.net)],
                    "difference": Self.jsonNumber(FinanceFactMoney.rounded(difference.magnitude)),
                    "higher": difference > 0 ? pair[0] : (difference < 0 ? pair[1] : "持平"),
                    "note": "两个分类的实付与差额由程序按账本算好，直接引用，不要自己相减、不要说约数。",
                ] as [String: Any]
                factAccumulator.add(.amount, first.net, subject: pair[0], role: .net)
                factAccumulator.add(.amount, second.net, subject: pair[1], role: .net)
                factAccumulator.add(.amount, FinanceFactMoney.rounded(difference.magnitude), scope: .neutral, subject: "\(pair[0])/\(pair[1])", role: .delta)
                comparisonSubjectsForScope = [pair[0], pair[1]]
            }
        }
        // 被排除词剔除的合计也要能被正文引用
        factAccumulator.add(.amount, excludedExpenseTotal, subject: captionFilter, role: .net)
        factAccumulator.add(.amount, excludedMetrics.grossExpense, subject: captionFilter, role: .gross)
        factAccumulator.add(.count, Decimal(excludedMetrics.recordCount), subject: captionFilter)
        // 行级事实只登记前 maxOrderedTransactionIDs 行：模型最多只拿到前 20 行，明细模式下更是零行；
        // 几千行的明细不必逐行登记（登记不到的行若被正文点名，按「无来源」拦下，方向是安全的）
        for fact in factRows.prefix(ChatAgentFinanceCardDetail.maxOrderedTransactionIDs) {
            factAccumulator.addRow(
                id: fact.id, date: fact.date, title: fact.displayTitle, category: fact.displayCategory,
                net: fact.netAmount, gross: fact.amount, refunded: fact.refundedAmount,
                scope: .current, calendar: calendar, tags: fact.tags
            )
        }
        for income in incomeRows {
            factAccumulator.add(.amount, income.amount, subject: income.displayTitle, rowID: income.id, role: .income)
        }
        if let baselineMetrics {
            factAccumulator.add(.amount, baselineMetrics.netExpense, scope: .baseline, subject: captionFilter, role: .net)
            factAccumulator.add(.amount, baselineMetrics.grossExpense, scope: .baseline, subject: captionFilter, role: .gross)
            factAccumulator.add(.amount, baselineMetrics.refundedTotal, scope: .baseline, subject: captionFilter, role: .refund)
            factAccumulator.add(.count, Decimal(baselineMetrics.consumptionCount), scope: .baseline, subject: captionFilter)
            for slice in baselineMetrics.categories {
                factAccumulator.add(.amount, slice.netAmount, scope: .baseline, subject: slice.name, role: .net)
                factAccumulator.add(.amount, slice.grossAmount, scope: .baseline, subject: slice.name, role: .gross)
            }
            for fact in baselineExpenseRows {
                factAccumulator.addRow(
                    id: fact.id, date: fact.date, title: fact.displayTitle, category: fact.displayCategory,
                    net: fact.netAmount, gross: fact.amount, refunded: fact.refundedAmount,
                    scope: .baseline, calendar: calendar, tags: fact.tags
                )
            }
        }
        if let periodComparison {
            factAccumulator.add(.amount, abs(periodComparison.delta), scope: .neutral)
            if let growth = periodComparison.growthPercent { factAccumulator.add(.percent, abs(growth), scope: .neutral) }
        }
        if let objectAttribution, let keyword {
            let shared = objectAttribution.confirmed.filter { $0.evidence == .confirmedSharedTag }
                .reduce(Decimal(0)) { $0 + $1.expense.netAmount }
            factAccumulator.add(.amount, objectAttribution.confirmedNetTotal + shared, subject: keyword)
            factAccumulator.add(.count, Decimal(objectAttribution.confirmed.count), subject: keyword)
            // 备注提及 / 同分类候选的合计也会出现在程序陈述里，一并登记
            let mentionedTotal = objectAttribution.noteMentioned.reduce(Decimal(0)) { $0 + $1.expense.netAmount }
            let candidateTotal = objectAttribution.candidates.reduce(Decimal(0)) { $0 + $1.expense.netAmount }
            factAccumulator.add(.amount, mentionedTotal, subject: keyword)
            factAccumulator.add(.amount, candidateTotal, subject: keyword)
            factAccumulator.add(.count, Decimal(objectAttribution.noteMentioned.count), subject: keyword)
            factAccumulator.add(.count, Decimal(objectAttribution.candidates.count), subject: keyword)
        }
        for refund in orphanRefundsInWindow { factAccumulator.add(.amount, refund.amount, subject: captionFilter) }
        factAccumulator.add(.count, Decimal(orphanRefundsInWindow.count), subject: captionFilter)
        if !crossPeriodRefunds.isEmpty {
            factAccumulator.add(.amount, crossPeriodRefundTotal, subject: captionFilter)
            for refund in crossPeriodRefunds {
                factAccumulator.add(.amount, Decimal(string: String(format: "%.2f", refund.amount))!, subject: captionFilter)
            }
        }
        for account in matchedAccounts.prefix(10) { factAccumulator.add(.amount, Decimal(account.balance), subject: account.name) }
        for project in matchedProjects.prefix(8) {
            factAccumulator.add(.amount, Decimal(project.totalExpense), subject: project.name)
            factAccumulator.add(.amount, Decimal(project.totalIncome), subject: project.name)
        }
        if let budget = dataset.budgetSummary {
            factAccumulator.add(.amount, Decimal(budget.limit))
            factAccumulator.add(.amount, Decimal(budget.remaining))
            factAccumulator.add(.amount, -Decimal(budget.remaining))
        }
        if let receiptAnalyticsJSON { factAccumulator.registerProgramJSON(receiptAnalyticsJSON, scope: .current) }
        if let receiptAutoSummaryJSON { factAccumulator.registerProgramJSON(receiptAutoSummaryJSON, scope: .current) }
        if needsFullRows { factAccumulator.registerProgramJSON(transactionsJSON, scope: .current) }
        if let fulfillmentList = summaryDict["fulfilled_replenishment_reminders"] {
            factAccumulator.registerProgramJSON(fulfillmentList, scope: .neutral)
        }

        var periods: [ChatAgentFinanceFactRecord.Period] = []
        if let windowStart = window.start {
            periods.append(ChatAgentFinanceFactRecord.Period(scope: .current, label: window.label, start: windowStart, end: cappedEnd))
        } else {
            // 「全部时间」：从最早到截至时刻都算查过的范围
            periods.append(ChatAgentFinanceFactRecord.Period(scope: .current, label: window.label, start: Date.distantPast, end: cappedEnd))
        }
        if let compareWindow, let compareStart = compareWindow.start {
            periods.append(ChatAgentFinanceFactRecord.Period(scope: .baseline, label: compareWindow.label, start: compareStart, end: min(compareWindow.end, now)))
        }
        let financeFactRecord = ChatAgentFinanceFactRecord(
            queryID: UUID().uuidString,
            isListMode: isListMode,
            tokens: factAccumulator.tokens,
            rows: factAccumulator.rowBindings,
            periods: periods,
            orderedTransactionIDs: displayTransactions.prefix(ChatAgentFinanceCardDetail.maxOrderedTransactionIDs).map { $0.id.uuidString },
            programCaption: programCaption,
            caveats: caveats,
            scope: ChatAgentFinanceQueryScope(
                timeScope: timeScope,
                queryMode: queryMode,
                keyword: keyword,
                excludeKeyword: excludeKeyword,
                itemKeyword: itemKeyword,
                merchant: effectiveMerchant,
                account: account,
                category: category,
                compareScope: compareScope,
                analysisFocus: analysisFocus,
                asOf: now,
                comparisonSubjects: comparisonSubjectsForScope.isEmpty ? nil : comparisonSubjectsForScope
            ),
            generatedAt: now,
            vocabulary: Self.financeVocabulary(dataset),
            recordCount: metrics.recordCount
        )

        financeScopeState = financeFactRecord.scope
        return ChatAgentToolExecutionOutput(
            modelResultJSON: Self.encodeJSON(summaryDict),
            paperCard: paperCard,
            receiptContextUpdate: receiptContextState,
            financeFacts: financeFactRecord
        )
    }

    /// 账单与退款数据对不上时，不给任何金额结论（宁可不答，不报一个可能错的数）
    static let financeIntegrityFailureOutput = ChatAgentToolExecutionOutput(
        modelResultJSON: ChatAgentLocalToolDispatcher.encodeJSON([
            "status": "error",
            "domain": "finance",
            "message": "账单与退款数据暂时对不上，这次没有给出任何金额结论。请告诉用户稍后再试，不要凭记忆或常识补任何数字。",
        ]),
        isError: true
    )

    /// 账本词表：分类名、对象标签、流水备注标题。正文点了词表里的名字却没有对应金额 = 主体错绑
    private static func financeVocabulary(_ dataset: ChatAgentFinanceDataset) -> [String] {
        var names = Set(dataset.categoryNamesByID.values)
        names.formUnion(dataset.objectTagNames)
        names.formUnion(dataset.financeFacts.expenses.map(\.displayTitle))
        names.formUnion(dataset.financeFacts.incomes.map(\.displayTitle))
        return names
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted()
    }

    /// Decimal → 给模型阅读的 JSON 数字（展示不走这里，展示由程序按 Decimal 原样渲染）
    static func jsonNumber(_ value: Decimal) -> Double {
        // 直接 doubleValue 会带出 528.5699999999999 这类尾巴，模型读数容易被带偏；经十进制字符串走一遍
        (FinanceFactMoney.plain(value) as NSString).doubleValue
    }

    // MARK: - 1.5 目标（含描述/备注/进度/截止时间/关联任务与习惯）

    private func queryGoals(keyword: String?) async -> ChatAgentToolExecutionOutput {
        let allGoals = await dataProvider.fetchGoals()
        let lowerKw = keyword?.lowercased()
        let goals = allGoals.filter { goal in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return Self.goalMatches(goal, lowerKeyword: lowerKw)
        }

        let dateFmt = Self.fullDateFormatter
        let items: [TaskQueryCardItem] = goals.prefix(10).map { goal in
            var subtitleParts: [String] = []
            if let metric = goal.metricSummary, !metric.isEmpty {
                subtitleParts.append(metric)
            }
            if !goal.progressStateLabel.isEmpty {
                subtitleParts.append(goal.progressStateLabel)
            }
            if let dl = goal.deadline {
                subtitleParts.append("截止 \(dateFmt.string(from: dl))")
            }
            let rightLabel: String
            if let pct = goal.progressPercent {
                rightLabel = "\(pct)%"
            } else {
                rightLabel = Self.localizedGoalStatus(goal.status)
            }
            return TaskQueryCardItem(
                id: goal.id.uuidString,
                entityID: goal.id.uuidString,
                kind: .goal,
                title: goal.title,
                timeText: rightLabel,
                isImportant: false,
                reminderText: Self.localizedGoalStatus(goal.status),
                isCompleted: goal.status.lowercased() == "completed",
                isOverdue: false,
                subtitleTag: subtitleParts.joined(separator: " · ")
            )
        }

        let paperCard: TaskQueryCardPayload? = items.isEmpty ? nil : TaskQueryCardPayload(
            kicker: "目标概览",
            title: keyword != nil ? "「\(keyword!)」相关目标" : "当前目标",
            heroValue: "\(goals.count)",
            heroUnit: "项",
            heroAccent: false,
            progressRatio: nil,
            sections: [TaskQueryCardSection(id: "goals", title: nil, countText: "\(items.count)", items: items)],
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "",
            groupVoiceLabel: "目标"
        )

        let goalsJSON: [[String: Any]] = goals.prefix(12).map { goal in
            Self.serializeGoal(goal)
        }

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "goals",
            "keyword": keyword ?? "",
            "card_rendered": paperCard != nil,
            "count": goals.count,
            "goals": goalsJSON,
        ])
        return ChatAgentToolExecutionOutput(modelResultJSON: summaryJSON, paperCard: paperCard)
    }

    // MARK: - 1.6 想法（含日期/心情/标签/主题 + 严格 aiVisible 隐私过滤）

    private func queryThoughts(
        timeScope: String,
        queryMode: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let lowerKw = keyword?.lowercased()
        let visibleThoughts = await dataProvider.fetchAIVisibleThoughts()

        let keywordMatched = visibleThoughts.filter { thought in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return Self.thoughtMatches(thought, lowerKeyword: lowerKw)
        }

        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        var scoped: [ChatAgentThoughtSnapshot]
        if let start = window.start, timeScope != "all" {
            scoped = keywordMatched.filter { $0.createdAt >= start && $0.createdAt <= window.end }
        } else {
            scoped = keywordMatched
        }

        var expandedToAllTime = false
        if scoped.isEmpty, lowerKw != nil, timeScope != "all" {
            scoped = keywordMatched
            expandedToAllTime = !scoped.isEmpty
        }

        let sorted = scoped.sorted { $0.createdAt > $1.createdAt }
        let itemsJSON: [[String: Any]] = sorted.prefix(12).map { thought in
            Self.serializeThought(thought, maxContentLength: 240)
        }

        var result: [String: Any] = [
            "status": "ok",
            "domain": "thoughts",
            "time_scope": timeScope,
            "scope_label": expandedToAllTime ? "全部时间" : window.label,
            "query_mode": queryMode,
            "keyword": keyword ?? "",
            "card_rendered": false,
            "privacy_filtered": true,
            "count": sorted.count,
            "returned_count": itemsJSON.count,
            "thoughts_truncated": sorted.count > itemsJSON.count,
            "thoughts": itemsJSON,
        ]
        if expandedToAllTime {
            result["expanded_to_all_time"] = true
        }
        let thoughtFacts = ChatAgentDomainFactRecord(
            domain: "thoughts",
            scopeLabel: expandedToAllTime ? "全部时间" : window.label,
            programCaption: "\(expandedToAllTime ? "全部时间" : window.label)共找到 \(sorted.count) 条可见想法。",
            totalCount: sorted.count,
            returnedCount: itemsJSON.count,
            isTruncated: sorted.count > itemsJSON.count
        )
        return ChatAgentToolExecutionOutput(modelResultJSON: Self.encodeJSON(result), domainFacts: thoughtFacts)
    }

    // MARK: - 1.7 健康（睡眠/运动/身体负荷/心率/HRV/体重/情绪，零新增权限 + macOS 降级）

    private func queryHealth(
        timeScope: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let effectiveScope = (timeScope == "all") ? "recent_30d" : timeScope
        let window = Self.resolveDateWindow(timeScope: effectiveScope, now: now, calendar: calendar)
        let startDate = window.start ?? calendar.startOfDay(for: now)
        let cappedEnd = min(window.end, now)

        let health = await dataProvider.fetchHealth(startDate: startDate, endDate: cappedEnd, now: now)

        var dict: [String: Any] = [
            "status": health.availability == .available ? "ok" : health.availability.rawValue,
            "domain": "health",
            "time_scope": effectiveScope,
            "scope_label": window.label,
            "keyword": keyword ?? "",
            "has_data": health.hasAnyData,
            "card_rendered": false,
        ]
        if let msg = health.message { dict["message"] = msg }
        if let totalSteps = health.totalSteps { dict["total_steps"] = totalSteps }
        if let avgSteps = health.avgDailySteps { dict["avg_daily_steps"] = avgSteps }
        if health.windowDaysCount > 0 { dict["window_days"] = health.windowDaysCount }
        if health.stepsRecordedDays > 0 {
            dict["steps_recorded_days"] = health.stepsRecordedDays
            dict["steps_missing_days"] = max(0, health.windowDaysCount - health.stepsRecordedDays)
        }
        if let avgActive = health.avgActiveMinutes { dict["avg_active_minutes"] = avgActive }
        if let avgStand = health.avgStandHours { dict["avg_stand_hours"] = avgStand }
        if let weight = health.latestWeightKg { dict["latest_weight_kg"] = weight }
        if let weightChange = health.weightChangeKg { dict["weight_change_kg"] = weightChange }
        if !health.weightHistory.isEmpty {
            dict["weight_history"] = health.weightHistory.map { w in
                [
                    "date": w.dateText,
                    "weight_kg": w.weightKg,
                    "source": w.source,
                ] as [String: Any]
            }
        }
        if let bodyFat = health.latestBodyFatPercent { dict["latest_body_fat_percent"] = bodyFat }
        if let rhr = health.avgRestingHeartRate { dict["avg_resting_heart_rate_bpm"] = rhr }
        if let hrv = health.avgHrvMs { dict["avg_hrv_ms"] = hrv }
        if let bodyLoad = health.bodyLoadSummary { dict["body_load_summary"] = bodyLoad }
        if let peak = health.bodyLoadPeakWindow { dict["body_load_peak_window"] = peak }
        if let calibration = health.bodyLoadCalibration { dict["body_load_calibration"] = calibration }

        if !health.sleepNights.isEmpty {
            dict["sleep_total_count"] = max(health.sleepTotalCountInWindow, health.sleepNights.count)
            dict["sleep_nights_truncated"] = health.sleepTotalCountInWindow > health.sleepNights.count
            dict["sleep_nights"] = health.sleepNights.map { night in
                var s: [String: Any] = [
                    "date": night.dateText,
                    "asleep_hours": night.asleepHours,
                ]
                if let bed = night.bedTimeText { s["bed_time"] = bed }
                if let wake = night.wakeTimeText { s["wake_time"] = wake }
                if let deep = night.deepHours { s["deep_hours"] = deep }
                if let rem = night.remHours { s["rem_hours"] = rem }
                if let awake = night.awakeInterruptions { s["awake_interruptions"] = awake }
                return s
            }
        }

        if !health.workouts.isEmpty {
            dict["workout_total_count"] = max(health.workoutTotalCountInWindow, health.workouts.count)
            dict["workouts_truncated"] = health.workoutTotalCountInWindow > health.workouts.count
            dict["workouts"] = health.workouts.map { w in
                var item: [String: Any] = [
                    "date": w.dateText,
                    "type": w.typeName,
                    "duration_minutes": w.durationMinutes,
                    "source": w.sourceName,
                ]
                if let km = w.distanceKm { item["distance_km"] = km }
                if let kcal = w.kilocalories { item["kilocalories"] = kcal }
                if let hr = w.averageHeartRate { item["avg_heart_rate_bpm"] = hr }
                return item
            }
        }

        if !health.moodDistribution.isEmpty {
            dict["mood_distribution"] = health.moodDistribution
            dict["recent_mood_records"] = health.recentMoodRecords.map { m in
                [
                    "date": m.dateText,
                    "mood": m.mood,
                    "snippet": m.snippet,
                ] as [String: Any]
            }
        }

        // 构造健康领域事实包：携带权限边界、允许数值白名单与逐日睡眠/体重绑定，供出口守门防止「撤权伪装」「凭空数字」与「日期错绑」
        var healthBindings: [ChatAgentDomainFactRecord.DayMetricBinding] = []
        var healthAllowedMetrics: [Double] = [Double(health.windowDaysCount), Double(health.stepsRecordedDays)]
        if let v = health.totalSteps { healthAllowedMetrics.append(Double(v)) }
        if let v = health.avgDailySteps { healthAllowedMetrics.append(Double(v)) }
        if let v = health.avgActiveMinutes { healthAllowedMetrics.append(Double(v)) }
        if let v = health.avgStandHours { healthAllowedMetrics.append(v) }
        if let v = health.latestWeightKg { healthAllowedMetrics.append(v) }
        if let v = health.weightChangeKg { healthAllowedMetrics.append(abs(v)); healthAllowedMetrics.append(v) }
        if let v = health.latestBodyFatPercent { healthAllowedMetrics.append(v) }
        if let v = health.avgRestingHeartRate { healthAllowedMetrics.append(v) }
        if let v = health.avgHrvMs { healthAllowedMetrics.append(v) }
        for night in health.sleepNights {
            healthAllowedMetrics.append(night.asleepHours)
            if let d = night.deepHours { healthAllowedMetrics.append(d) }
            if let r = night.remHours { healthAllowedMetrics.append(r) }
            let parts = night.dateText.split(separator: "/").compactMap { Int($0) }
            if parts.count == 2 {
                healthBindings.append(.init(month: parts[0], day: parts[1], kind: .sleepHours, value: night.asleepHours))
            }
        }
        if !health.sleepNights.isEmpty {
            let sleepPoints = health.sleepNights.enumerated().map { idx, night in
                HarnessMetricComputeEngine.DataPoint(
                    id: "sleep_\(idx)_\(night.dateText)",
                    domain: "health",
                    timestamp: now,
                    category: "sleep",
                    value: night.asleepHours > 0 ? night.asleepHours : nil,
                    unit: "小时"
                )
            }
            let sleepAgg = HarnessMetricComputeEngine.aggregate(sleepPoints, unit: "小时")
            if let avgSleep = sleepAgg.average {
                let roundedAvg = (avgSleep * 100).rounded() / 100
                dict["avg_sleep_hours"] = roundedAvg
                dict["sleep_valid_nights"] = sleepAgg.validCount
                healthAllowedMetrics.append(avgSleep)
                healthAllowedMetrics.append(roundedAvg)
            }
            if let minSleep = sleepAgg.min {
                dict["min_sleep_hours"] = minSleep
                healthAllowedMetrics.append(minSleep)
            }
            if let maxSleep = sleepAgg.max {
                dict["max_sleep_hours"] = maxSleep
                healthAllowedMetrics.append(maxSleep)
            }
            let trend = HarnessMetricComputeEngine.computeTrend(
                dailyValues: health.sleepNights.map { ($0.dateText, $0.asleepHours) },
                totalWindowDays: max(health.windowDaysCount, health.sleepNights.count)
            )
            dict["sleep_trend_direction"] = trend.direction.rawValue
            dict["sleep_trend_weak"] = trend.isWeakTrend
            if let delta = trend.delta {
                dict["sleep_trend_delta_hours"] = delta
                healthAllowedMetrics.append(abs(delta))
            }
        }
        for w in health.weightHistory {
            healthAllowedMetrics.append(w.weightKg)
            let parts = w.dateText.split(separator: "-").compactMap { Int($0) }
            if parts.count == 3 {
                healthBindings.append(.init(month: parts[1], day: parts[2], kind: .weightKg, value: w.weightKg))
            }
        }
        for wo in health.workouts {
            healthAllowedMetrics.append(Double(wo.durationMinutes))
        }
        let guardAvailability: ChatAgentDomainFactRecord.AvailabilityStatus = {
            switch health.availability {
            case .available: return .available
            case .unauthorized: return .unauthorized
            case .waitingForUnlock: return .waitingForUnlock
            case .unavailableOnPlatform: return .unavailableOnPlatform
            }
        }()
        let healthCaption: String = {
            if let msg = health.message, guardAvailability != .available { return msg }
            if !health.hasAnyData { return "\(window.label)暂无健康数据记录。" }
            var parts: [String] = []
            if let w = health.latestWeightKg { parts.append("最近体重 \(w) kg") }
            if !health.sleepNights.isEmpty { parts.append("查到 \(health.sleepNights.count) 晚睡眠记录") }
            if let avg = health.avgDailySteps { parts.append("日均步数 \(avg) 步") }
            return parts.isEmpty ? "\(window.label)健康数据已读取。" : "\(window.label)：" + parts.joined(separator: "，") + "。"
        }()
        let healthFacts = ChatAgentDomainFactRecord(
            domain: "health",
            scopeLabel: window.label,
            availability: guardAvailability,
            availabilityMessage: health.message,
            programCaption: healthCaption,
            allowedMetrics: healthAllowedMetrics,
            dayBindings: healthBindings,
            totalCount: health.sleepTotalCountInWindow > 0 ? health.sleepTotalCountInWindow : nil,
            returnedCount: health.sleepNights.isEmpty ? nil : health.sleepNights.count,
            isTruncated: health.sleepTotalCountInWindow > health.sleepNights.count
        )

        return ChatAgentToolExecutionOutput(
            modelResultJSON: Self.encodeJSON(dict),
            paperCard: nil,
            domainFacts: healthFacts
        )
    }

    // MARK: - 1.8 专注记录

    private func queryFocus(
        timeScope: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        let sessions = await dataProvider.fetchFocusSessions(startDate: window.start, endDate: min(window.end, now))

        let lowerKw = keyword?.lowercased()
        let filtered = sessions.filter { s in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            return (s.bindingTitle?.lowercased().contains(lowerKw) == true)
                || s.bindingKind.lowercased().contains(lowerKw)
                || s.themeLabel.lowercased().contains(lowerKw)
        }

        let totalMinutes = filtered.reduce(0) { $0 + $1.spentMinutes }
        let completedCount = filtered.filter(\.completed).count
        let dateTimeFmt = Self.dateTimeFormatter

        let sessionsJSON: [[String: Any]] = filtered.prefix(15).map { s in
            var item: [String: Any] = [
                "started_at": dateTimeFmt.string(from: s.startedAt),
                "spent_minutes": s.spentMinutes,
                "planned_minutes": s.plannedMinutes,
                "completed": s.completed,
                "binding_kind": s.bindingKind,
            ]
            if let title = s.bindingTitle, !title.isEmpty {
                item["binding_title"] = title
            }
            return item
        }

        let cardItems: [TaskQueryCardItem] = filtered.prefix(10).map { s in
            TaskQueryCardItem(
                id: s.id.uuidString,
                entityID: s.id.uuidString,
                kind: .task,
                title: s.bindingTitle?.isEmpty == false ? s.bindingTitle! : "自由专注",
                timeText: "\(s.spentMinutes) 分钟",
                isImportant: false,
                reminderText: nil,
                isCompleted: s.completed,
                isOverdue: false,
                subtitleTag: "\(dateTimeFmt.string(from: s.startedAt)) · \(s.bindingKind)"
            )
        }

        let paperCard: TaskQueryCardPayload? = cardItems.isEmpty ? nil : TaskQueryCardPayload(
            kicker: "专注记录 · \(window.label)",
            title: keyword != nil ? "「\(keyword!)」专注统计" : "\(window.label)专注记录",
            heroValue: "\(totalMinutes)",
            heroUnit: "分钟",
            heroAccent: totalMinutes > 0,
            progressRatio: nil,
            sections: [
                TaskQueryCardSection(id: "focus-sessions", title: "专注明细", countText: "\(filtered.count) 次", items: cardItems),
            ],
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "\(window.label)共专注 \(filtered.count) 次，累计 \(totalMinutes) 分钟。",
            groupVoiceLabel: "专注记录"
        )

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "focus",
            "time_scope": timeScope,
            "scope_label": window.label,
            "keyword": keyword ?? "",
            "card_rendered": paperCard != nil,
            "session_count": filtered.count,
            "completed_count": completedCount,
            "total_minutes": totalMinutes,
            "sessions": sessionsJSON,
        ])
        return ChatAgentToolExecutionOutput(modelResultJSON: summaryJSON, paperCard: paperCard)
    }

    // MARK: - 1.9 今日生活概览（含今日重点安排 + 待办 + 习惯 + 纪念日 + 今日财务/专注简况）

    private func queryOverview(
        timeScope: String,
        queryMode: String,
        keyword: String?
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        let start = window.start ?? calendar.startOfDay(for: now)
        let cappedEnd = min(window.end, now)

        async let tasksFuture = dataProvider.fetchTasks(includeArchived: false, now: now)
        async let habitsFuture = dataProvider.fetchHabits(windowStart: start, windowEnd: window.end, now: now)
        async let anniversariesFuture = dataProvider.fetchAnniversaries(now: now)
        async let todayPlanFuture = dataProvider.fetchTodayPlan(now: now, calendar: calendar)
        async let focusFuture = dataProvider.fetchFocusSessions(startDate: start, endDate: cappedEnd)
        async let financeResultFuture: Result<ChatAgentFinanceDataset, Error> = {
            do {
                return .success(try await dataProvider.fetchFinance(
                    startDate: start,
                    endDate: cappedEnd,
                    asOf: now,
                    budgetKeyword: nil
                ))
            } catch {
                return .failure(error)
            }
        }()

        let tasks = await tasksFuture
        let habits = await habitsFuture
        let anniversaries = await anniversariesFuture
        let todayPlan = await todayPlanFuture
        let focusSessions = await focusFuture
        let financeResult = await financeResultFuture
        let financeDataset: ChatAgentFinanceDataset?
        let financeLoadErrorMessage: String?
        switch financeResult {
        case .success(let ds):
            financeDataset = ds
            financeLoadErrorMessage = nil
        case .failure(let err):
            financeDataset = nil
            financeLoadErrorMessage = err.localizedDescription
        }
        _ = financeLoadErrorMessage

        var filter = TaskQueryEngine.parseFilter(
            extractedData: [
                "timeScope": timeScope,
                "queryMode": queryMode,
                "keyword": keyword ?? "",
            ],
            originalInput: keyword
        )
        filter.includeHabits = true
        filter.includeAnniversaries = true

        let sourceTasks = tasks.map { task in
            TaskQuerySourceTask(
                id: task.id,
                title: task.title,
                desc: task.desc,
                dueDate: task.dueDate,
                isAllDay: task.isAllDay,
                completed: task.completed,
                completedAt: task.completedAt,
                isHighPriority: task.isHighPriority,
                reminderSummary: task.reminderSummary,
                listName: task.listName
            )
        }
        let sourceHabits = habits.map { h in
            TaskQuerySourceHabit(id: h.id, name: h.name, isCompletedToday: h.isCompletedToday, streakDays: h.streakDays)
        }
        let sourceAnniversaries = anniversaries.map { ann in
            TaskQuerySourceAnniversary(
                id: ann.id,
                title: ann.title,
                occurrenceDate: ann.nextOccurrenceDate,
                reminderText: ann.reminderEnabled ? "已设提醒" : nil
            )
        }

        let payload = TaskQueryEngine.buildPayload(
            filter: filter,
            tasks: sourceTasks,
            habits: sourceHabits,
            anniversaries: sourceAnniversaries,
            now: now,
            calendar: calendar
        )
        let finalCard = payload.isEmpty ? nil : payload

        let scopedTasks = Self.filterTasksByWindow(
            tasks,
            timeScope: timeScope,
            window: window,
            includeCompleted: true,
            now: now,
            calendar: calendar
        )

        var todayPlanDict: [String: Any] = [
            "state": todayPlan.stateLabel,
            "has_active_plan": todayPlan.hasActivePlan,
        ]
        if todayPlan.hasActivePlan {
            todayPlanDict["focus_entries"] = todayPlan.focusEntries.prefix(10).map { entry in
                var item: [String: Any] = [
                    "task_title": entry.taskTitle,
                    "completed": entry.isCompleted,
                    "is_must": entry.isMust,
                ]
                if let step = entry.stepTitle { item["step_title"] = step }
                return item
            }
            if !todayPlan.deferredTaskTitles.isEmpty {
                todayPlanDict["deferred_tasks"] = Array(todayPlan.deferredTaskTitles.prefix(6))
            }
        }

        // 今日财务简况：按实付（已扣退款）与有效消费笔数，来自同一事实快照；读不到就不报数（不默认零）
        let financeMetrics = financeDataset.map { FinanceFactCalculator.metrics(expenses: $0.financeFacts.expenses) }
        let focusMinutes = focusSessions.reduce(0) { $0 + $1.spentMinutes }

        var summaryDict: [String: Any] = [
            "status": "ok",
            "domain": "overview",
            "time_scope": timeScope,
            "scope_label": window.label,
            "card_rendered": finalCard != nil,
            "today_plan": todayPlanDict,
            "tasks_count": scopedTasks.count,
            "overdue_count": payload.overdueItems.count,
            "tasks": scopedTasks.prefix(12).map { Self.serializeTask($0, now: now, calendar: calendar) },
            "habits_completed_today": habits.filter(\.isCompletedToday).count,
            "habits_total": habits.count,
            "habits": habits.prefix(8).map { Self.serializeHabit($0, maxRecords: 2) },
            "upcoming_anniversaries": anniversaries.filter { $0.daysFromToday >= 0 && $0.daysFromToday <= 14 }.prefix(5).map { Self.serializeAnniversary($0) },
            "focus_minutes": focusMinutes,
            "focus_sessions_count": focusSessions.count,
        ]
        var overviewFinanceRecord: ChatAgentFinanceFactRecord?
        if let financeMetrics {
            summaryDict["finance_expense_total"] = Self.jsonNumber(financeMetrics.netExpense)
            summaryDict["finance_expense_count"] = financeMetrics.consumptionCount
            summaryDict["finance_expense_basis"] = "net_of_refunds"
            // 概览里的财务数字同样登记为已核验事实：正文复述必须与它精确一致
            var accumulator = ChatAgentFinanceFactAccumulator()
            accumulator.add(.amount, financeMetrics.netExpense)
            accumulator.add(.amount, financeMetrics.refundedTotal)
            accumulator.add(.amount, financeMetrics.grossExpense)
            accumulator.add(.count, Decimal(financeMetrics.consumptionCount))
            let scopeText = ChatAgentFinanceCaption.scopeText(label: window.label, start: window.start, end: cappedEnd, asOf: now, calendar: calendar)
            overviewFinanceRecord = ChatAgentFinanceFactRecord(
                queryID: UUID().uuidString,
                isListMode: false,
                tokens: accumulator.tokens,
                rows: [],
                periods: [ChatAgentFinanceFactRecord.Period(scope: .current, label: window.label, start: start, end: cappedEnd)],
                orderedTransactionIDs: [],
                programCaption: "\(scopeText)支出共 \(financeMetrics.consumptionCount) 笔，实付 ¥\(FinanceFactMoney.grouped(financeMetrics.netExpense))。",
                caveats: [],
                scope: ChatAgentFinanceQueryScope(
                    timeScope: timeScope, queryMode: queryMode, keyword: keyword, excludeKeyword: nil,
                    itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
                    analysisFocus: nil, asOf: now
                ),
                generatedAt: now,
                recordCount: financeMetrics.recordCount
            )
        } else {
            summaryDict["finance_unavailable"] = true
        }
        return ChatAgentToolExecutionOutput(
            modelResultJSON: Self.encodeJSON(summaryDict),
            paperCard: finalCard,
            financeFacts: overviewFinanceRecord
        )
    }

    // MARK: - 1.10 跨模块全域检索（domain = "all"）

    private func queryAllDomains(
        keyword: String,
        timeScope: String
    ) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let lowerKw = keyword.lowercased()
        let useTimeWindow = (timeScope != "all")
        let window = Self.resolveDateWindow(timeScope: useTimeWindow ? timeScope : "all", now: now, calendar: calendar)
        let habitWindowStart = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now)) ?? now

        async let tasksFuture = dataProvider.fetchTasks(includeArchived: true, now: now)
        async let financeResultFuture: Result<ChatAgentFinanceDataset, Error> = {
            do {
                return .success(try await dataProvider.fetchFinance(
                    startDate: useTimeWindow ? window.start : nil,
                    endDate: now,
                    asOf: now,
                    budgetKeyword: nil
                ))
            } catch {
                return .failure(error)
            }
        }()
        async let thoughtsFuture = dataProvider.fetchAIVisibleThoughts()
        async let goalsFuture = dataProvider.fetchGoals()
        async let habitsFuture = dataProvider.fetchHabits(windowStart: habitWindowStart, windowEnd: now, now: now)
        async let anniversariesFuture = dataProvider.fetchAnniversaries(now: now)
        async let focusFuture = dataProvider.fetchFocusSessions(startDate: useTimeWindow ? window.start : nil, endDate: now)
        async let todayPlanFuture = dataProvider.fetchTodayPlan(now: now, calendar: calendar)

        let allTasks = await tasksFuture
        let financeResult = await financeResultFuture
        let financeDataset: ChatAgentFinanceDataset?
        let financeSearchErrorMessage: String?
        switch financeResult {
        case .success(let ds):
            financeDataset = ds
            financeSearchErrorMessage = nil
        case .failure(let err):
            financeDataset = nil
            financeSearchErrorMessage = err.localizedDescription
        }
        _ = financeSearchErrorMessage
        let allThoughts = await thoughtsFuture
        let allGoals = await goalsFuture
        let allHabits = await habitsFuture
        let allAnniversaries = await anniversariesFuture
        let allFocus = await focusFuture
        let todayPlan = await todayPlanFuture

        // 1. 任务命中（标题/备注/子步骤/清单/目标/标签；有显式时间窗口时按窗口过滤，0 命中再扩全时间）
        let allMatchedTasks = allTasks.filter { task in
            task.title.lowercased().contains(lowerKw)
                || (task.desc?.lowercased().contains(lowerKw) == true)
                || (task.listName?.lowercased().contains(lowerKw) == true)
                || (task.goalTitle?.lowercased().contains(lowerKw) == true)
                || task.tags.contains(where: { $0.lowercased().contains(lowerKw) })
                || task.subtasks.contains(where: { $0.title.lowercased().contains(lowerKw) })
        }
        let scopedMatchedTasks: [ChatAgentTaskSnapshot]
        if useTimeWindow {
            scopedMatchedTasks = Self.filterTasksByWindow(
                allMatchedTasks,
                timeScope: timeScope,
                window: window,
                includeCompleted: true,
                now: now,
                calendar: calendar
            )
        } else {
            scopedMatchedTasks = allMatchedTasks
        }
        let matchedTasks = (scopedMatchedTasks.isEmpty && useTimeWindow ? allMatchedTasks : scopedMatchedTasks)
            .sorted { !$0.completed && $1.completed }

        // 2. 财务命中（分类/商户/补充备注/账户/项目/标签与对象）
        let matchedTransactions = (financeDataset?.transactions ?? [])
            .filter { Self.transactionMatches($0, lowerKeyword: lowerKw) }
            .sorted { $0.date > $1.date }
        let matchedProjects = (financeDataset?.projects ?? []).filter {
            $0.name.lowercased().contains(lowerKw) || ($0.note?.lowercased().contains(lowerKw) == true)
        }
        let matchedAccounts = (financeDataset?.accounts ?? []).filter {
            $0.name.lowercased().contains(lowerKw) || ($0.notes?.lowercased().contains(lowerKw) == true)
        }

        // 3. 想法命中（已由 provider 严守 ThoughtAIAudience.aiVisibleOnly；有显式时间窗口时优先按窗口过滤）
        let allMatchedThoughts = allThoughts.filter { Self.thoughtMatches($0, lowerKeyword: lowerKw) }
        let scopedMatchedThoughts: [ChatAgentThoughtSnapshot]
        if useTimeWindow, let start = window.start {
            scopedMatchedThoughts = allMatchedThoughts.filter { $0.createdAt >= start && $0.createdAt <= window.end }
        } else {
            scopedMatchedThoughts = allMatchedThoughts
        }
        let matchedThoughts = (scopedMatchedThoughts.isEmpty && useTimeWindow ? allMatchedThoughts : scopedMatchedThoughts)
            .sorted { $0.createdAt > $1.createdAt }

        // 4. 目标命中
        let matchedGoals = allGoals.filter { Self.goalMatches($0, lowerKeyword: lowerKw) }

        // 5. 习惯命中（名称/备注/打卡备注）
        let matchedHabits = allHabits.filter { habit in
            habit.name.lowercased().contains(lowerKw)
                || (habit.descriptionText?.lowercased().contains(lowerKw) == true)
                || habit.recentRecords.contains(where: { $0.note?.lowercased().contains(lowerKw) == true })
        }

        // 6. 纪念日命中
        let matchedAnniversaries = allAnniversaries.filter { ann in
            ann.title.lowercased().contains(lowerKw)
                || (ann.note?.lowercased().contains(lowerKw) == true)
        }

        // 7. 专注命中
        let matchedFocus = allFocus.filter { s in
            (s.bindingTitle?.lowercased().contains(lowerKw) == true)
                || s.themeLabel.lowercased().contains(lowerKw)
        }

        // 8. 今日重点安排命中
        let matchedTodayEntries = todayPlan.focusEntries.filter { entry in
            entry.taskTitle.lowercased().contains(lowerKw)
                || (entry.stepTitle?.lowercased().contains(lowerKw) == true)
        }

        var domainsDict: [String: Any] = [:]
        var matchedDomains: [String] = []
        var cardSections: [TaskQueryCardSection] = []
        let dateFmt = Self.shortDateFormatter

        if !matchedTasks.isEmpty {
            matchedDomains.append("tasks")
            domainsDict["tasks"] = [
                "count": matchedTasks.count,
                "items": matchedTasks.prefix(5).map { Self.serializeTask($0, now: now, calendar: calendar) },
            ]
            cardSections.append(TaskQueryCardSection(
                id: "all-tasks",
                title: "任务与日程",
                countText: "\(matchedTasks.count) 项",
                items: matchedTasks.prefix(4).map { t in
                    TaskQueryCardItem(
                        id: t.id.uuidString,
                        entityID: t.id.uuidString,
                        kind: .task,
                        title: t.title,
                        timeText: t.completed ? "已完成" : (t.dueDate.map { dateFmt.string(from: $0) } ?? "未设日期"),
                        isImportant: t.isHighPriority,
                        reminderText: nil,
                        isCompleted: t.completed,
                        isOverdue: false,
                        subtitleTag: Self.clip(t.desc, max: 24) ?? t.listName
                    )
                }
            ))
        }

        // 跨模块检索里的财务数字同样走事实快照（实付、有效笔数），并登记为已核验事实
        var allDomainsFinanceRecord: ChatAgentFinanceFactRecord?
        if !matchedTransactions.isEmpty || !matchedProjects.isEmpty || !matchedAccounts.isEmpty {
            matchedDomains.append("finance")
            let allFactByID = Dictionary((financeDataset?.financeFacts.expenses ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let allIncomeFactByID = Dictionary((financeDataset?.financeFacts.incomes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let matchedFactRows: [FinanceFactExpense] = matchedTransactions.filter(\.isExpense).compactMap { allFactByID[$0.id] }
            let matchedIncomeRows: [FinanceFactIncome] = matchedTransactions.filter(\.isIncome).compactMap { allIncomeFactByID[$0.id] }
            let allDomainsMetrics = FinanceFactCalculator.metrics(expenses: matchedFactRows, incomes: matchedIncomeRows)
            var finBucket: [String: Any] = [
                "transaction_count": matchedFactRows.count + matchedIncomeRows.count,
                "expense_basis": "net_of_refunds",
                "expense_total": Self.jsonNumber(allDomainsMetrics.netExpense),
                "expense_count": allDomainsMetrics.consumptionCount,
                "income_total": Self.jsonNumber(allDomainsMetrics.incomeTotal),
                "transactions": matchedTransactions.prefix(5).map {
                    Self.serializeTransaction(
                        $0,
                        objectTagNames: financeDataset?.objectTagNames ?? [],
                        categoryNamesByID: financeDataset?.categoryNamesByID ?? [:]
                    )
                },
            ]
            if !matchedProjects.isEmpty {
                finBucket["projects"] = matchedProjects.prefix(4).map { proj in
                    ["name": proj.name, "total_expense": Self.round2(proj.totalExpense), "note": proj.note ?? ""] as [String: Any]
                }
            }
            if !matchedAccounts.isEmpty {
                finBucket["accounts"] = matchedAccounts.prefix(4).map { acc in
                    ["name": acc.name, "balance": Self.round2(acc.balance), "notes": acc.notes ?? ""] as [String: Any]
                }
            }
            domainsDict["finance"] = finBucket

            // 登记本桶全部程序数字（含序列化行），正文复述必须与之一致
            var allDomainsAccumulator = ChatAgentFinanceFactAccumulator()
            allDomainsAccumulator.add(.amount, allDomainsMetrics.netExpense)
            allDomainsAccumulator.add(.amount, allDomainsMetrics.incomeTotal)
            allDomainsAccumulator.add(.count, Decimal(allDomainsMetrics.consumptionCount))
            allDomainsAccumulator.add(.count, Decimal(matchedFactRows.count + matchedIncomeRows.count))
            allDomainsAccumulator.add(.amount, allDomainsMetrics.grossExpense)
            allDomainsAccumulator.add(.amount, allDomainsMetrics.refundedTotal)
            allDomainsAccumulator.registerProgramJSON(finBucket["transactions"] ?? [], scope: .current)
            for fact in matchedFactRows {
                allDomainsAccumulator.addRow(
                    id: fact.id, date: fact.date, title: fact.displayTitle, category: fact.displayCategory,
                    net: fact.netAmount, gross: fact.amount, refunded: fact.refundedAmount,
                    scope: .current, calendar: Calendar.current, tags: fact.tags
                )
            }
            allDomainsFinanceRecord = ChatAgentFinanceFactRecord(
                queryID: UUID().uuidString,
                isListMode: false,
                tokens: allDomainsAccumulator.tokens,
                rows: allDomainsAccumulator.rowBindings,
                periods: [ChatAgentFinanceFactRecord.Period(scope: .current, label: "全部时间", start: Date.distantPast, end: now)],
                orderedTransactionIDs: matchedTransactions.prefix(ChatAgentFinanceCardDetail.maxOrderedTransactionIDs).map { $0.id.uuidString },
                programCaption: "「\(keyword)」相关账单共 \(matchedFactRows.count) 笔，实付 ¥\(FinanceFactMoney.grouped(allDomainsMetrics.netExpense))。",
                caveats: [],
                scope: ChatAgentFinanceQueryScope(
                    timeScope: "all", queryMode: "search", keyword: keyword, excludeKeyword: nil,
                    itemKeyword: nil, merchant: nil, account: nil, category: nil, compareScope: nil,
                    analysisFocus: nil, asOf: now
                ),
                generatedAt: now,
                vocabulary: financeDataset.map { Self.financeVocabulary($0) } ?? []
            )

            if !matchedTransactions.isEmpty {
                cardSections.append(TaskQueryCardSection(
                    id: "all-finance",
                    title: "账单明细",
                    countText: "\(matchedTransactions.count) 笔",
                    items: matchedTransactions.prefix(4).map { tx in
                        let rowAmount = allFactByID[tx.id]?.netAmount ?? allIncomeFactByID[tx.id]?.amount
                        return TaskQueryCardItem(
                            id: tx.id.uuidString,
                            entityID: tx.id.uuidString,
                            kind: .transaction,
                            title: Self.clip(tx.note, max: 28) ?? tx.categoryName,
                            timeText: rowAmount.map { "¥\(FinanceFactMoney.fixed2($0))" } ?? "¥\(String(format: "%.2f", tx.amount))",
                            isImportant: false,
                            reminderText: nil,
                            isCompleted: false,
                            isOverdue: false,
                            subtitleTag: "\(dateFmt.string(from: tx.date)) · \(tx.categoryName)"
                        )
                    }
                ))
            }
        }

        if !matchedThoughts.isEmpty {
            matchedDomains.append("thoughts")
            domainsDict["thoughts"] = [
                "count": matchedThoughts.count,
                "privacy_filtered": true,
                "items": matchedThoughts.prefix(5).map { Self.serializeThought($0, maxContentLength: 180) },
            ]
        }

        if !matchedGoals.isEmpty {
            matchedDomains.append("goals")
            domainsDict["goals"] = [
                "count": matchedGoals.count,
                "items": matchedGoals.prefix(4).map { Self.serializeGoal($0) },
            ]
            cardSections.append(TaskQueryCardSection(
                id: "all-goals",
                title: "目标",
                countText: "\(matchedGoals.count) 项",
                items: matchedGoals.prefix(3).map { g in
                    TaskQueryCardItem(
                        id: g.id.uuidString,
                        entityID: g.id.uuidString,
                        kind: .goal,
                        title: g.title,
                        timeText: Self.localizedGoalStatus(g.status),
                        isImportant: false,
                        reminderText: nil,
                        isCompleted: g.status.lowercased() == "completed",
                        isOverdue: false,
                        subtitleTag: g.progressPercent.map { "进度 \($0)%" } ?? g.progressStateLabel
                    )
                }
            ))
        }

        if !matchedHabits.isEmpty {
            matchedDomains.append("habits")
            domainsDict["habits"] = [
                "count": matchedHabits.count,
                "items": matchedHabits.prefix(4).map { Self.serializeHabit($0, maxRecords: 3) },
            ]
        }

        if !matchedAnniversaries.isEmpty {
            matchedDomains.append("anniversaries")
            domainsDict["anniversaries"] = [
                "count": matchedAnniversaries.count,
                "items": matchedAnniversaries.prefix(4).map { Self.serializeAnniversary($0) },
            ]
            cardSections.append(TaskQueryCardSection(
                id: "all-anniversaries",
                title: "纪念日",
                countText: "\(matchedAnniversaries.count) 个",
                items: matchedAnniversaries.prefix(3).map { ann in
                    TaskQueryCardItem(
                        id: ann.id.uuidString,
                        entityID: ann.id.uuidString,
                        kind: .anniversary,
                        title: ann.title,
                        timeText: ann.daysFromToday >= 0 ? "还有 \(ann.daysFromToday) 天" : "已过 \(-ann.daysFromToday) 天",
                        isImportant: false,
                        reminderText: nil,
                        isCompleted: false,
                        isOverdue: false,
                        subtitleTag: ann.typeLabel
                    )
                }
            ))
        }

        if !matchedFocus.isEmpty {
            matchedDomains.append("focus")
            domainsDict["focus"] = [
                "count": matchedFocus.count,
                "total_minutes": matchedFocus.reduce(0) { $0 + $1.spentMinutes },
                "items": matchedFocus.prefix(4).map { s in
                    [
                        "started_at": Self.dateTimeFormatter.string(from: s.startedAt),
                        "spent_minutes": s.spentMinutes,
                        "binding_title": s.bindingTitle ?? "自由专注",
                    ] as [String: Any]
                },
            ]
        }

        if !matchedTodayEntries.isEmpty {
            matchedDomains.append("today_plan")
            domainsDict["today_plan"] = matchedTodayEntries.prefix(5).map { e in
                [
                    "task_title": e.taskTitle,
                    "step_title": e.stepTitle ?? "",
                    "completed": e.isCompleted,
                    "is_must": e.isMust,
                ] as [String: Any]
            }
        }

        let totalHits = matchedTasks.count
            + matchedTransactions.count
            + matchedProjects.count
            + matchedAccounts.count
            + matchedThoughts.count
            + matchedGoals.count
            + matchedHabits.count
            + matchedAnniversaries.count
            + matchedFocus.count

        let paperCard: TaskQueryCardPayload? = cardSections.isEmpty ? nil : TaskQueryCardPayload(
            kicker: "全域检索 · 跨模块命中",
            title: "关于「\(keyword)」",
            heroValue: "\(totalHits)",
            heroUnit: "条记录",
            heroAccent: totalHits > 0,
            progressRatio: nil,
            sections: cardSections,
            overdueItems: [],
            isEmpty: false,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "在 \(matchedDomains.count) 个模块中找到了 \(totalHits) 条与「\(keyword)」相关的记录。",
            groupVoiceLabel: keyword
        )

        let summaryJSON = Self.encodeJSON([
            "status": "ok",
            "domain": "all",
            "keyword": keyword,
            "time_scope": useTimeWindow ? timeScope : "all",
            "card_rendered": paperCard != nil,
            "total_hits": totalHits,
            "matched_domains": matchedDomains,
            "results": domainsDict,
        ])
        return ChatAgentToolExecutionOutput(
            modelResultJSON: summaryJSON,
            paperCard: paperCard,
            financeFacts: allDomainsFinanceRecord
        )
    }

    // MARK: - 1.11 系统日历（domain = "calendar"，只读；镜像事件标注可改，写走 manage_tasks）

    private func queryCalendar(timeScope: String, keyword: String?) async -> ChatAgentToolExecutionOutput {
        let now = nowProvider()
        let calendar = Calendar.current
        let window = Self.resolveDateWindow(timeScope: timeScope, now: now, calendar: calendar)
        // 日历是有界数据：开口的范围（全部 / 逾期）从近 31 天读起，无限上界收到未来 92 天
        let recentStart = calendar.date(byAdding: .day, value: -31, to: calendar.startOfDay(for: now)) ?? now
        let horizon = calendar.date(byAdding: .day, value: 92, to: now) ?? now
        let start = window.start ?? recentStart
        let end = window.end == .distantFuture ? horizon : window.end
        let scopeLabel: String
        switch (window.start == nil, window.end == .distantFuture) {
        case (true, true): scopeLabel = String(localized: "近期与未来三个月")
        case (true, false): scopeLabel = String(localized: "近 31 天")
        case (false, _): scopeLabel = ChatAgentCalendarQuery.scopeLabel(timeScope: timeScope, fallback: window.label)
        }

        let fetch = await dataProvider.fetchCalendarEvents(windowStart: start, windowEnd: end)
        let taskStates = fetch.availability == .available
            ? await ChatAgentCalendarTaskLookup.taskStates(for: fetch.events.compactMap(\.holoTaskId))
            : [:]
        return ChatAgentCalendarQuery.execute(
            ChatAgentCalendarQuery.Request(
                availability: fetch.availability,
                events: fetch.events,
                taskStates: taskStates,
                timeScope: timeScope,
                scopeLabel: scopeLabel,
                keyword: keyword,
                windowStart: start,
                windowEnd: end,
                now: now
            ),
            calendar: calendar,
            locale: .current
        )
    }

    // MARK: - 2. 深度分析触发闸门

    private func executeLaunchDeepAnalysis(args: [String: Any]) -> ChatAgentToolExecutionOutput {
        let analysisType = (args["analysis_type"] as? String) ?? "deep_analysis"
        let question = (args["question"] as? String) ?? ""
        let explicitRequest = (args["explicit_request"] as? Bool) ?? false

        let trigger = ChatAgentDeepAnalysisTrigger(
            analysisType: analysisType,
            question: question,
            explicitRequest: explicitRequest
        )

        let statusText = explicitRequest
            ? "已交由客户端启动云端深度分析，请用 1 句话简短告知用户正在后台分析，无需重复调用。"
            : "已交由客户端弹出深度分析确认卡（明示预计耗时与积分），请用 1 句话温和询问用户是否确认启动，不要声称已开始分析。"

        return ChatAgentToolExecutionOutput(
            modelResultJSON: Self.encodeJSON([
                "status": explicitRequest ? "launched" : "awaiting_user_confirmation",
                "analysis_type": analysisType,
                "explicit_request": explicitRequest,
                "message": statusText,
            ]),
            deepAnalysisRequest: trigger
        )
    }

    // MARK: - 确定性日期窗口解析（支持相对范围与 YYYY-MM-DD 具体日期）

    struct ResolvedDateWindow: Sendable {
        let start: Date?
        let end: Date
        let label: String
    }

    static func resolveDateWindow(
        timeScope: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ResolvedDateWindow {
        let todayStart = calendar.startOfDay(for: now)
        let todayEnd = calendar.date(byAdding: .day, value: 1, to: todayStart)?.addingTimeInterval(-1) ?? now
        let trimmed = timeScope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 支持日期区间 YYYY-MM-DD..YYYY-MM-DD 或 YYYY-MM-DD~YYYY-MM-DD
        if let rangeWindow = Self.parseISODateRange(trimmed, calendar: calendar) {
            return rangeWindow
        }

        // 支持具体日期 YYYY-MM-DD
        if let exactDate = Self.parseISODate(trimmed, calendar: calendar) {
            let dayStart = calendar.startOfDay(for: exactDate)
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)?.addingTimeInterval(-1) ?? dayStart
            return ResolvedDateWindow(start: dayStart, end: dayEnd, label: trimmed)
        }

        // 支持具体月份 YYYY-MM（如 2026-10）
        if let monthWindow = Self.parseISOMonth(trimmed, calendar: calendar) {
            return monthWindow
        }

        // 支持具体年份 YYYY（如 2025）
        if let yearWindow = Self.parseISOYear(trimmed, calendar: calendar) {
            return yearWindow
        }

        switch trimmed {
        case "today":
            return ResolvedDateWindow(start: todayStart, end: todayEnd, label: "今天")
        case "tomorrow":
            let tStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart
            let tEnd = calendar.date(byAdding: .day, value: 2, to: todayStart)?.addingTimeInterval(-1) ?? tStart
            return ResolvedDateWindow(start: tStart, end: tEnd, label: "明天")
        case "yesterday":
            let yStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart
            let yEnd = todayStart.addingTimeInterval(-1)
            return ResolvedDateWindow(start: yStart, end: yEnd, label: "昨天")
        case "this_week":
            let weekInterval = calendar.dateInterval(of: .weekOfYear, for: now)
            return ResolvedDateWindow(start: weekInterval?.start ?? todayStart, end: weekInterval?.end.addingTimeInterval(-1) ?? now, label: "本周")
        case "last_week":
            let thisWeekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? todayStart
            let lastWeekStart = calendar.date(byAdding: .day, value: -7, to: thisWeekStart) ?? thisWeekStart
            return ResolvedDateWindow(start: lastWeekStart, end: thisWeekStart.addingTimeInterval(-1), label: "上周")
        case "next_week":
            let thisWeekEnd = calendar.dateInterval(of: .weekOfYear, for: now)?.end ?? todayStart
            let nextWeekEnd = calendar.date(byAdding: .day, value: 7, to: thisWeekEnd)?.addingTimeInterval(-1) ?? thisWeekEnd
            return ResolvedDateWindow(start: thisWeekEnd, end: nextWeekEnd, label: "下周")
        case "this_month":
            let monthInterval = calendar.dateInterval(of: .month, for: now)
            return ResolvedDateWindow(start: monthInterval?.start ?? todayStart, end: monthInterval?.end.addingTimeInterval(-1) ?? now, label: "本月")
        case "last_month":
            let thisMonthStart = calendar.dateInterval(of: .month, for: now)?.start ?? todayStart
            let lastMonthStart = calendar.date(byAdding: .month, value: -1, to: thisMonthStart) ?? thisMonthStart
            return ResolvedDateWindow(start: lastMonthStart, end: thisMonthStart.addingTimeInterval(-1), label: "上个月")
        case "recent_7d":
            let start = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
            return ResolvedDateWindow(start: start, end: now, label: "近 7 天")
        case "recent_30d":
            let start = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
            return ResolvedDateWindow(start: start, end: now, label: "近 30 天")
        case "recent_90d":
            let start = calendar.date(byAdding: .day, value: -89, to: todayStart) ?? todayStart
            return ResolvedDateWindow(start: start, end: now, label: "近 90 天")
        case "recent_3m":
            let start = calendar.date(byAdding: .month, value: -3, to: todayStart) ?? todayStart
            return ResolvedDateWindow(start: start, end: now, label: "近 3 个月")
        case "this_year":
            let yearStart = calendar.dateInterval(of: .year, for: now)?.start ?? todayStart
            return ResolvedDateWindow(start: yearStart, end: now, label: "今年")
        case "last_year":
            let thisYearStart = calendar.dateInterval(of: .year, for: now)?.start ?? todayStart
            let lastYearStart = calendar.date(byAdding: .year, value: -1, to: thisYearStart) ?? thisYearStart
            return ResolvedDateWindow(start: lastYearStart, end: thisYearStart.addingTimeInterval(-1), label: "去年")
        case "all":
            return ResolvedDateWindow(start: nil, end: Date.distantFuture, label: "全部时间")
        case "overdue":
            return ResolvedDateWindow(start: nil, end: todayStart.addingTimeInterval(-1), label: "已逾期")
        default:
            if let dynamic = Self.parseDynamicRecentScope(trimmed, todayStart: todayStart, now: now, calendar: calendar) {
                return dynamic
            }
            let start = calendar.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
            return ResolvedDateWindow(start: start, end: now, label: "近期")
        }
    }

    // MARK: - 序列化与匹配 Helpers

    nonisolated static func localizedGoalStatus(_ rawStatus: String) -> String {
        switch rawStatus.lowercased() {
        case "active", "in_progress": return "进行中"
        case "completed", "done": return "已完成"
        case "paused": return "已暂停"
        case "archived": return "已归档"
        default: return "进行中"
        }
    }

    private static func shouldIncludeCompletedTasks(timeScope: String, queryMode: String, keyword: String?) -> Bool {
        if queryMode == "search" || queryMode == "summary" || queryMode == "trend" { return true }
        // 包含 today：避免问「今天完成了哪些事」在 list 模式下漏掉今日已完成任务
        let historicalScopes: Set<String> = ["today", "yesterday", "last_week", "last_month", "recent_7d", "recent_30d", "this_year", "all"]
        if historicalScopes.contains(timeScope) { return true }
        if let kw = keyword, kw.contains("已完成") || kw.contains("做完") || kw.contains("历史") { return true }
        return false
    }

    private static func filterTasksByWindow(
        _ tasks: [ChatAgentTaskSnapshot],
        timeScope: String,
        window: ResolvedDateWindow,
        includeCompleted: Bool,
        now: Date,
        calendar: Calendar
    ) -> [ChatAgentTaskSnapshot] {
        let startOfToday = calendar.startOfDay(for: now)
        return tasks.filter { task in
            if !includeCompleted && task.completed { return false }
            if timeScope == "all" { return true }
            if timeScope == "overdue" {
                guard let due = task.dueDate else { return false }
                return !task.completed && due < startOfToday
            }
            guard let start = window.start else { return true }
            if let due = task.dueDate, due >= start && due <= window.end {
                return true
            }
            // 纳入计划时间段：避免「今天计划做、明天截止」的任务被漏掉
            if let plannedStart = task.plannedStart, plannedStart >= start && plannedStart <= window.end {
                return true
            }
            if task.completed, let doneAt = task.completedAt, doneAt >= start && doneAt <= window.end {
                return true
            }
            return false
        }
    }

    private static func buildTaskPaperCard(
        tasks: [ChatAgentTaskSnapshot],
        timeScope: String,
        queryMode: String,
        keyword: String?,
        scopeLabel: String,
        now: Date,
        calendar: Calendar
    ) -> TaskQueryCardPayload {
        let startOfToday = calendar.startOfDay(for: now)
        let dateFmt = Self.shortDateFormatter
        let items: [TaskQueryCardItem] = tasks.prefix(12).map { task in
            let isOverdue = !task.completed && (task.dueDate.map { $0 < startOfToday } ?? false)
            var subParts: [String] = []
            if let list = task.listName, !list.isEmpty { subParts.append(list) }
            if !task.subtasks.isEmpty {
                let done = task.subtasks.filter(\.isChecked).count
                subParts.append("子步骤 \(done)/\(task.subtasks.count)")
            }
            if let desc = Self.clip(task.desc, max: 20) { subParts.append(desc) }

            let timeText: String
            if task.completed {
                timeText = task.completedAt.map { "\(dateFmt.string(from: $0)) 完成" } ?? "已完成"
            } else if let due = task.dueDate {
                timeText = dateFmt.string(from: due)
            } else {
                timeText = "无日期"
            }

            return TaskQueryCardItem(
                id: task.id.uuidString,
                entityID: task.id.uuidString,
                kind: .task,
                title: task.title,
                timeText: timeText,
                isImportant: task.isHighPriority,
                reminderText: task.reminderSummary,
                isCompleted: task.completed,
                isOverdue: isOverdue,
                subtitleTag: subParts.isEmpty ? nil : subParts.joined(separator: " · ")
            )
        }

        let pendingCount = tasks.filter { !$0.completed }.count
        let title = keyword != nil ? "「\(keyword!)」相关任务" : "\(scopeLabel)任务"
        return TaskQueryCardPayload(
            kicker: "任务日程 · \(scopeLabel)",
            title: title,
            heroValue: "\(tasks.count)",
            heroUnit: pendingCount == tasks.count ? "项待办" : "项（待办 \(pendingCount)）",
            heroAccent: pendingCount > 0,
            progressRatio: nil,
            sections: items.isEmpty ? [] : [
                TaskQueryCardSection(id: "tasks-list", title: nil, countText: "\(tasks.count) 项", items: items),
            ],
            overdueItems: [],
            isEmpty: items.isEmpty,
            emptyKicker: nil,
            emptyTitle: nil,
            emptySubtitle: nil,
            leadCaption: "共找到 \(tasks.count) 项任务。",
            groupVoiceLabel: title
        )
    }

    /// 交易的分类（含父级、商品级分类）是否包含某个词
    private static func matchesCategoryTerm(_ tx: ChatAgentTransactionSnapshot, lowerTerm: String, categoryNamesByID: [UUID: String]) -> Bool {
        let txCats = [tx.categoryName, tx.parentCategoryName].compactMap { $0?.lowercased() }
        let itemCats = tx.lineItems.compactMap { item -> String? in
            let name = item.categoryId.flatMap { categoryNamesByID[$0] } ?? item.categoryCandidate
            return name?.lowercased()
        }
        return (txCats + itemCats).contains { $0.contains(lowerTerm) }
    }

    private static func transactionMatches(_ tx: ChatAgentTransactionSnapshot, lowerKeyword: String) -> Bool {
        if tx.categoryName.lowercased().contains(lowerKeyword) { return true }
        if tx.parentCategoryName?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.note?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.remark?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.accountName?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.projectName?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.receiptMeta?.merchant?.lowercased().contains(lowerKeyword) == true { return true }
        if tx.tags.contains(where: { $0.lowercased().contains(lowerKeyword) }) { return true }
        if tx.lineItems.contains(where: { item in
            item.rawName.lowercased().contains(lowerKeyword)
                || item.normalizedName.lowercased().contains(lowerKeyword)
                || (item.brand?.lowercased().contains(lowerKeyword) == true)
                || (item.merchant?.lowercased().contains(lowerKeyword) == true)
                || (item.specText?.lowercased().contains(lowerKeyword) == true)
                || (item.categoryCandidate?.lowercased().contains(lowerKeyword) == true)
        }) {
            return true
        }
        return false
    }

    private static func thoughtMatches(_ thought: ChatAgentThoughtSnapshot, lowerKeyword: String) -> Bool {
        if thought.content.lowercased().contains(lowerKeyword) { return true }
        if thought.mood?.lowercased().contains(lowerKeyword) == true { return true }
        if thought.tags.contains(where: { $0.lowercased().contains(lowerKeyword) }) { return true }
        if thought.topics.contains(where: { $0.lowercased().contains(lowerKeyword) }) { return true }
        return false
    }

    private static func goalMatches(_ goal: ChatAgentGoalSnapshot, lowerKeyword: String) -> Bool {
        if goal.title.lowercased().contains(lowerKeyword) { return true }
        if goal.summary?.lowercased().contains(lowerKeyword) == true { return true }
        if goal.desiredOutcome?.lowercased().contains(lowerKeyword) == true { return true }
        if goal.motivation?.lowercased().contains(lowerKeyword) == true { return true }
        if goal.linkedTaskSummaries.contains(where: { $0.lowercased().contains(lowerKeyword) }) { return true }
        if goal.linkedHabitSummaries.contains(where: { $0.lowercased().contains(lowerKeyword) }) { return true }
        return false
    }

    private static func serializeTask(_ task: ChatAgentTaskSnapshot, now: Date, calendar: Calendar) -> [String: Any] {
        let startOfToday = calendar.startOfDay(for: now)
        let isOverdue = !task.completed && (task.dueDate.map { $0 < startOfToday } ?? false)
        var dict: [String: Any] = [
            "title": task.title,
            "completed": task.completed,
            "priority": task.priorityLabel,
            "overdue": isOverdue,
        ]
        if let desc = Self.clip(task.desc, max: 160) { dict["desc"] = desc }
        if let due = task.dueDate {
            dict["due_date"] = task.isAllDay ? Self.fullDateFormatter.string(from: due) : Self.dateTimeFormatter.string(from: due)
        }
        if let doneAt = task.completedAt {
            dict["completed_at"] = Self.dateTimeFormatter.string(from: doneAt)
        }
        if let list = task.listName, !list.isEmpty { dict["list"] = list }
        if let goal = task.goalTitle, !goal.isEmpty { dict["goal"] = goal }
        // 带计划时间段的任务就是「Holo 日历」上的镜像事件：时间段与 task_id 一并给出，供 manage_tasks 精确锁定
        if let plannedStart = task.plannedStart, let plannedEnd = task.plannedEnd {
            dict["planned_start"] = Self.dateTimeFormatter.string(from: plannedStart)
            dict["planned_end"] = Self.dateTimeFormatter.string(from: plannedEnd)
            dict["task_id"] = task.id.uuidString
            if let synced = task.calendarSynced { dict["calendar_synced"] = synced }
        }
        if !task.tags.isEmpty { dict["tags"] = Array(task.tags.prefix(5)) }
        if !task.subtasks.isEmpty {
            dict["subtasks"] = task.subtasks.prefix(8).map { sub in
                ["title": sub.title, "checked": sub.isChecked] as [String: Any]
            }
        }
        return dict
    }

    private static func serializeHabit(_ habit: ChatAgentHabitSnapshot, maxRecords: Int = 7) -> [String: Any] {
        var dict: [String: Any] = [
            "name": habit.name,
            "type": habit.isNumeric ? (habit.isMeasureType ? "测量" : "数值") : "打卡",
            "frequency": habit.frequencyLabel,
            "completed_today": habit.isCompletedToday,
            "streak_days": habit.streakDays,
            "completion_rate_7d": Int(habit.completionRate7d.rounded()),
            "completion_rate_30d": Int(habit.completionRate30d.rounded()),
            "paused": habit.isPaused,
        ]
        if let unit = habit.unit, !unit.isEmpty { dict["unit"] = unit }
        if let desc = Self.clip(habit.descriptionText, max: 120) { dict["description"] = desc }
        if let target = habit.targetSummary { dict["target"] = target }
        if habit.windowDaysCount > 0 {
            dict["window_days"] = habit.windowDaysCount
            dict["window_completed_days"] = habit.windowCompletedDays
            dict["window_recorded_days"] = habit.windowRecordedDays
            dict["total_records_in_window"] = habit.totalRecordCountInWindow
        }
        if let totalVal = habit.windowTotalValue {
            dict["window_total_value"] = Self.round2(totalVal)
        }
        if let avgVal = habit.windowDailyAverage {
            dict["window_daily_avg"] = Self.round2(avgVal)
        }
        if !habit.recentRecords.isEmpty {
            let sliced = Array(habit.recentRecords.prefix(maxRecords))
            dict["records_truncated"] = max(habit.totalRecordCountInWindow, habit.recentRecords.count) > sliced.count
            dict["recent_records"] = sliced.map { rec in
                var r: [String: Any] = [
                    "date": Self.fullDateFormatter.string(from: rec.date),
                    "completed": rec.isCompleted,
                ]
                if let val = rec.value { r["value"] = Self.round2(val) }
                if let note = Self.clip(rec.note, max: 100) { r["note"] = note }
                return r
            }
        }
        return dict
    }

    private static func serializeGoal(_ goal: ChatAgentGoalSnapshot) -> [String: Any] {
        var dict: [String: Any] = [
            "title": goal.title,
            "status": Self.localizedGoalStatus(goal.status),
            "progress_state": goal.progressStateLabel,
        ]
        if let summary = Self.clip(goal.summary, max: 160) { dict["summary"] = summary }
        if let outcome = Self.clip(goal.desiredOutcome, max: 120) { dict["desired_outcome"] = outcome }
        if let motivation = Self.clip(goal.motivation, max: 100) { dict["motivation"] = motivation }
        if let deadline = goal.deadline { dict["deadline"] = Self.fullDateFormatter.string(from: deadline) }
        if let pct = goal.progressPercent { dict["progress_percent"] = pct }
        if let metric = goal.metricSummary { dict["metric"] = metric }
        if !goal.linkedTaskSummaries.isEmpty { dict["linked_tasks"] = Array(goal.linkedTaskSummaries.prefix(6)) }
        if !goal.linkedHabitSummaries.isEmpty { dict["linked_habits"] = Array(goal.linkedHabitSummaries.prefix(5)) }
        return dict
    }

    private static func serializeTransaction(
        _ tx: ChatAgentTransactionSnapshot,
        objectTagNames: Set<String>,
        categoryNamesByID: [UUID: String] = [:]
    ) -> [String: Any] {
        var dict: [String: Any] = [
            "transaction_id": tx.id.uuidString,
            "date": Self.fullDateFormatter.string(from: tx.date),
            "type": tx.isRefund ? "退款" : (tx.isExpense ? "支出" : (tx.isIncome ? "收入" : "其他")),
            "amount": Self.round2(tx.amount),
            "category": tx.parentCategoryName != nil ? "\(tx.parentCategoryName!)/\(tx.categoryName)" : tx.categoryName,
        ]
        if let note = Self.clip(ReceiptPrivacySanitizer.sanitizeText(tx.note), max: 100) { dict["note"] = note }
        if let remark = Self.clip(ReceiptPrivacySanitizer.sanitizeText(tx.remark), max: 120) { dict["remark"] = remark }
        if let account = tx.accountName, !account.isEmpty { dict["account"] = account }
        if let project = tx.projectName, !project.isEmpty { dict["project"] = project }
        if tx.refundedAmount > 0 {
            dict["refunded_amount"] = Self.round2(tx.refundedAmount)
            dict["net_amount"] = Self.round2(max(0, tx.amount - tx.refundedAmount))
            dict["has_unallocated_refund"] = tx.amount > tx.refundedAmount
        }
        if !tx.tags.isEmpty {
            let objects = tx.tags.filter { objectTagNames.contains($0) }
            let normalTags = tx.tags.filter { !objectTagNames.contains($0) }
            if !objects.isEmpty { dict["objects"] = objects }
            if !normalTags.isEmpty { dict["tags"] = normalTags }
        }
        if !tx.lineItems.isEmpty {
            let ledgerItems = tx.lineItems.map {
                ReceiptLedgerItem.make(
                    from: $0,
                    fallbackMerchant: tx.receiptMeta?.merchant ?? tx.note,
                    categoryNamesByID: categoryNamesByID
                )
            }
            let itemsPaidSum = ledgerItems.reduce(0.0) { $0 + ReceiptLineItemAnalyticsEngine.decimalToDouble($1.paidAmount) }
            let residual = max(0, Self.round2(tx.amount - itemsPaidSum))
            if let meta = tx.receiptMeta {
                dict["receipt_meta"] = [
                    "merchant": ReceiptPrivacySanitizer.sanitizeText(meta.merchant) ?? "",
                    "allocation_mode": meta.allocationModeRaw,
                    "shipping_fee": Self.round2(ReceiptLineItemAnalyticsEngine.decimalToDouble(meta.shippingFee)),
                    "discount_total": Self.round2(ReceiptLineItemAnalyticsEngine.decimalToDouble(meta.discountTotal)),
                    "residual_amount": Self.round2(max(residual, ReceiptLineItemAnalyticsEngine.decimalToDouble(meta.residualAmount))),
                ] as [String: Any]
            }
            if residual > 0.005 {
                dict["residual_amount"] = residual
            }
            dict["line_items_note"] = "paid_amount 为该行实付总价（严禁再乘 quantity）；主账单 amount 已含所有商品，严禁相加双计。"
            dict["line_items"] = ledgerItems.map { item -> [String: Any] in
                var entry: [String: Any] = [
                    "name": item.normalizedName,
                    "raw_name": item.rawName,
                    "quantity": item.quantity,
                    "paid_amount": Self.round2(ReceiptLineItemAnalyticsEngine.decimalToDouble(item.paidAmount)),
                    "needs_review": item.needsReview,
                ]
                if let brand = item.brand { entry["brand"] = brand }
                if let spec = item.specText { entry["spec_text"] = spec }
                if let perPack = item.perPackPaidAmount { entry["per_pack_paid_amount"] = perPack }
                if let stdAmt = item.standardAmount, let stdUnit = item.standardUnit {
                    entry["standard_amount"] = stdAmt
                    entry["standard_unit"] = stdUnit
                }
                if let uPrice = item.unitPricePerStandard { entry["unit_price_per_standard"] = uPrice }
                if let jin = item.unitPricePerJin { entry["unit_price_per_jin"] = jin }
                if let uLabel = item.unitPriceLabel { entry["unit_price_label"] = uLabel }
                if let cat = item.categoryName { entry["category"] = cat }
                if let hint = item.reviewHint { entry["review_hint"] = hint }
                return entry
            }
        }
        return dict
    }

    // MARK: - 购物小账桥接与序列化

    private static func cleanOptionalArg(_ raw: Any?) -> String? {
        guard let str = raw as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func formatCurrencyCompact(_ value: Double) -> String {
        let rounded = round2(value)
        if rounded.rounded() == rounded {
            return String(format: "%.0f", rounded)
        }
        return String(format: "%.2f", rounded)
    }

    private static func parseDynamicRecentScope(
        _ text: String,
        todayStart: Date,
        now: Date,
        calendar: Calendar
    ) -> ResolvedDateWindow? {
        guard text.hasPrefix("recent_"), text.count > 8 else { return nil }
        let body = String(text.dropFirst(7))
        if body.hasSuffix("d"), let days = Int(body.dropLast()), (1...730).contains(days) {
            let start = calendar.date(byAdding: .day, value: -(days - 1), to: todayStart) ?? todayStart
            return ResolvedDateWindow(start: start, end: now, label: "近 \(days) 天")
        }
        if body.hasSuffix("m"), let months = Int(body.dropLast()), (1...24).contains(months) {
            let start = calendar.date(byAdding: .month, value: -months, to: todayStart) ?? todayStart
            return ResolvedDateWindow(start: start, end: now, label: "近 \(months) 个月")
        }
        return nil
    }

    nonisolated private static func buildReceiptLedgerTransactions(
        from snapshots: [ChatAgentTransactionSnapshot],
        categoryNamesByID: [UUID: String]
    ) -> [ReceiptLedgerTransaction] {
        // 汇总独立退款行（若原支出快照尚未挂载 refundedAmount 时兜底关联）
        var refundsByOriginal: [UUID: Decimal] = [:]
        for tx in snapshots where tx.isRefund {
            if let origId = tx.refundOfTransactionId {
                refundsByOriginal[origId, default: 0] += Decimal(tx.amount)
            }
        }
        return snapshots.filter(\.isExpense).map { tx in
            let merchant = ReceiptPrivacySanitizer.sanitizeText(tx.receiptMeta?.merchant ?? tx.note)
            let items = tx.lineItems.map {
                ReceiptLedgerItem.make(
                    from: $0,
                    fallbackMerchant: merchant,
                    categoryNamesByID: categoryNamesByID
                )
            }
            let effectiveRefund = max(
                Decimal(tx.refundedAmount),
                refundsByOriginal[tx.id] ?? 0
            )
            return ReceiptLedgerTransaction(
                transactionId: tx.id,
                date: tx.date,
                merchant: merchant,
                note: tx.note,
                remark: tx.remark,
                categoryName: tx.categoryName,
                parentCategoryName: tx.parentCategoryName,
                accountName: tx.accountName,
                projectName: tx.projectName,
                tags: tx.tags,
                grossAmount: Decimal(tx.amount),
                refundedAmount: effectiveRefund,
                allocationModeRaw: tx.receiptMeta?.allocationModeRaw ?? "exact",
                shippingFee: tx.receiptMeta?.shippingFee ?? 0,
                discountTotal: tx.receiptMeta?.discountTotal ?? 0,
                metaResidualAmount: tx.receiptMeta?.residualAmount ?? 0,
                lineItems: items
            )
        }
    }

    private static func serializeCoverage(_ cov: ReceiptCoverageSummary) -> [String: Any] {
        var dict: [String: Any] = [
            "total_expense_transactions": cov.totalExpenseTransactions,
            "transactions_with_line_items": cov.transactionsWithLineItems,
            "transactions_without_line_items": cov.transactionsWithoutLineItems,
            "fully_refunded_excluded": cov.fullyRefundedTransactionsExcluded,
            "total_expense_amount": cov.totalExpenseAmount,
            "itemized_paid_amount": cov.itemizedPaidAmount,
            "unitemized_transaction_amount": cov.unitemizedTransactionAmount,
            "partial_residual_amount": cov.partialResidualAmount,
            "unallocated_refund_amount": cov.unallocatedRefundAmount,
            "needs_review_item_count": cov.needsReviewItemCount,
            "transaction_coverage_percent": cov.transactionCoveragePercent,
            "amount_coverage_percent": cov.amountCoveragePercent,
            "has_partial_recognition": cov.hasPartialRecognition,
        ]
        if let note = cov.missingDetailDisclaimer { dict["disclaimer"] = note }
        return dict
    }

    private static func serializeTraceableReceipt(_ r: ReceiptTraceableRecord) -> [String: Any] {
        var dict: [String: Any] = [
            "transaction_id": r.transactionId.uuidString,
            "date": Self.fullDateFormatter.string(from: r.date),
            "category": r.category,
            "gross_amount": r.grossAmount,
            "refunded_amount": r.refundedAmount,
            "net_amount": r.netAmount,
            "has_unallocated_refund": r.hasUnallocatedRefund,
            "residual_amount": r.residualAmount,
            "allocation_mode": r.allocationMode,
            "has_line_items": r.hasLineItems,
        ]
        if let m = r.merchant { dict["merchant"] = m }
        if let a = r.account { dict["account"] = a }
        if let p = r.project { dict["project"] = p }
        dict["line_items"] = r.lineItems.map { item -> [String: Any] in
            var entry: [String: Any] = [
                "name": item.name,
                "raw_name": item.rawName,
                "quantity": item.quantity,
                "paid_amount": item.paidAmount,
                "list_amount": item.listAmount,
                "currency_code": item.currencyCode,
                "is_ancillary_fee": item.isAncillaryFee,
                "is_free_gift": item.isFreeGift,
                "needs_review": item.needsReview,
            ]
            if let b = item.brand { entry["brand"] = b }
            if let s = item.specText { entry["spec_text"] = s }
            if let pp = item.perPackPaidAmount { entry["per_pack_paid_amount"] = pp }
            if let std = item.standardAmount, let u = item.standardUnit {
                entry["standard_amount"] = std
                entry["standard_unit"] = u
            }
            if let up = item.unitPricePerStandard { entry["unit_price_per_standard"] = up }
            if let jin = item.unitPricePerJin { entry["unit_price_per_jin"] = jin }
            if let lbl = item.unitPriceLabel { entry["unit_price_label"] = lbl }
            if let cat = item.category { entry["category"] = cat }
            return entry
        }
        return dict
    }

    private static func serializeOccurrence(_ o: ReceiptItemOccurrence) -> [String: Any] {
        var d: [String: Any] = [
            "transaction_id": o.transactionId.uuidString,
            "date": Self.fullDateFormatter.string(from: o.date),
            "item_name": o.itemName,
            "quantity": o.quantity,
            "paid_amount": o.paidAmount,
            "list_amount": o.listAmount,
            "discount_amount": o.discountAmount,
            "currency_code": o.currencyCode,
            "includes_free_gift": o.includesFreeGift,
            "merged_line_count": o.mergedLineCount,
            "has_unallocated_refund": o.hasUnallocatedRefund,
        ]
        if let m = o.merchant { d["merchant"] = m }
        if let b = o.brand { d["brand"] = b }
        if let s = o.specText { d["spec_text"] = s }
        if let pp = o.perPackPaidAmount { d["per_pack_paid_amount"] = pp }
        if let u = o.standardUnit { d["standard_unit"] = u }
        if let up = o.unitPricePerStandard { d["unit_price_per_standard"] = up }
        if let lup = o.listUnitPricePerStandard { d["list_unit_price_per_standard"] = lup }
        if let jin = o.unitPricePerJin { d["unit_price_per_jin"] = jin }
        if let lbl = o.unitPriceLabel { d["unit_price_label"] = lbl }
        if let r = o.incomparableReason { d["incomparable_reason"] = r }
        return d
    }

    private static func serializeFrequency(_ f: ItemFrequencyAnalysis) -> [String: Any] {
        var dict: [String: Any] = [
            "keyword": f.keyword,
            "purchase_count": f.purchaseCount,
            "purchase_day_count": f.purchaseDayCount,
            "total_quantity": f.totalQuantity,
            "total_paid": f.totalPaid,
            "interval_days": f.intervalDays,
            "needs_user_disambiguation": f.needsUserDisambiguation,
            "candidate_variants": f.candidateVariants,
            "has_unallocated_refund_on_matches": f.hasUnallocatedRefundOnMatches,
            "note": f.intervalVsConsumptionNote,
            "coverage": serializeCoverage(f.coverage),
            "samples": f.sampleRecords.map(serializeOccurrence),
        ]
        if let ws = f.windowStart { dict["window_start"] = Self.fullDateFormatter.string(from: ws) }
        if let we = f.windowEnd { dict["window_end"] = Self.fullDateFormatter.string(from: we) }
        if let fp = f.firstPurchasedAt { dict["first_purchased_at"] = Self.fullDateFormatter.string(from: fp) }
        if let lp = f.lastPurchasedAt { dict["last_purchased_at"] = Self.fullDateFormatter.string(from: lp) }
        if let u = f.quantityUnitHint { dict["quantity_unit"] = u }
        if let med = f.medianIntervalDays { dict["median_interval_days"] = med }
        if let avg = f.averageIntervalDays { dict["average_interval_days"] = avg }
        if let mn = f.minIntervalDays { dict["min_interval_days"] = mn }
        if let mx = f.maxIntervalDays { dict["max_interval_days"] = mx }
        return dict
    }

    private static func serializePriceHistory(_ p: ItemPriceHistoryAnalysis) -> [String: Any] {
        var dict: [String: Any] = [
            "keyword": p.keyword,
            "needs_user_disambiguation": p.needsUserDisambiguation,
            "coverage": serializeCoverage(p.coverage),
            "variant_groups": p.variantGroups.map { group -> [String: Any] in
                var gDict: [String: Any] = [
                    "display_title": group.displayTitle,
                    "confidence": group.confidence,
                    "purchase_count": group.purchaseCount,
                    "trend": group.trend,
                    "price_basis_note": group.priceBasisNote,
                    "qualifiers": group.qualifiers,
                    "recent_records": group.recentRecords.map(serializeOccurrence),
                ]
                if let b = group.brand { gDict["brand"] = b }
                if let lowT = group.lowestTotalRecord { gDict["lowest_total_record"] = serializeOccurrence(lowT) }
                if let lowU = group.lowestUnitPriceRecord { gDict["lowest_unit_price_record"] = serializeOccurrence(lowU) }
                if let comp = group.latestComparison {
                    var cDict: [String: Any] = [
                        "previous": serializeOccurrence(comp.previous),
                        "latest": serializeOccurrence(comp.latest),
                        "line_paid_diff": comp.linePaidDiff,
                        "unit_price_comparable": comp.unitPriceComparable,
                    ]
                    if let pct = comp.linePaidChangePercent { cDict["line_paid_change_percent"] = pct }
                    if let ppDiff = comp.perPackDiff { cDict["per_pack_diff"] = ppDiff }
                    if let u = comp.standardUnit { cDict["standard_unit"] = u }
                    if let uDiff = comp.unitPriceDiffPerStandard { cDict["unit_price_diff_per_standard"] = uDiff }
                    if let jDiff = comp.unitPriceDiffPerJin { cDict["unit_price_diff_per_jin"] = jDiff }
                    if let uPct = comp.unitPriceChangePercent { cDict["unit_price_change_percent"] = uPct }
                    if let luDiff = comp.listUnitPriceDiffPerStandard { cDict["list_unit_price_diff_per_standard"] = luDiff }
                    if let luPct = comp.listUnitPriceChangePercent { cDict["list_unit_price_change_percent"] = luPct }
                    if let attr = comp.priceChangeAttribution { cDict["price_change_attribution"] = attr }
                    if let reason = comp.incomparableReason { cDict["incomparable_reason"] = reason }
                    gDict["latest_comparison"] = cDict
                }
                return gDict
            },
        ]
        if let reason = p.disambiguationReason { dict["disambiguation_reason"] = reason }
        return dict
    }

    private static func serializeStructure(_ s: ItemStructureAnalysis) -> [String: Any] {
        var dict: [String: Any] = [
            "denominator_total_expense": s.denominatorTotalExpense,
            "all_item_count": s.allItemCount,
            "top3_paid_total": s.top3PaidTotal,
            "top3_share_of_scoped_expense_percent": s.top3ShareOfScopedExpensePercent,
            "remaining_line_count": s.remainingLineCount,
            "remaining_items_count": s.remainingQuantityTotal,
            "remaining_items_paid_total": s.remainingPaidTotal,
            "excluded_ancillary_count": s.excludedAncillaryCount,
            "excluded_ancillary_paid": s.excludedAncillaryPaid,
            "has_mixed_currencies": s.hasMixedCurrencies,
            "currencies": s.currencies,
            "coverage": serializeCoverage(s.coverage),
            "top_items": s.topItems.map { item -> [String: Any] in
                [
                    "name": item.displayTitle,
                    "total_paid": item.totalPaid,
                    "purchase_count": item.purchaseCount,
                    "purchase_day_count": item.purchaseDayCount,
                    "total_quantity": item.totalQuantity,
                    "share_of_scoped_expense_percent": item.shareOfScopedExpensePercent,
                    "share_of_itemized_paid_percent": item.shareOfItemizedPaidPercent,
                    "has_unallocated_refund": item.hasUnallocatedRefund,
                ]
            },
        ]
        if !s.periodComparison.isEmpty {
            dict["period_comparison"] = s.periodComparison.prefix(15).map { entry -> [String: Any] in
                var eDict: [String: Any] = [
                    "name": entry.displayTitle,
                    "current_paid": entry.currentPaid,
                    "previous_paid": entry.previousPaid,
                    "amount_delta": entry.amountDelta,
                    "current_frequency": entry.currentFrequency,
                    "previous_frequency": entry.previousFrequency,
                    "frequency_delta": entry.frequencyDelta,
                    "current_quantity": entry.currentQuantity,
                    "previous_quantity": entry.previousQuantity,
                    "quantity_delta": entry.quantityDelta,
                    "driver_summary": entry.driverSummary,
                ]
                if let u = entry.standardUnit { eDict["standard_unit"] = u }
                if let cu = entry.currentAvgUnitPrice { eDict["current_avg_unit_price"] = cu }
                if let pu = entry.previousAvgUnitPrice { eDict["previous_avg_unit_price"] = pu }
                if let du = entry.unitPriceDelta { eDict["unit_price_delta"] = du }
                return eDict
            }
            dict["more_frequent_items"] = s.moreFrequentItems.prefix(10).map { entry -> [String: Any] in
                [
                    "name": entry.displayTitle,
                    "previous_frequency": entry.previousFrequency,
                    "current_frequency": entry.currentFrequency,
                    "frequency_delta": entry.frequencyDelta,
                    "quantity_delta": entry.quantityDelta,
                    "amount_delta": entry.amountDelta,
                    "driver_summary": entry.driverSummary,
                ]
            }
        }
        return dict
    }

    private static func serializeReplenishment(_ r: ReplenishmentSuggestion) -> [String: Any] {
        var dict: [String: Any] = [
            "keyword": r.keyword,
            "can_suggest_default_date": r.canSuggestDefaultDate,
            "sample_day_count": r.sampleDayCount,
            "sample_purchase_count": r.samplePurchaseCount,
            "is_high_volatility": r.isHighVolatility,
            "is_possible_stockpiling": r.isPossibleStockpiling,
            "has_historical_stockpiling_interval": r.hasHistoricalStockpilingInterval,
            "is_overdue_window": r.isOverdueWindow,
            "overdue_days": r.overdueDays,
            "uncertainty_reasons": r.uncertaintyReasons,
            "cannot_assert_inventory": r.cannotAssertInventory,
            "requires_user_confirmation": r.requiresUserConfirmation,
            "reminder_created": r.reminderCreated,
            "summary_note": r.summaryNote,
        ]
        if let med = r.basisMedianIntervalDays { dict["basis_median_interval_days"] = med }
        if let adj = r.adjustedMedianIntervalDays { dict["adjusted_median_interval_days"] = adj }
        if let exp = r.estimatedExpectedDate { dict["estimated_expected_date"] = Self.fullDateFormatter.string(from: exp) }
        if let last = r.lastPurchasedAt { dict["last_purchased_at"] = Self.fullDateFormatter.string(from: last) }
        if let sug = r.suggestedRestockDate { dict["suggested_restock_date"] = Self.fullDateFormatter.string(from: sug) }
        if let ws = r.windowStartDate { dict["window_start_date"] = Self.fullDateFormatter.string(from: ws) }
        if let we = r.windowEndDate { dict["window_end_date"] = Self.fullDateFormatter.string(from: we) }
        return dict
    }

    private static func serializeThought(_ thought: ChatAgentThoughtSnapshot, maxContentLength: Int) -> [String: Any] {
        let clipped = Self.clip(thought.content, max: maxContentLength) ?? ""
        var dict: [String: Any] = [
            "thought_id": thought.id.uuidString,
            "date": Self.dateTimeFormatter.string(from: thought.createdAt),
            "content": clipped,
            "content_truncated": thought.content.count > maxContentLength,
            "original_length": thought.content.count,
        ]
        if let mood = thought.mood, !mood.isEmpty { dict["mood"] = mood }
        if !thought.tags.isEmpty { dict["tags"] = Array(thought.tags.prefix(6)) }
        if !thought.topics.isEmpty { dict["topics"] = Array(thought.topics.prefix(4)) }
        return dict
    }

    private static func serializeAnniversary(_ ann: ChatAgentAnniversarySnapshot) -> [String: Any] {
        var dict: [String: Any] = [
            "title": ann.title,
            "type": ann.typeLabel,
            "original_date": Self.fullDateFormatter.string(from: ann.originalDate),
            "original_year": ann.originalYear,
            "anniversary_number": ann.anniversaryNumber,
            "next_date": Self.fullDateFormatter.string(from: ann.nextOccurrenceDate),
            "days_from_today": ann.daysFromToday,
            "repeat_yearly": ann.repeatYearly,
            "is_lunar": ann.isLunar,
            "reminder_enabled": ann.reminderEnabled,
        ]
        if let lunar = ann.lunarDateText { dict["lunar_date_text"] = lunar }
        if let note = Self.clip(ann.note, max: 140) { dict["note"] = note }
        return dict
    }

    private static func clip(_ raw: String?, max: Int) -> String? {
        guard let raw else { return nil }
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        if normalized.count <= max { return normalized }
        return String(normalized.prefix(max)) + "…"
    }

    private static func round2(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    private static func parseExcludeTerms(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        let separators = CharacterSet(charactersIn: ",，、;；|/")
        return raw.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    private static func parseISODateRange(_ text: String, calendar: Calendar) -> ResolvedDateWindow? {
        let delimiter = text.contains("..") ? ".." : (text.contains("~") ? "~" : nil)
        guard let delimiter else { return nil }
        let parts = text.components(separatedBy: delimiter).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2,
              let startDate = parseISODate(parts[0], calendar: calendar),
              let endDate = parseISODate(parts[1], calendar: calendar) else {
            return nil
        }
        let s = calendar.startOfDay(for: min(startDate, endDate))
        let eStart = calendar.startOfDay(for: max(startDate, endDate))
        let e = calendar.date(byAdding: .day, value: 1, to: eStart)?.addingTimeInterval(-1) ?? eStart
        return ResolvedDateWindow(start: s, end: e, label: "\(parts[0]) 至 \(parts[1])")
    }

    private static func parseISOMonth(_ text: String, calendar: Calendar) -> ResolvedDateWindow? {
        let parts = text.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              (1900...2100).contains(year),
              (1...12).contains(month),
              let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let interval = calendar.dateInterval(of: .month, for: start) else {
            return nil
        }
        return ResolvedDateWindow(
            start: interval.start,
            end: interval.end.addingTimeInterval(-1),
            label: "\(year)年\(month)月"
        )
    }

    private static func parseISOYear(_ text: String, calendar: Calendar) -> ResolvedDateWindow? {
        guard text.count == 4,
              let year = Int(text),
              (1900...2100).contains(year),
              let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let interval = calendar.dateInterval(of: .year, for: start) else {
            return nil
        }
        return ResolvedDateWindow(
            start: interval.start,
            end: interval.end.addingTimeInterval(-1),
            label: "\(year)年"
        )
    }

    private static func parseISODate(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1900...2100).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    private static var fullDateFormatter: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    private static var shortDateFormatter: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f
    }

    private static var dateTimeFormatter: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }

    // MARK: - 1.10 长期记忆按需深查（domain = "memory"）

    private func queryMatters(keyword: String?) async -> ChatAgentToolExecutionOutput {
        let allMatters = await dataProvider.fetchMatters()
        let lowerKw = keyword?.lowercased()
        let filtered = allMatters.filter { matter in
            guard let lowerKw, !lowerKw.isEmpty else { return true }
            if matter.title.lowercased().contains(lowerKw) { return true }
            if matter.typeLabel?.lowercased().contains(lowerKw) == true { return true }
            return matter.activeOpenLoops.contains { $0.title.lowercased().contains(lowerKw) }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let serialized: [[String: Any]] = filtered.prefix(20).map { m in
            var dict: [String: Any] = [
                "title": m.title,
                "status": m.lifecycleLabel,
                "open_loops_count": m.activeOpenLoops.count,
                "open_loops": m.activeOpenLoops.prefix(8).map { loop -> [String: Any] in
                    [
                        "title": loop.title,
                        "state": loop.stateLabel,
                        "linked_to_task": loop.isLinkedToTask,
                    ]
                },
            ]
            if let typeLabel = m.typeLabel, !typeLabel.isEmpty { dict["type"] = typeLabel }
            if let targetDate = m.targetDate { dict["target_date"] = formatter.string(from: targetDate) }
            return dict
        }
        return ChatAgentToolExecutionOutput(
            modelResultJSON: Self.encodeJSON([
                "domain": "matters",
                "count": filtered.count,
                "matters": serialized,
            ])
        )
    }

    private func queryMemories(keyword: String?) async -> ChatAgentToolExecutionOutput {
        let query = keyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let refs = await memorySearchHandler(query, 6)
        if refs.isEmpty {
            return ChatAgentToolExecutionOutput(
                modelResultJSON: Self.encodeJSON([
                    "status": "empty",
                    "domain": "memory",
                    "count": 0,
                    "message": "当前记忆库中未找到与此话题直接相关的历史记忆，请仅基于当前对话回答，不要编造。",
                ]),
                stepDetail: "暂无相关记忆",
                dataSource: nil,
                recalledMemories: []
            )
        }

        let items: [[String: Any]] = refs.map { ref in
            [
                "memory_id": ref.id,
                "title": ref.title,
                "summary": ref.summary,
            ]
        }
        return ChatAgentToolExecutionOutput(
            modelResultJSON: Self.encodeJSON([
                "status": "ok",
                "domain": "memory",
                "count": refs.count,
                "memories": items,
                "instruction": "若在最终回答中实际使用了上述记忆，请在回答末尾追加 [[HOLO_MEMORY_IDS:id1,id2]]。严禁编造上述结果中未出现的具体记录日期或原始对话原话；用户追问出处时可引导在「记忆中心」查看详情。",
            ]),
            stepDetail: "命中 \(refs.count) 条",
            dataSource: nil,
            recalledMemories: refs
        )
    }

    // MARK: - 思考胶囊元数据提炼

    private static func enrichTraceMetadata(
        output: ChatAgentToolExecutionOutput,
        toolCall: ChatAgentToolCall,
        domainLabel: String?
    ) -> ChatAgentToolExecutionOutput {
        // 已显式提供（如 memory 深查或失败）直接保留
        if output.stepDetail != nil || output.dataSource != nil || !output.recalledMemories.isEmpty || output.isError {
            return output
        }

        guard let data = output.modelResultJSON.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return output
        }

        let status = (json["status"] as? String)?.lowercased() ?? "ok"
        let isWriteTool = toolCall.function.name != ChatAgentToolName.queryLifeData.rawValue
            && toolCall.function.name != ChatAgentToolName.launchDeepAnalysis.rawValue
        let failed = (status == "error")
            || (isWriteTool && (status == "needs_clarification" || status == "not_found" || status == "not_written"))

        var detail: String?
        if status == "needs_clarification" {
            detail = "需补充信息"
        } else if isWriteTool && status == "not_found" {
            detail = "未找到"
        } else if status == "awaiting_user_confirmation" || status == "pending_confirmation" {
            detail = "等待确认"
        } else if status == "already_running" {
            detail = "已有进行中专注"
        } else if status == "not_written" {
            detail = "未写入"
        } else if status == "error" {
            detail = "未完成"
        } else if domainLabel == "账单",
           let txCount = (json["transactions_total_count"] as? Int) ?? (json["expense_count"] as? Int) {
            let excludedCount = (json["excluded_count"] as? Int) ?? 0
            if txCount == 0 && excludedCount == 0 {
                detail = "无记录"
            } else if excludedCount > 0 {
                detail = "\(txCount) 笔（已剔除 \(excludedCount) 笔）"
            } else {
                detail = "\(txCount) 笔"
            }
        } else if let count = (json["total_count"] as? Int) ?? (json["count"] as? Int) ?? (json["matched_count"] as? Int) {
            if count == 0 {
                detail = "无记录"
            } else if domainLabel == "账单" {
                detail = "\(count) 笔"
            } else {
                detail = "\(count) 条"
            }
        } else if let items = json["items"] as? [[String: Any]] {
            detail = items.isEmpty ? "无记录" : "\(items.count) 条"
        } else if status == "empty" {
            detail = "无记录"
        } else if status == "pending_confirmation" {
            detail = "等待确认"
        } else if status == "ok" {
            detail = "已读取"
        }

        var dataSource: ChatThinkingDataSource?
        if !isWriteTool, let domainLabel, domainLabel != "记忆", domainLabel != "深度分析", !failed {
            let scopeText = readableScopeLabel(from: toolCall)
            let summaryParts = [scopeText, detail].compactMap { $0 }.filter { !$0.isEmpty }
            let summary = summaryParts.isEmpty ? "已查询" : summaryParts.joined(separator: " · ")
            dataSource = ChatThinkingDataSource(domainLabel: domainLabel, summary: summary)
        }

        return ChatAgentToolExecutionOutput(
            modelResultJSON: output.modelResultJSON,
            paperCard: output.paperCard,
            writtenAction: output.writtenAction,
            focusCard: output.focusCard,
            actionReceipt: output.actionReceipt,
            dangerConfirm: output.dangerConfirm,
            deepAnalysisRequest: output.deepAnalysisRequest,
            receiptContextUpdate: output.receiptContextUpdate,
            stepDetail: detail,
            dataSource: dataSource,
            recalledMemories: output.recalledMemories,
            inference: output.inference,
            isError: failed,
            didApplyWrite: output.didApplyWrite || (isWriteTool && status == "applied"),
            financeFacts: output.financeFacts
        )
    }

    private static func readableScopeLabel(from toolCall: ChatAgentToolCall) -> String? {
        guard let args = parseArguments(toolCall.function.arguments),
              let rawScope = (args["time_scope"] as? String)?.lowercased(),
              !rawScope.isEmpty else {
            return nil
        }
        switch rawScope {
        case "today": return "今日"
        case "tomorrow": return "明日"
        case "yesterday": return "昨日"
        case "this_week": return "本周"
        case "last_week": return "上周"
        case "next_week": return "下周"
        case "this_month": return "本月"
        case "last_month": return "上月"
        case "recent_7d": return "近 7 天"
        case "recent_30d": return "近 30 天"
        case "this_year": return "今年"
        case "last_year": return "去年"
        case "overdue": return "已逾期"
        case "all": return "全部"
        default:
            let parts = rawScope.split(separator: "-")
            if parts.count == 2, let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month) {
                return "\(year)年\(month)月"
            }
            return rawScope
        }
    }

    private static func parseArguments(_ raw: String) -> [String: Any]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let data = trimmed.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return dict
    }

    private static func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"status\":\"ok\"}"
        }
        return str
    }
}
