//
//  ChatThinkingTrace.swift
//  Holo
//
//  Holo AI 思考与记忆/数据调用轨迹快照（方案 A 暖纸嵌槽胶囊数据契约）。
//  支持实时流式增量更新与 extractedDataJSON["chatThinkingTrace"] 持久化回看。
//

import Foundation

nonisolated struct ChatThinkingStep: Identifiable, Codable, Equatable, Hashable, Sendable {
    enum StepState: String, Codable, Equatable, Hashable, Sendable {
        case pending
        case running
        case done
        case failed
    }

    let id: String
    var title: String
    /// 完成态结构化文案（与进行中文案 `title` 分离声明；旧历史消息为 nil 时由通用语法归一化兜底）
    var completedTitle: String?
    var detail: String?
    var state: StepState
    var domainLabel: String?

    init(
        id: String = UUID().uuidString,
        title: String,
        completedTitle: String? = nil,
        detail: String? = nil,
        state: StepState = .running,
        domainLabel: String? = nil
    ) {
        self.id = id
        self.title = title
        self.completedTitle = completedTitle
        self.detail = detail
        self.state = state
        self.domainLabel = domainLabel
    }

    /// 唯一展示文案真源：运行中展示进行中文案，非运行态优先展示结构化完成态文案，
    /// 旧消息无 completedTitle 时走通用语法归一化（彻底杜绝终态残留「正在…...」）。
    func displayTitle(traceStatus: ChatThinkingTrace.TraceStatus) -> String {
        if state == .running && traceStatus == .running {
            return title
        }
        if let completed = completedTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !completed.isEmpty {
            return completed
        }
        return ChatThinkingTrace.completedVerb(from: title)
    }
}

nonisolated struct ChatThinkingDataSource: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String { "\(domainLabel)|\(summary)" }
    let domainLabel: String
    let summary: String
}

nonisolated struct ChatThinkingMemoryRef: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let summary: String
}

/// 思考胶囊中的「高价值隐性推断」载荷（B 方案：靛灰引文笺）。
/// 仅在系统真正借助长期记忆、个人档案、历史分类学习或活跃实体匹配做出归类/关联时生成；
/// 常规直白记录保持为 nil，避免对常识说废话。
nonisolated struct ChatThinkingInference: Codable, Equatable, Hashable, Sendable {
    enum SourceKind: String, Codable, Equatable, Hashable, Sendable {
        case memory
        case learnedCategory
        case activeHabit
        case activeProject
        case profile
    }

    let headline: String
    let resultBadge: String?
    let reason: String
    let sourceKind: SourceKind
    let sourceLabel: String?
    let sourceSummary: String?
    let targetEntityType: String?
    let targetEntityId: String?

    init(
        headline: String,
        resultBadge: String? = nil,
        reason: String,
        sourceKind: SourceKind,
        sourceLabel: String? = nil,
        sourceSummary: String? = nil,
        targetEntityType: String? = nil,
        targetEntityId: String? = nil
    ) {
        self.headline = headline
        self.resultBadge = resultBadge
        self.reason = reason
        self.sourceKind = sourceKind
        self.sourceLabel = sourceLabel
        self.sourceSummary = sourceSummary
        self.targetEntityType = targetEntityType
        self.targetEntityId = targetEntityId
    }
}

nonisolated struct ChatThinkingTrace: Codable, Equatable, Hashable, Sendable {
    enum TraceStatus: String, Codable, Equatable, Hashable, Sendable {
        case running
        case completed
        case stopped
        case failed
    }

    static let extractedDataKey = "chatThinkingTrace"

    var status: TraceStatus
    var steps: [ChatThinkingStep]
    var dataSources: [ChatThinkingDataSource]
    var memoryReferences: [ChatThinkingMemoryRef]
    var usedProfileBrief: Bool
    var inference: ChatThinkingInference?
    var startedAt: Date
    var finishedAt: Date?

    init(
        status: TraceStatus = .running,
        steps: [ChatThinkingStep] = [],
        dataSources: [ChatThinkingDataSource] = [],
        memoryReferences: [ChatThinkingMemoryRef] = [],
        usedProfileBrief: Bool = false,
        inference: ChatThinkingInference? = nil,
        startedAt: Date = Date(),
        finishedAt: Date? = nil
    ) {
        self.status = status
        self.steps = steps
        self.dataSources = dataSources
        self.memoryReferences = memoryReferences
        self.usedProfileBrief = usedProfileBrief
        self.inference = inference
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }

    /// 完成后是否值得在对话流中保留胶囊：
    /// 纯闲聊（0 步骤、0 记忆、0 数据源、0 推断且正常完成）自动退场不留空胶囊；
    /// 只要调用过生活数据、引用过长期记忆、存在高价值隐性推断、或异常中断，均持久保留供历史回看。
    var shouldDisplayWhenFinished: Bool {
        if status == .stopped || status == .failed {
            return !steps.isEmpty || !dataSources.isEmpty || !memoryReferences.isEmpty || inference != nil
        }
        return !steps.isEmpty || !dataSources.isEmpty || !memoryReferences.isEmpty || inference != nil
    }

    var hasExpandableDetail: Bool {
        !steps.isEmpty || !dataSources.isEmpty || !memoryReferences.isEmpty || usedProfileBrief || inference != nil
    }

    /// 运行中步骤进度文本（如 "1/3"）；无多步时返回 nil
    var runningProgressText: String? {
        guard status == .running, steps.count > 1 else { return nil }
        let completedOrRunning = steps.filter { $0.state == .done || $0.state == .running }.count
        return "\(max(1, completedOrRunning))/\(steps.count)"
    }

    /// 完成后耗时文本（如 "1.4s"）；小于 0.1s 或缺失结束时间返回 nil
    var elapsedText: String? {
        guard status != .running, let finishedAt else { return nil }
        let seconds = finishedAt.timeIntervalSince(startedAt)
        guard seconds >= 0.1 else { return nil }
        if seconds < 10 {
            return String(format: "%.1fs", seconds)
        }
        return "\(Int(seconds.rounded()))s"
    }

    /// 单行收起态摘要文案（兼顾进行中、常规多源、稀疏态、中断态）
    var collapsedSummaryText: String {
        switch status {
        case .running:
            if let active = steps.last(where: { $0.state == .running }) {
                return active.title
            }
            if let latest = steps.last {
                return latest.title
            }
            return String(localized: "正在思考…")

        case .stopped, .failed:
            let doneCount = steps.filter { $0.state == .done }.count
            if !steps.isEmpty {
                let prefix = status == .stopped ? String(localized: "已停止") : String(localized: "未能完成")
                return "\(prefix) · 已完成 \(doneCount)/\(steps.count) 步"
            }
            return status == .stopped ? String(localized: "已停止思考") : String(localized: "未能完成本次整理")

        case .completed:
            let memCount = memoryReferences.count
            let uniqueDomains = orderedUniqueDomainLabels()

            // 最惨稀疏态：仅 1 步且无记忆 → 直接说具体做了什么，不凑空泛词
            if memCount == 0 && steps.count == 1, let onlyStep = steps.first {
                let cleanTitle = onlyStep.displayTitle(traceStatus: status)
                if let detail = onlyStep.detail, !detail.isEmpty {
                    return "\(cleanTitle)（\(detail)）"
                }
                if onlyStep.state == .failed {
                    return "\(cleanTitle)（未完成）"
                }
                return cleanTitle
            }

            // 仅引用了记忆（无工具步骤）
            if memCount > 0 && uniqueDomains.isEmpty && steps.isEmpty {
                if usedProfileBrief {
                    return String(localized: "参考了 \(memCount) 条记忆与个人档案")
                }
                return String(localized: "参考了 \(memCount) 条记忆")
            }

            // 常规组合：记忆 + 生活数据域
            var parts: [String] = []
            if memCount > 0 {
                parts.append(String(localized: "参考了 \(memCount) 条记忆"))
            }
            if !uniqueDomains.isEmpty {
                let joined = uniqueDomains.prefix(3).joined(separator: "与")
                parts.append(String(localized: "查了\(joined)"))
            } else if !steps.isEmpty {
                parts.append(String(localized: "完成了 \(steps.count) 项整理"))
            }

            if !parts.isEmpty {
                return parts.joined(separator: " · ")
            }
            return usedProfileBrief ? String(localized: "参考了个人档案") : String(localized: "已完成思考")
        }
    }

    // MARK: - 兼容旧历史消息（仅有 memoryUsedIDs 时无缝渲染为方案 A 胶囊）

    static func fromLegacyMemoryAttribution(count: Int, ids: [String]) -> ChatThinkingTrace? {
        guard count > 0 || !ids.isEmpty else { return nil }
        let resolvedCount = max(count, ids.count)
        let refs = ids.map { id in
            ChatThinkingMemoryRef(id: id, title: String(localized: "长期记忆"), summary: "")
        }
        return ChatThinkingTrace(
            status: .completed,
            steps: [],
            dataSources: [],
            memoryReferences: refs.isEmpty
                ? (0..<resolvedCount).map { idx in
                    ChatThinkingMemoryRef(id: "legacy-\(idx)", title: String(localized: "长期记忆"), summary: "")
                }
                : refs,
            usedProfileBrief: false,
            startedAt: Date(),
            finishedAt: nil
        )
    }

    // MARK: - 确定性状态机迁移（所有通道统一经此演进，禁止外部散乱修改字段）

    mutating func markToolsStarted(_ startedSteps: [ChatThinkingStep]) {
        for incoming in startedSteps {
            if !steps.contains(where: { $0.id == incoming.id }) {
                var runningStep = incoming
                runningStep.state = .running
                steps.append(runningStep)
            }
        }
        status = .running
        finishedAt = nil
    }

    mutating func markToolFinished(
        id: String,
        detail: String?,
        dataSource: ChatThinkingDataSource?,
        recalledMemories: [ChatThinkingMemoryRef],
        failed: Bool,
        inference: ChatThinkingInference? = nil
    ) {
        if let idx = steps.firstIndex(where: { $0.id == id }) {
            steps[idx].state = failed ? .failed : .done
            steps[idx].detail = detail
        }
        if let dataSource, !dataSources.contains(dataSource) {
            dataSources.append(dataSource)
        }
        for mem in recalledMemories where !memoryReferences.contains(where: { $0.id == mem.id }) {
            memoryReferences.append(mem)
        }
        if let inference, !failed {
            applyInference(inference)
        }
    }

    mutating func applyInference(_ incoming: ChatThinkingInference) {
        guard !incoming.headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !incoming.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        if self.inference == nil {
            self.inference = incoming
        }
    }

    mutating func markStreamingTextArrived(at now: Date = Date()) {
        guard status == .running else { return }
        status = .completed
        finishedAt = now
    }

    mutating func markCompleted(memoryReferences: [ChatThinkingMemoryRef], at now: Date = Date()) {
        for idx in steps.indices where steps[idx].state == .running {
            steps[idx].state = .done
        }
        status = .completed
        if finishedAt == nil {
            finishedAt = now
        }
        self.memoryReferences = memoryReferences
    }

    mutating func markTerminated(as terminalStatus: TraceStatus, at now: Date = Date()) {
        let resolved: TraceStatus = (terminalStatus == .stopped || terminalStatus == .failed) ? terminalStatus : .failed
        let cancelDetail = resolved == .stopped ? String(localized: "已取消") : String(localized: "执行中断")
        for idx in steps.indices where steps[idx].state == .running {
            steps[idx].state = .failed
            if steps[idx].detail == nil || steps[idx].detail?.isEmpty == true {
                steps[idx].detail = cancelDetail
            }
        }
        status = resolved
        finishedAt = now
    }

    // MARK: - 统一 extractedDataJSON 合并编码真源（全通道共用）

    static func encodeMergedExtractedData(
        base: [String: String]? = nil,
        trace: ChatThinkingTrace?,
        usedMemoryIDs: [String] = []
    ) -> String? {
        var dict = base ?? [:]
        if let trace, trace.shouldDisplayWhenFinished, let traceJSON = trace.toJSONString() {
            dict[extractedDataKey] = traceJSON
        }
        if !usedMemoryIDs.isEmpty {
            dict["memoryUsedCount"] = String(usedMemoryIDs.count)
            dict["memoryUsedIDs"] = usedMemoryIDs.joined(separator: ",")
        }
        guard !dict.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let encoded = String(data: data, encoding: .utf8) else {
            return nil
        }
        return encoded
    }

    // MARK: - JSON Serialization

    func toJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func fromJSONString(_ raw: String?) -> ChatThinkingTrace? {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ChatThinkingTrace.self, from: data)
    }

    // MARK: - Helpers

    private func orderedUniqueDomainLabels() -> [String] {
        var result: [String] = []
        let candidates = dataSources.map(\.domainLabel) + steps.compactMap(\.domainLabel)
        for label in candidates where !label.isEmpty && label != "记忆" {
            if !result.contains(label) {
                result.append(label)
            }
        }
        return result
    }

    /// 通用语法归一化（供未携带 `completedTitle` 的旧历史消息兜底，不依赖硬编码动词枚举表）：
    /// 去掉末尾省略号与开头「正在」，若尚未带完成前缀则统一补「已」。
    static func completedVerb(from runningTitle: String) -> String {
        var text = runningTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("…") || text.hasSuffix("...") {
            if text.hasSuffix("…") {
                text.removeLast()
            } else {
                text.removeLast(3)
            }
        }
        if text.hasPrefix("正在") {
            text = String(text.dropFirst(2))
        }
        guard !text.isEmpty else { return String(localized: "已完成") }
        if text.hasPrefix("已") || text.hasPrefix("完成") {
            return text
        }
        return "已" + text
    }
}
