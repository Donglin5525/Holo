//
//  HoloPersonalContextExtractor.swift
//  Holo
//
//  通用个人情境萃取编排器（实施方案 §6）。
//
//  流程：稳定分页 → 权限/基线检查 → 切段组包 → LLM 萃取 → 结构校验 →
//        LLM 批量核验 → 归并（含墓碑 suppression）→ 记录落库+批次 receipt →
//        游标推进（先落库再推）。
//  竞态纪律：LLM 返回后复查用户控制代际与源修订；变化即拒绝过期批次、不推进游标、
//  重新排队。批处理以 source revision + extractorVersion + policyVersion + batchKey 幂等，
//  重复请求复用已保存结果。
//  依赖全部协议注入（clock/store/llm/paging），Core Data 与 Provider 接线在调用方实现。
//

import Foundation

// MARK: - 依赖协议

/// 编排器需要的 LLM 调用（窄协议，测试与接线各自实现）。
nonisolated protocol HoloPersonalContextLLMCalling: Sendable {
    func extract(prompt: String) async throws -> String
    func verify(prompt: String) async throws -> String
}

/// 落库与状态存取（Core Data 适配器在接线层实现）。
nonisolated protocol HoloPersonalContextRecordWriting: Sendable {
    /// 输入包涉及的既有情境记录（供归并匹配）。
    func existingContextRecords() async throws -> [HoloMemoryRecord]
    /// 原子写入：记录与批次 receipt 同事务；已存在成功 receipt 时为幂等空操作。
    func write(records: [HoloMemoryRecord], batchKey: String) async throws
    func hasSuccessfulBatch(batchKey: String) async throws -> Bool
    /// 活动墓碑（suppression 检查）。
    func activeTombstones() async throws -> [HoloMemoryTombstone]
    func loadCursor() async throws -> HoloContextExtractionCursorState?
    func saveCursor(_ cursor: HoloContextExtractionCursorState) async throws
    /// R1 四域：按域读写游标（thought 域实现须回落旧方法以兼容既有存储键）。
    func loadCursor(domain: String) async throws -> HoloContextExtractionCursorState?
    func saveCursor(_ cursor: HoloContextExtractionCursorState, domain: String) async throws
    /// 当前控制代际（用户决策版本 + 学习基线）；每批前后复查。
    func currentGeneration() async throws -> HoloContextExtractionGeneration
    /// 来源当前修订目录（对账用：sourceID → 当前修订）。
    func currentSourceRevisions(sourceIDs: [String]) async throws -> [String: String]
}

/// 控制代际快照。
nonisolated struct HoloContextExtractionGeneration: Equatable, Sendable {
    var userDecisionVersion: Int64
    var learningBaselineAt: Date?
}

/// 萃取进度（内部进度：总扫描量、已处理修订、待处理、失败与索引覆盖）。
nonisolated struct HoloContextExtractionProgress: Codable, Equatable, Sendable {
    var scannedSources = 0
    var processedRevisions = 0
    var pendingBatches = 0
    var failedBatches = 0
    var suppressedCandidates = 0
    var discardedCandidates = 0
    var mergedCandidates = 0
    var createdRecords = 0

    /// 跨域聚合（R1 四域轮转诊断）：数值逐项相加。
    func byAdding(_ other: HoloContextExtractionProgress) -> HoloContextExtractionProgress {
        var summed = self
        summed.scannedSources += other.scannedSources
        summed.processedRevisions += other.processedRevisions
        summed.pendingBatches += other.pendingBatches
        summed.failedBatches += other.failedBatches
        summed.suppressedCandidates += other.suppressedCandidates
        summed.discardedCandidates += other.discardedCandidates
        summed.mergedCandidates += other.mergedCandidates
        summed.createdRecords += other.createdRecords
        return summed
    }
}

// MARK: - 游标状态

/// 萃取游标：受保护的本地状态；含批次 watermark 与进度。
nonisolated struct HoloContextExtractionCursorState: Codable, Equatable, Sendable {
    var sourceCursor: HoloContextSourceCursor?
    var progress: HoloContextExtractionProgress
    /// 上次批次的水位时间：批次期间新修改进入下一批。
    var watermark: Date?
    var extractorVersion: Int
    var admissionPolicyVersion: Int

    init(
        sourceCursor: HoloContextSourceCursor? = nil,
        progress: HoloContextExtractionProgress = HoloContextExtractionProgress(),
        watermark: Date? = nil,
        // v2（2026-10-09 存量重建迁移）：域判定与提示词修复后全量重萃取——
        // 批次键含此版本号，提升即让全部历史批次回执失效。配套迁移清空既有游标。
        extractorVersion: Int = 2,
        admissionPolicyVersion: Int = HoloContextReconciler.admissionPolicyVersion
    ) {
        self.sourceCursor = sourceCursor
        self.progress = progress
        self.watermark = watermark
        self.extractorVersion = extractorVersion
        self.admissionPolicyVersion = admissionPolicyVersion
    }
}

// MARK: - Prompt 组装

nonisolated enum HoloPersonalContextPromptBuilder {
    /// 萃取输入包 prompt：来源片段（含 role/时间）、供合并的既有候选。
    /// G1 修复（A06）：来源契约完整进 Prompt——业务状态、归属、领域、种类、血缘
    /// 与记录时间同等保留；下游模型才能区分「计划/已发生」「本人/代购/引用」。
    static func extractionPrompt(
        packageSegments: [HoloContextSegment],
        sourcesByID: [String: HoloContextSourceSnapshot],
        existingCandidates: [HoloPersonalContextPayloadV1]
    ) -> String {
        var lines: [String] = []
        for segment in packageSegments {
            let source = sourcesByID[segment.sourceID]
            var fields = "\"sourceID\":\(jsonString(segment.sourceID))"
            fields += ",\"revision\":\(jsonString(segment.revision))"
            if let source {
                fields += ",\"sourceDomain\":\(jsonString(source.sourceDomain))"
                fields += ",\"sourceKind\":\(jsonString(source.sourceKind))"
                if let role = source.role { fields += ",\"role\":\(jsonString(role))" }
                if let authorship = source.authorship {
                    fields += ",\"authorship\":\(jsonString(authorship))"
                }
                if let businessState = source.businessState, !businessState.isEmpty {
                    let entries = businessState
                        .sorted { $0.key < $1.key }
                        .map { "\(jsonString($0.key)):\(jsonString($0.value))" }
                    fields += ",\"businessState\":{" + entries.joined(separator: ",") + "}"
                }
                if let lineageRootIDs = source.lineageRootIDs, !lineageRootIDs.isEmpty {
                    let ids = lineageRootIDs.map { jsonString($0) }.joined(separator: ",")
                    fields += ",\"lineageRootIDs\":[" + ids + "]"
                }
                fields += ",\"recordedAt\":\(jsonString(iso(source.sourceCreatedAt)))"
                if let event = source.eventTime {
                    fields += ",\"eventTime\":\(jsonString(iso(event)))"
                }
            }
            fields += ",\"plainText\":\(jsonString(segment.text))"
            lines.append("{" + fields + "}")
        }
        // 顺序由调用方钉死（promptCandidatePayloads 按创建先后），此处不再重排。
        let existing = existingCandidates
            .map { payload in
                "{\"contextID\":\(jsonString(payload.contextID)),\"statement\":\(jsonString(payload.statement))}"
            }
        let sourcesJSON = lines.joined(separator: ",")
        let existingJSON = existing.joined(separator: ",")
        // existingCandidates 是跨包稳定块：按创建先后排列并置于 JSON 开头，新记忆只追加在末尾，
        // 相邻请求前缀一致，上游隐式缓存按命中价计费（2026-11-27 生产实测同前缀命中 95%）。
        return "{\"existingCandidates\":[" + existingJSON + "],\"sources\":[" + sourcesJSON + "]}"
    }

    /// 核验 prompt：候选声明 + 引用原文片段；批量（每包候选上限 16）。
    /// 核验器必须看到与萃取同一份来源契约（状态/归属/血缘），否则无法核对
    /// 「计划被写成已发生」「他人被写成本人」类语义偏差。
    static func verificationPrompt(
        candidates: [HoloContextExtractionCandidateDTO],
        sourcesByID: [String: HoloContextSourceSnapshot]
    ) -> String {
        var lines: [String] = []
        for candidate in candidates {
            var fields = "\"candidateRef\":\(jsonString(candidate.candidateRef))"
            fields += ",\"statement\":\(jsonString(candidate.statement))"
            if let epistemic = candidate.epistemicStatus {
                fields += ",\"epistemicStatus\":\(jsonString(epistemic))"
            }
            if let temporal = candidate.temporal {
                fields += ",\"temporal\":\(jsonString(temporal.originalExpression))"
            }
            let quotes = candidate.basis.compactMap { basis -> String? in
                guard let quote = basis.quote else { return nil }
                return "{\"sourceID\":" + jsonString(basis.sourceID) + ",\"quote\":" + jsonString(quote) + "}"
            }
            let quotesJSON = quotes.joined(separator: ",")
            fields += ",\"basis\":[" + quotesJSON + "]"
            lines.append("{" + fields + "}")
        }
        var sourceLines: [String] = []
        let cited = citedSources(candidates: candidates, sourcesByID: sourcesByID)
        for (id, source) in cited.sorted(by: { $0.key < $1.key }) {
            var fields = "\"sourceID\":" + jsonString(id)
            fields += ",\"sourceDomain\":" + jsonString(source.sourceDomain)
            fields += ",\"sourceKind\":" + jsonString(source.sourceKind)
            if let role = source.role { fields += ",\"role\":" + jsonString(role) }
            if let authorship = source.authorship {
                fields += ",\"authorship\":" + jsonString(authorship)
            }
            if let businessState = source.businessState, !businessState.isEmpty {
                let entries = businessState
                    .sorted { $0.key < $1.key }
                    .map { "\(jsonString($0.key)):\(jsonString($0.value))" }
                fields += ",\"businessState\":{" + entries.joined(separator: ",") + "}"
            }
            if let lineageRootIDs = source.lineageRootIDs, !lineageRootIDs.isEmpty {
                let ids = lineageRootIDs.map { jsonString($0) }.joined(separator: ",")
                fields += ",\"lineageRootIDs\":[" + ids + "]"
            }
            fields += ",\"plainText\":" + jsonString(source.plainText)
            sourceLines.append("{" + fields + "}")
        }
        let candidatesJSON = lines.joined(separator: ",")
        let sourcesJSON = sourceLines.joined(separator: ",")
        return "{\"candidates\":[" + candidatesJSON + "],\"sources\":[" + sourcesJSON + "]}"
    }

    /// 核验只需看候选引用到的来源（及其血缘根，供核对「引用/转述」类偏差）。
    /// 降本（2026-11-27）：此前整页 50 条来源全量进核验，核验输入（均 4.3k tokens）反超萃取本身。
    private static func citedSources(
        candidates: [HoloContextExtractionCandidateDTO],
        sourcesByID: [String: HoloContextSourceSnapshot]
    ) -> [String: HoloContextSourceSnapshot] {
        let basisIDs = Set(candidates.flatMap { $0.basis.map(\.sourceID) })
        let lineageIDs = basisIDs.flatMap { sourcesByID[$0]?.lineageRootIDs ?? [] }
        return sourcesByID.filter { basisIDs.contains($0.key) || lineageIDs.contains($0.key) }
    }

    private static func jsonString(_ value: String) -> String {
        let data = (try? JSONEncoder().encode([value])) ?? Data("[]".utf8)
        // [String] 编码取掉首尾方括号，得到带转义的单字符串字面量。
        let text = String(decoding: data, as: UTF8.self)
        return String(text.dropFirst().dropLast())
    }

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: date)
    }
}

// MARK: - 编排器

/// 萃取诊断日志钩子（DEBUG 调试用；生产置 nil 零开销）。
nonisolated enum ExtractionDebugLog {
    nonisolated(unsafe) static var error: (any ErrorLogger)? = SystemLogger()

    nonisolated protocol ErrorLogger: Sendable {
        func log(_ message: String)
    }

    struct SystemLogger: ErrorLogger {
        func log(_ message: String) {
            #if DEBUG
            print("[EXTRACT-DIAG] \(message)")
            NSLog("EXTRACT-DIAG %@", message)
            #endif
        }
    }
}

nonisolated struct HoloPersonalContextExtractor: Sendable {
    /// 每包候选上限（方案 §6 初始预算）。2026-11-27 每包段数 12→24 后刻意不放宽：
    /// 线上核验输出上限 1000 tokens（env），每条 verdict 约 50 tokens，24 条有截断整包失败风险；
    /// 真实数据 24 段一包约 5 条候选，触顶罕见，超出部分按缺 verdict 进待确认（不丢）。
    static let candidatesPerPackageLimit = 16
    /// 页大小（方案 §6 初始预算：源分页 50）。
    static let pageSize = 50
    /// 发给模型的既有候选上限（宽召回超量时的截断闸）：当前库容远低于此，正常
    /// 使用下预筛即全量；上限把「请求体积随情境记录增长」的曲线钉成恒定。
    static let promptCandidateLimit = 300

    let paging: any HoloContextSourcePaging
    let llm: any HoloPersonalContextLLMCalling
    let writer: any HoloPersonalContextRecordWriting
    /// 本编排器服务的来源域（R1 四域；游标与批次进度按域隔离）。
    let domain: String
    /// 会员分档的历史下界（免费 = 近 30 天；Plus = nil）。与学习基线取较晚者作分页下界，
    /// 不进控制代际比对——下界随日期滚动，不能被当成「用户控制变化」丢弃整批。
    let historyFloor: Date?

    init(
        paging: any HoloContextSourcePaging,
        llm: any HoloPersonalContextLLMCalling,
        writer: any HoloPersonalContextRecordWriting,
        domain: String = "thought",
        historyFloor: Date? = nil
    ) {
        self.paging = paging
        self.llm = llm
        self.writer = writer
        self.domain = domain
        self.historyFloor = historyFloor
    }

    enum ExtractionError: Error, Equatable {
        /// 用户控制代际变化：丢弃本批结果，重新排队（不推进游标）。
        case generationChanged
        /// 源修订在 LLM 返回前变化：拒绝过期批次，重新排队。
        case sourceRevisionChanged(sourceID: String)
        /// 页读取后源被修改（对账不通过）。
        case stalePackage
        case conflictingSources
    }

    struct BatchOutcome: Equatable, Sendable {
        var createdRecords = 0
        var mergedRecords = 0
        var suppressed = 0
        var discarded = 0
        var hasMore = false
        /// C9 失败包隔离：本轮被隔离放行的包数（诊断用）。
        var quarantinedBatches = 0
    }

    /// C9 失败包隔离（2026-11-12 降本四修）：同批次键反复失败（坏输出/解析错）此前
    /// 每次生命周期触发都整包重付费（实测隔 3 分钟以上的同输入重发占萃取花费 12%）。
    /// 计数达到上限后由调用方落空批回执放行游标；来源修订变化 → 批次键变化 → 计数
    /// 自然从零开始（修订参与批次键，无需显式失效）。本机 UserDefaults 持久，可重建。
    enum BatchQuarantine {
        static let limit = 3
        static let defaultsKey = "holo_personal_context_batch_failures_v1"
        /// 只留最近 150 个批次键的记录，防字典无限膨胀（正常单轮最多几个键）。
        static let maxTrackedKeys = 150

        struct FailureRecord: Codable, Equatable {
            var count: Int
            var lastAt: Date
            var reason: String
        }

        static func recordFailure(batchKey: String, reason: String, now: Date = Date(), defaults: UserDefaults = .standard) -> Int {
            var all = load(defaults: defaults)
            let previous = all[batchKey]
            let record = FailureRecord(
                count: (previous?.count ?? 0) + 1,
                lastAt: now,
                reason: String(reason.prefix(120))
            )
            all[batchKey] = record
            if all.count > maxTrackedKeys {
                let keep = all.sorted { $0.value.lastAt > $1.value.lastAt }.prefix(maxTrackedKeys)
                all = Dictionary(keep.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
            }
            save(all, defaults: defaults)
            return record.count
        }

        static func clear(batchKey: String, defaults: UserDefaults = .standard) {
            var all = load(defaults: defaults)
            guard all.removeValue(forKey: batchKey) != nil else { return }
            save(all, defaults: defaults)
        }

        static func failureCount(batchKey: String, defaults: UserDefaults = .standard) -> Int {
            load(defaults: defaults)[batchKey]?.count ?? 0
        }

        private static func load(defaults: UserDefaults) -> [String: FailureRecord] {
            guard let data = defaults.data(forKey: defaultsKey),
                  let decoded = try? JSONDecoder().decode([String: FailureRecord].self, from: data) else {
                return [:]
            }
            return decoded
        }

        private static func save(_ all: [String: FailureRecord], defaults: UserDefaults) {
            guard let data = try? JSONEncoder().encode(all) else { return }
            defaults.set(data, forKey: defaultsKey)
        }
    }

    /// 跑一批：读一页来源，页内切段逐包（萃取→核验→归并→落库）全部成功后推进整页游标；
    /// 任一包失败即抛出、游标不动（下次重试，已成功包按 receipt 幂等跳过）。
    /// - Parameter now: 注入时钟。
    func runOneBatch(now: Date) async throws -> BatchOutcome {
        var cursor = try await writer.loadCursor(domain: domain) ?? HoloContextExtractionCursorState()
        let generationAtStart = try await writer.currentGeneration()

        // 组包：一页来源 → 全部切段 → 取一个包。
        let (rawPage, nextCursor) = try await paging.fetchContextSourcePage(
            after: cursor.sourceCursor,
            limit: Self.pageSize,
            baseline: HoloContextExtractionTierPolicy.effectiveBaseline(
                learningBaseline: generationAtStart.learningBaselineAt,
                historyFloor: historyFloor
            )
        )
        let sourceIndex = HoloContextSourceIndex(rawPage)
        // 冲突页保留游标，等待来源修复后重试；不请求模型、不错误标记已处理。
        guard sourceIndex.conflictingIDs.isEmpty else { throw ExtractionError.conflictingSources }
        let page = sourceIndex.sources
        guard !page.isEmpty else {
            // 全库追平：保留水位（G1 修复——不再清游标重启全历史对账）。
            // (updatedAt,id) 时间轴下任何修改都会推高 updatedAt 自然重进页；
            // 清空重扫只会反复全库扫描、放大幂等查询，且与「最早 N 条截断」缺陷
            // 叠加时形成空页→重置→再截断的死循环。watermark 如实记录本轮时间。
            if nextCursor == nil {
                cursor.watermark = now
                try await writer.saveCursor(cursor, domain: domain)
            }
            return BatchOutcome()
        }

        // 切段：一页来源可产生超过一包预算的段，必须页内逐包全部处理；
        // 只处理首包就推进整页游标会把页内其余来源静默跳过。
        var allSegments: [HoloContextSegment] = []
        var sourcesByID: [String: HoloContextSourceSnapshot] = [:]
        for source in page {
            sourcesByID[source.sourceID] = source
            allSegments.append(contentsOf: HoloContextSegmenter.segments(for: source))
        }

        var outcome = BatchOutcome()
        outcome.hasMore = nextCursor != nil
        var remaining = allSegments
        while !remaining.isEmpty {
            let (package, remainder) = HoloContextSegmenter.packageSegments(remaining)
            guard !package.isEmpty else { break }
            remaining = remainder

            // 本包批次键：身份 = 包内来源修订 + 包内片段范围 + 版本，重试幂等粒度为包。
            // G1 修复（A08）：单条长来源切段跨多包时，仅凭来源修订无法区分包——第一包
            // 成功落 receipt 后第二包被幂等跳过。段范围指纹让同来源的不同包各自幂等。
            let packageSourceIDs = Set(package.map(\.sourceID))
            let packageSources = page.filter { packageSourceIDs.contains($0.sourceID) }
            let packageBatchKey = Self.batchKey(
                sources: packageSources,
                segments: package,
                extractorVersion: cursor.extractorVersion,
                policyVersion: cursor.admissionPolicyVersion
            )

            // 幂等：重复请求复用已保存结果，不再调 LLM。
            if try await writer.hasSuccessfulBatch(batchKey: packageBatchKey) {
                continue
            }

            // C9 失败包隔离（2026-11-12 降本四修）：页内逐包 try——计费类失败按批次键
            // 计数，达上限落空批回执放行游标，不再整页卡死重复付费；竞态类错误保持
            // 原「游标不动、下次续跑」语义，不隔离。
            do {
                var batchRecords: [HoloMemoryRecord] = []

                // 萃取调用（每包重读既有记录：同页先处理包的产出参与后续包归并）。
                // Reconciler 本地归并用全量 existingRecords；发给模型的候选清单走宽召回
                // 预筛（同域/文字重合/近 7 天三路并集 + 上限），请求体积不随库无限增长。
                let existingRecords = try await writer.existingContextRecords()
                // 召回范围取整页而非本包（P4）：同页各包拿到同一份清单，前缀可命中缓存。
                let existingCandidates = Self.promptCandidatePayloads(
                    from: existingRecords,
                    package: allSegments,
                    sourcesByID: sourcesByID,
                    now: now
                )
                let extractionRaw = try await llm.extract(
                    prompt: HoloPersonalContextPromptBuilder.extractionPrompt(
                        packageSegments: package,
                        sourcesByID: sourcesByID,
                        existingCandidates: existingCandidates
                    )
                )
                let response = try HoloPersonalContextResponseParser.parseExtraction(extractionRaw)

                // 结构校验。
                let (validCandidates, findings) = HoloPersonalContextValidator.validate(
                    response: response,
                    packageSources: packageSources
                )
                // DEBUG 诊断（仅本地调试构建；不含用户原文，只含数量与候选 ref）。
                #if DEBUG
                ExtractionDebugLog.error?.log("EXTRACT-DIAG rawLen=\(extractionRaw.count) candidates=\(response.candidates.count) valid=\(validCandidates.count) findings=\(findings.map { "\($0.candidateRef):\($0.code.rawValue)" }.joined(separator: ","))")
                ExtractionDebugLog.error?.log("EXTRACT-DIAG RAW: \(extractionRaw.prefix(1200))")
                #endif
                guard !validCandidates.isEmpty else {
                    // 无候选：本包完成，receipt 空批也落（避免重复 LLM）。
                    try await writer.write(records: [], batchKey: packageBatchKey)
                    continue
                }

                // 语义核验（批量，候选上限保护——超出部分按缺 verdict 处理进待确认）。
                let toVerify = Array(validCandidates.prefix(Self.candidatesPerPackageLimit))
                let verifyRaw = try await llm.verify(
                    prompt: HoloPersonalContextPromptBuilder.verificationPrompt(
                        candidates: toVerify,
                        sourcesByID: sourcesByID
                    )
                )
                let verdicts = try HoloContextVerificationParser.parse(verifyRaw)

                // 归并。
                var decisions = HoloContextReconciler.reconcile(
                    candidates: validCandidates,
                    verdicts: verdicts,
                    existingRecords: existingRecords,
                    packageSources: packageSources,
                    now: now
                )

                // 墓碑 suppression：换 contextID 重生拦截。
                let tombstones = try await writer.activeTombstones()
                var suppressed = 0
                var kept: [HoloContextReconcileDecision] = []
                for decision in decisions {
                    if let payload = decision.payload,
                       tombstones.contains(where: { tombstone in
                           HoloSemanticTombstoneMatcher.contextSuppressionMatches(tombstone: tombstone, payload: payload)
                       }) {
                        suppressed += 1
                        continue
                    }
                    kept.append(decision)
                }
                decisions = kept

                // 竞态复查①：用户控制代际变化 → 拒绝过期批次。
                let generationNow = try await writer.currentGeneration()
                guard generationNow == generationAtStart else {
                    throw ExtractionError.generationChanged
                }
                // 竞态复查②：包内来源修订变化 → 拒绝过期批次，重新排队。
                let revisionsNow = try await writer.currentSourceRevisions(
                    sourceIDs: packageSources.map(\.sourceID)
                )
                for source in packageSources {
                    if let current = revisionsNow[source.sourceID], current != source.revisionDigest {
                        throw ExtractionError.sourceRevisionChanged(sourceID: source.sourceID)
                    }
                }

                // 记录构造 + 落库（批内先落库再统一推游标）。
                for decision in decisions {
                    switch decision.action {
                    case .discard:
                        outcome.discarded += 1
                    case .mergeIntoExisting:
                        outcome.mergedRecords += 1
                        // 合并的记录更新由 writer 应用（附加证据、复用 contextID）。
                        if let payload = decision.payload,
                           let target = existingRecords.first(where: { $0.id == decision.targetRecordID }) {
                            batchRecords.append(Self.mergedRecord(from: target, appending: payload, now: now))
                        }
                    case .create:
                        guard let payload = decision.payload,
                              let claimKind = decision.claimKind,
                              let record = Self.newRecord(
                                payload: payload,
                                claimKind: claimKind,
                                sensitivity: decision.sensitivity,
                                sourceDomain: domain,
                                now: now
                              ) else { continue }
                        batchRecords.append(record)
                        outcome.createdRecords += 1
                    }
                }
                try await writer.write(records: batchRecords, batchKey: packageBatchKey)
                BatchQuarantine.clear(batchKey: packageBatchKey)
                outcome.suppressed += suppressed
            } catch {
                // 竞态/环境类：不隔离，保持「游标不动、下次续跑」。
                if error is ExtractionError { throw error }
                // C9：计费类失败按批次键计数；达上限落空批回执放行游标。
                let failures = BatchQuarantine.recordFailure(
                    batchKey: packageBatchKey,
                    reason: String(describing: error)
                )
                if failures >= BatchQuarantine.limit {
                    try await writer.write(records: [], batchKey: packageBatchKey)
                    outcome.quarantinedBatches += 1
                    continue
                }
                throw error
            }
        }

        // 游标推进（页内全部包成功后才推进；任何包失败在上方抛出，游标不动下次续跑）。
        cursor.sourceCursor = nextCursor
        cursor.progress.scannedSources += page.count
        cursor.progress.processedRevisions += page.count
        cursor.progress.suppressedCandidates += outcome.suppressed
        cursor.progress.discardedCandidates += outcome.discarded
        cursor.progress.mergedCandidates += outcome.mergedRecords
        cursor.progress.createdRecords += outcome.createdRecords
        cursor.watermark = now
        try await writer.saveCursor(cursor, domain: domain)

        return outcome
    }

    // MARK: - 模型候选预筛（宽召回）

    /// 发给模型的既有候选：同域全带 ∪ 文字重合 ∪ 近 7 天更新，超上限按
    /// 重合 > 同域 > 近期 > 更新时间截断。本地 Reconciler 归并不受此影响
    /// （它拿全量 existingRecords）；预筛只作用于请求文本。
    static func promptCandidatePayloads(
        from records: [HoloMemoryRecord],
        package: [HoloContextSegment],
        sourcesByID: [String: HoloContextSourceSnapshot],
        now: Date
    ) -> [HoloPersonalContextPayloadV1] {
        guard !records.isEmpty else { return [] }
        let packageDomains = Set(
            package.compactMap { sourcesByID[$0.sourceID]?.sourceDomain }
        )
        let packageBigrams = Self.bigrams(
            package.map(\.text).joined()
        )
        let recentCutoff = now.addingTimeInterval(-7 * 86_400)

        let scored = records.map { record -> (record: HoloMemoryRecord, overlap: Bool, sameDomain: Bool, recent: Bool) in
            let payload = record.personalContext?.v1
            return (
                record,
                payload.map { !Self.bigrams($0.statement).isDisjoint(with: packageBigrams) } ?? false,
                record.primaryDomain.map { packageDomains.contains($0.rawValue) } ?? false,
                record.updatedAt >= recentCutoff
            )
        }

        let recall = scored.filter { $0.overlap || $0.sameDomain || $0.recent }
        var selected: [(record: HoloMemoryRecord, overlap: Bool, sameDomain: Bool, recent: Bool)]
        if recall.count <= promptCandidateLimit {
            selected = recall
        } else {
            selected = Array(recall
                .sorted {
                    if $0.overlap != $1.overlap { return $0.overlap }
                    if $0.sameDomain != $1.sameDomain { return $0.sameDomain }
                    if $0.recent != $1.recent { return $0.recent }
                    return $0.record.updatedAt != $1.record.updatedAt
                        ? $0.record.updatedAt > $1.record.updatedAt
                        : $0.record.id < $1.record.id
                }
                .prefix(promptCandidateLimit))
        }

        // 按创建先后（同刻按 id）钉死：新记忆追加在末尾，不打断已有前缀的缓存命中（P4）。
        return selected
            .map(\.record)
            .sorted { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.id < $1.id }
            .compactMap { $0.personalContext?.v1 }
    }

    /// 字符 bigram 集合：宽召回用（两段文本共享任一双字串即视为相关），
    /// 比分词轻、比单字准，足以承担「宁多带不漏带」的召回职责。
    nonisolated private static func bigrams(_ text: String) -> Set<String> {
        let chars = Array(text)
        guard chars.count >= 2 else { return [] }
        return Set(
            zip(chars, chars.dropFirst()).map { "\($0)\($1)" }
        )
    }

    // MARK: - 记录构造

    /// 稳定批次键：source revision + 包内片段范围 + extractorVersion + policyVersion。
    /// 切段是同修订来源上的确定性纯函数，段范围指纹在同一修订内稳定、跨修订自然失效。
    static func batchKey(
        sources: [HoloContextSourceSnapshot],
        segments: [HoloContextSegment],
        extractorVersion: Int,
        policyVersion: Int
    ) -> String {
        let identity = sources
            .sorted { $0.sourceID < $1.sourceID }
            .map { "\($0.sourceID)@\($0.revisionDigest)" }
            .joined(separator: ",")
        let segmentIdentity = segments
            .map { "\($0.sourceID)#\($0.utf16Location)-\($0.utf16RangeEnd)" }
            .sorted()
            .joined(separator: ",")
        return "pc-batch-\(HoloContextSuppressionKeys.stableDigest("v\(extractorVersion)|p\(policyVersion)|\(identity)|\(segmentIdentity)"))"
    }

    /// String → 既有记忆域（快照域是开放字符串；未知回落 thought）。
    static func memoryDomain(_ raw: String) -> HoloMemoryDomain {
        HoloMemoryDomain(rawValue: raw) ?? .thought
    }

    /// 从决策构造新记录：candidate 默认、锚点用 contextID、稳定 ID 沿用既有算法。
    /// 域直接取来源编排器的域：一页来源恒来自同一域（HoloLifeSourceObservation 按域
    /// 轮转分页），编排器自己就是域的权威。旧实现用「包首来源 ID == 依据首来源 ID」
    /// 相等判断、失配即回落 thought——多候选包里几乎必失配，是习惯/任务/账单等
    /// 记忆被整体错标成「想法」的根因（2026-10-09 东林反馈）。
    static func newRecord(
        payload: HoloPersonalContextPayloadV1,
        claimKind: HoloMemoryClaimKind,
        sensitivity: HoloMemorySensitivity,
        sourceDomain: String,
        now: Date
    ) -> HoloMemoryRecord? {
        guard let anchor = try? HoloMemoryAnchorRef(
            type: .userTheme,
            value: payload.contextAnchorValue
        ) else { return nil }
        let domain = Self.memoryDomain(sourceDomain)
        guard let stableID = try? HoloMemoryIdentity.makeStableID(
            scope: .domain,
            primaryDomain: domain,
            sourceDomains: [domain],
            claimKind: claimKind,
            anchors: [anchor]
        ) else { return nil }
        let evidence = payload.basis.map { basis in
            HoloMemoryEvidenceRef(
                id: "ctx-\(HoloContextSuppressionKeys.stableDigest("\(payload.contextID)|\(basis.sourceID)|\(basis.quote ?? "")"))",
                // 来源类型如实分类（09-R01）：只有 conversation 域的用户消息是
                // explicitUserStatement；业务记录（账单/任务/打卡/想法/目标）是
                // entityRef——不因走个人情境通道就变成「你在对话里说过」。
                kind: HoloLifeSourceKeys.domain(of: basis.sourceID) == "conversation"
                    ? .explicitUserStatement
                    : .entityRef,
                sourceDomain: domain,
                lineageKey: basis.sourceID,
                sourceID: basis.sourceID,
                revisionDigest: basis.sourceRevision,
                observedAt: now,
                // 摘要带依据原话（与 ThoughtMemorySignalBuilder 同式截断+净化），
                // 出处页不再因「证据无摘要」误报原始内容已删除（2026-10-09 东林反馈）。
                summary: basis.quote.map {
                    HoloUserTextSanitizer.sanitize(String($0.prefix(200)))
                }
            )
        }
        let record = HoloMemoryRecord(
            id: stableID,
            scope: .domain,
            primaryDomain: domain,
            sourceDomains: [domain],
            subjectKey: "个人情境",
            anchorRefs: [anchor],
            claimKind: claimKind,
            persistenceClass: .durable,
            displaySummary: payload.statement,
            aiUseSummary: payload.statement,
            prohibitedInferences: [],
            evidenceRefs: evidence,
            upstreamMemoryIDs: [],
            counterEvidenceRefs: [],
            lastSupportedAt: now,
            confidenceScore: 0.5,
            freshnessScore: 0.5,
            scoringVersion: 1,
            scoreComputedAt: now,
            extractorVersion: 1,
            promptVersion: 1,
            state: .candidate,
            sensitivity: sensitivity,
            userDecision: .none,
            createdAt: now,
            updatedAt: now,
            personalContext: HoloPersonalContextPayloadEnvelope(v1: payload)
        )
        // 五路决策（§11.1）：新写入挂 decision metadata；admission 由决策单向投影，
        // 不再独立裁决。discard（第三方/敏感无授权等）直接不落库。
        guard HoloMemoryDecisionPolicy.isEnabled else { return record }
        let decision = HoloMemoryDecisionPolicy.evaluate(record, now: now)
        return HoloMemoryDecisionPolicy.attach(decision, to: record, now: now)
    }

    /// 合并既有记录：复用稳定 ID 与 contextID，追加证据、推进版本。
    static func mergedRecord(
        from target: HoloMemoryRecord,
        appending payload: HoloPersonalContextPayloadV1,
        now: Date
    ) -> HoloMemoryRecord {
        var record = target
        var mergedPayload = payload
        // 复用目标身份：contextID 不变 → 锚点/稳定 ID 不变。
        if let existing = record.personalContext?.v1 {
            let mergedBasis = existing.basis + payload.basis.filter { basis in
                !existing.basis.contains { $0.sourceID == basis.sourceID && $0.quote == basis.quote }
            }
            mergedPayload = HoloPersonalContextPayloadV1(
                contextID: existing.contextID,
                statement: existing.statement,
                subjects: existing.subjects,
                objects: existing.objects,
                relationText: existing.relationText,
                facets: existing.facets,
                epistemicStatus: existing.epistemicStatus,
                applicability: existing.applicability,
                temporal: existing.temporal,
                basis: mergedBasis,
                linkedContextIDs: Array(Set(existing.linkedContextIDs + payload.linkedContextIDs)),
                openQuestions: existing.openQuestions,
                admission: payload.admission
            )
        }
        record.personalContext = HoloPersonalContextPayloadEnvelope(v1: mergedPayload)
        record.recordVersion += 1
        record.updatedAt = now
        // 证据追加即重新获得支持；缺此字段 freshness 恒 0 会被压缩服务秒归档（二分实证回归）。
        record.lastSupportedAt = now
        // 证据追加后按 v4 重评估（§11.1 唯一裁决者）；discard 不在此处删除既有记录
        //（合并目标已有历史价值，交由压缩/反馈治理），仅不赋予使用权限。
        if HoloMemoryDecisionPolicy.isEnabled {
            let decision = HoloMemoryDecisionPolicy.evaluate(record, now: now)
            if let reattached = HoloMemoryDecisionPolicy.attach(decision, to: record, now: now) {
                record = reattached
            } else {
                record.decisionMetadata = HoloMemoryDecisionMetadataEnvelope(
                    v2: decision.metadata
                )
            }
        }
        return record
    }
}

nonisolated extension HoloContextReconcileDecision {
    /// mergeIntoExisting 动作的记录 ID 便捷访问。
    var targetRecordID: String? {
        if case .mergeIntoExisting(let recordID) = action {
            return recordID
        }
        return nil
    }
}

// MARK: - 存量重建迁移（2026-10-09 修复批）

/// 个人情境存量重建迁移：域归属缺陷与无人话纪律时代生成的旧记忆整体退役，
/// 由修复后的管线在新提示词/新域判定下全量重萃取。
///
/// 一次性、版本门控、幂等。退役策略是归档而非删除：
///  - 旧记录置 .archived 进「过去记忆」分组，正文与证据保留可回溯，AI 回答不再使用；
///  - 剥离 personalContext 载荷是关键一步——归并池按「带载荷」圈定既有记录
///    （HoloContextReconciler 签名匹配），不剥离的话重萃取出的干净新命题会被
///    合并回旧记录，旧域/旧摘要复活，重建失效；
///  - 用户已亲自表态（确认/纠正）的记录不动：那是用户核准过的版本，按 §A10
///    纠正即权威口径继续生效；
///  - promptVersion ≥ 2（重建启动后新管线写出）的记录不动——防迁移与前台
///    萃取批次竞态时误伤刚生成的新记录；
///  - 游标与调度指针由调用方传入键名清空（键名归运行时层所有，此处不感知），
///    配合 HoloContextExtractionCursorState 默认 extractorVersion 提升，全部
///    批次键自然失效，历史来源重新进入萃取。
nonisolated enum HoloPersonalContextRebuildMigration {
    static let currentVersion = 1
    /// 重建后新管线的记录戳（HoloMemoryPipelineVersions.personalPromptVersion 同步提升）。
    static let minimumFreshPromptVersion = 2
    static let versionKey = "holo_personal_context_rebuild_migration_version"

    struct Result: Equatable, Sendable {
        var archivedRecordCount = 0
        var preservedUserDecidedCount = 0
        var cursorReset = false
    }

    static func rebuildIfNeeded(
        repository: any HoloMemoryRepository,
        defaults: UserDefaults,
        cursorKeys: [String],
        schedulingKeys: [String] = [],
        now: Date = Date()
    ) async throws -> Result? {
        guard defaults.integer(forKey: versionKey) < currentVersion else { return nil }
        var result = Result()

        let allRecords = try await repository.query(.all)
        for var record in allRecords {
            let inRebuildScope = record.personalContext?.v1 != nil || record.scope == .crossDomain
            guard inRebuildScope else { continue }
            guard record.userDecision == .none else {
                result.preservedUserDecidedCount += 1
                continue
            }
            guard record.state != .archived,
                  record.state != .suppressed,
                  record.state != .tombstoned,
                  record.state != .deleted else { continue }
            guard record.promptVersion < minimumFreshPromptVersion else { continue }
            record.state = .archived
            record.personalContext = nil
            record.recordVersion += 1
            record.updatedAt = now
            try await repository.replaceRecordForMigration(record)
            result.archivedRecordCount += 1
        }

        for key in cursorKeys {
            defaults.removeObject(forKey: key)
        }
        for key in schedulingKeys {
            defaults.removeObject(forKey: key)
        }
        result.cursorReset = true

        defaults.set(currentVersion, forKey: versionKey)
        return result
    }
}
