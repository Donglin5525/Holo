//
//  AgentDeepAnalysisDetailSheet.swift
//  Holo
//
//  Agent 深度分析详情 Sheet：纯叙事观察手记布局。
//

import SwiftUI

nonisolated struct AgentDeepAnalysisNarrativeModel: Equatable, Sendable {
    struct Recommendation: Equatable, Sendable {
        var title: String
        var body: String
        var priority: Int
        var priorityLabel: String?
        var scopeLabel: String?
    }

    struct Observation: Equatable, Sendable {
        var label: String
        var title: String
        var body: String
        var accentIndex: Int
        /// v21：这条数据在用户生活里意味着什么的低置信解读；旧结果为 nil 不展示。
        var interpretation: String? = nil
        /// 已核验数字断言（本期值 vs 基线）：渲染卡内对比图；旧报告为 nil 不展示。
        var metricAssertions: [HoloRenderedMetricAssertion]? = nil
    }

    struct Evidence: Equatable, Sendable {
        var label: String
        var summary: String
        var drilldown: HoloRenderedFinanceDrilldown?
        /// 计算口径（确定性公式原文）；旧结果为 nil
        var formula: String? = nil
        /// 对比基线可读描述；无基线为 nil
        var baselineText: String? = nil
        /// 核验数值本体（指标行大字展示）；旧结果为 nil 走纯文本
        var metricValue: Double? = nil
        var metricUnit: String? = nil
        /// 来源数据集标识（趋势图回查键）；不可映射为 nil
        var datasetName: String? = nil
    }

    var openingTitle: String
    var openingBody: String
    var openingParagraphs: [String]
    /// v21：跨维度核心发现；开场摘要后的强调展示位，旧结果为 nil 不展示。
    var keyInsight: String?
    var scopeLabel: String?
    var contextSourceText: String?
    var signalSummaries: [String]
    var recommendations: [Recommendation]
    var observations: [Observation]
    var evidence: [Evidence]
    var coverageText: String?
    var limitations: [String]
    var closingTitle: String
    var closingBody: String
    var shouldShowClosing: Bool
    var isFinanceLedgerMode: Bool
    var isHealthMode: Bool
    var isEmptyState: Bool
    /// 空结论原因。用于在空状态下区分"确实没数据"与"有数据但未通过校验"，给出诚实提示。
    var emptyReason: HoloAgentEmptyReason?

    init(result: HoloRenderedAgentResult) {
        let summary = Self.clean(result.summary)
        let directAnswer = Self.clean(result.directAnswer ?? "")
        let resolvedSummary = !directAnswer.isEmpty
            ? directAnswer
            : (summary.isEmpty ? String(localized: "本期暂无显著观察") : summary)
        // 建议是一级交付物；只有建议而没有观察 section 的结果也不能误显示为空状态。
        let hasContent = !result.sections.isEmpty
            || !directAnswer.isEmpty
            || result.recommendations?.isEmpty == false
        let isFinanceLedgerMode = result.evidenceReferences.contains { $0.financeDrilldown != nil }
        let isHealthMode = result.evidenceReferences.contains { $0.sourceModule == .health }
        let financeRangeLabel = Self.financeRangeLabel(from: result.evidenceReferences)
        let financeKeyword = Self.financeKeyword(from: result.evidenceReferences)
        let semanticHeadline = Self.clean(result.headline ?? "")
        // v17：优先用 LLM 产出的一句话标题（result.title），它比关键词拼接的 headline 更有人味儿。
        // 只在有内容且 title 不是默认占位词（"深度分析"/"本期观察"等）时采用。
        let llmTitle = Self.clean(result.title)
        let isPlaceholderTitle = llmTitle.isEmpty
            || ["深度分析", "本期观察", "本期数据结果"].contains(llmTitle)
        let resolvedTitle: String? = (hasContent && !isPlaceholderTitle) ? llmTitle : nil

        if let resolvedTitle {
            self.openingTitle = resolvedTitle
        } else if !semanticHeadline.isEmpty {
            self.openingTitle = semanticHeadline
        } else if isFinanceLedgerMode {
            self.openingTitle = financeKeyword.map { String(localized: "\(financeRangeLabel)「\($0)」消费结果") }
                ?? String(localized: "\(financeRangeLabel)账单结果")
        } else if isHealthMode {
            self.openingTitle = hasContent ? String(localized: "本期的健康数据") : String(localized: "暂无可用的健康数据")
        } else {
            self.openingTitle = hasContent
                ? String(localized: "这段时间，有几个信号值得回看。")
                : String(localized: "本期暂无显著观察")
        }
        // v17：openingBody 优先用 LLM 的 narrativeSummary（有人味儿的自然摘要），
        // 没有才退回 directAnswer/summary。
        let narrativeSummary = Self.clean(result.narrativeSummary ?? "")
        let openingBodyText = !narrativeSummary.isEmpty ? narrativeSummary : resolvedSummary
        self.openingBody = openingBodyText
        self.openingParagraphs = Self.readingParagraphs(from: openingBodyText)
        let cleanedKeyInsight = Self.clean(result.keyInsight ?? "")
        self.keyInsight = cleanedKeyInsight.isEmpty ? nil : cleanedKeyInsight
        self.scopeLabel = result.scope?.displayLabel
        self.contextSourceText = result.contextSourceText
        self.signalSummaries = (isFinanceLedgerMode || isHealthMode || !directAnswer.isEmpty)
            ? []
            : Self.signalSummaries(from: resolvedSummary)
        self.recommendations = Self.recommendations(from: result, openingBody: resolvedSummary)
        self.observations = Self.observations(
            from: result.sections,
            isFinanceLedgerMode: isFinanceLedgerMode,
            isHealthMode: isHealthMode,
            openingBody: resolvedSummary
        )
        self.evidence = result.evidenceReferences.map { ref in
            let labelPrefix = isFinanceLedgerMode ? String(localized: "账单依据") : (isHealthMode ? String(localized: "健康依据") : String(localized: "依据"))
            return Evidence(
                label: ref.financeDrilldown == nil ? labelPrefix : String(localized: "\(labelPrefix) · 点按核对"),
                // 存量旧报告（修复前落库）的口径句带英文残留（「合计「value」…」），展示前清洗
                summary: HoloCloudEvidencePresenter.sanitizeLegacyEnglishFields(Self.clean(ref.summary)),
                drilldown: ref.financeDrilldown,
                formula: ref.formula,
                baselineText: ref.baselineText,
                metricValue: ref.metricValue,
                metricUnit: ref.metricUnit,
                datasetName: ref.datasetName
            )
        }
        let cleanedCoverage = Self.clean(result.coverageText ?? "")
        self.coverageText = cleanedCoverage.isEmpty ? nil : cleanedCoverage
        self.limitations = (result.limitations ?? [])
            .map(Self.clean)
            .filter { !$0.isEmpty }
        if isFinanceLedgerMode {
            self.closingTitle = String(localized: "从金额最高的分类开始核对。")
            self.closingBody = String(localized: "如果分类或金额和你的认知不一致，可以点开账单依据回到对应明细。")
        } else if hasContent, let firstRec = self.recommendations.first {
            // 有具体建议（来自 LLM suggestion claim）时，收尾跟着建议走，不再千篇一律。
            self.closingTitle = firstRec.title
            self.closingBody = firstRec.body
        } else {
            // 没有建议时的兜底：承认还在观察，不堆空话。
            self.closingTitle = hasContent
                ? String(localized: "这些信号先记着，Holo 会继续帮你盯着。")
                : String(localized: "继续记录后，Holo 会再帮你回看。")
            self.closingBody = hasContent
                ? String(localized: "不用一次性盯住所有指标。等哪一项出现明显变化，这里会第一时间告诉你。")
                : String(localized: "当睡眠、习惯、消费或任务出现更清晰的变化时，这里会整理成更完整的观察手记。")
        }
        // 数据查询的职责是准确回答问题；没有明确且有证据的行动建议时，不展示通用“下一步”。
        self.shouldShowClosing = result.question == nil && result.evidenceReferences.isEmpty && hasContent
        self.isFinanceLedgerMode = isFinanceLedgerMode
        self.isHealthMode = isHealthMode
        self.isEmptyState = !hasContent
        self.emptyReason = result.emptyReason
    }

    private static func observations(
        from sections: [HoloRenderedAgentSection],
        isFinanceLedgerMode: Bool,
        isHealthMode: Bool,
        openingBody: String
    ) -> [Observation] {
        let openingNormalized = normalizedForComparison(openingBody)
        let candidateSections = sections.enumerated().compactMap { index, section -> (index: Int, section: HoloRenderedAgentSection, rawTitle: String, body: String)? in
            let kind = section.kind?.lowercased() ?? ""
            guard !["suggestion", "recommendation", "action"].contains(kind) else { return nil }
            let rawTitle = clean(section.title)
            let body = clean(section.body)
            guard !body.isEmpty, normalizedForComparison(body) != openingNormalized else { return nil }
            return (index, section, rawTitle, body)
        }
        // 多段纯无标题段落（例如无小节的深度报告）保持纯正文呈现，不再每张都套模板兜底标题
        let allUntitled = candidateSections.count >= 2 && candidateSections.allSatisfy { item in
            item.rawTitle.isEmpty || isTruncatedBodyPrefix(item.rawTitle, body: item.body)
        }
        return candidateSections.map { item in
            let title: String
            if allUntitled || isTruncatedBodyPrefix(item.rawTitle, body: item.body) {
                title = ""
            } else {
                title = displayTitle(
                    item.rawTitle,
                    body: item.body,
                    isFinanceLedgerMode: isFinanceLedgerMode,
                    isHealthMode: isHealthMode
                )
            }
            return Observation(
                label: "",
                title: title,
                body: item.body,
                accentIndex: item.index,
                interpretation: {
                    let value = clean(item.section.interpretation ?? "")
                    return value.isEmpty ? nil : value
                }(),
                metricAssertions: item.section.metricAssertions
            )
        }
    }

    private static func recommendations(
        from result: HoloRenderedAgentResult,
        openingBody: String
    ) -> [Recommendation] {
        if let typed = result.recommendations, !typed.isEmpty {
            return typed.enumerated().map { index, recommendation in
                Recommendation(
                    title: clean(recommendation.title),
                    body: clean(recommendation.body),
                    priority: index,
                    priorityLabel: {
                        let value = clean(recommendation.priorityLabel ?? "")
                        return value.isEmpty ? nil : value
                    }(),
                    scopeLabel: {
                        let value = clean(recommendation.scopeLabel ?? "")
                        return value.isEmpty ? nil : value
                    }()
                )
            }
        }
        let openingNormalized = normalizedForComparison(openingBody)
        let filtered: [Recommendation] = result.sections.compactMap { section -> Recommendation? in
            let kind = section.kind?.lowercased() ?? ""
            guard ["suggestion", "recommendation", "action"].contains(kind) else { return nil }
            let body = clean(section.body)
            guard !body.isEmpty, normalizedForComparison(body) != openingNormalized else { return nil }
            return Recommendation(
                title: clean(section.title).isEmpty ? String(localized: "建议") : clean(section.title),
                body: body,
                priority: 0,
                priorityLabel: nil,
                scopeLabel: nil
            )
        }
        return filtered.enumerated().map { index, recommendation in
            var recommendation = recommendation
            recommendation.priority = index
            return recommendation
        }
    }

    private static func financeRangeLabel(from evidence: [HoloRenderedEvidenceReference]) -> String {
        evidence
            .compactMap { $0.financeDrilldown?.label.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? String(localized: "本期")
    }

    private static func financeKeyword(from evidence: [HoloRenderedEvidenceReference]) -> String? {
        evidence
            .compactMap { $0.financeDrilldown?.keyword?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private static func signalSummaries(from summary: String) -> [String] {
        let separators = Set("，,；;。.!！?？\n")
        let parts = protectThousandSeparators(in: summary)
            .split { separators.contains($0) }
            .map { cleanSignalSummary(restoreThousandSeparators(in: String($0))) }
            .filter { !$0.isEmpty }
            .prefix(3)

        let result = Array(parts)
        if result == [String(localized: "本期暂无显著观察")] {
            return [String(localized: "暂无显著观察")]
        }
        return result.isEmpty ? [String(localized: "暂无显著观察")] : result
    }

    /// 数字千分位逗号（如 6,991）不是句子分隔：切段前先换成占位符，切完还原，
    /// 否则「日均 6,991 步」会被切成「日均 6」和「991 步」两段。
    private static func protectThousandSeparators(in text: String) -> String {
        text.replacingOccurrences(of: #"(?<=\d),(?=\d)"#, with: "\u{1}", options: .regularExpression)
    }

    private static func restoreThousandSeparators(in text: String) -> String {
        text.replacingOccurrences(of: "\u{1}", with: ",")
    }

    private static func readingParagraphs(from summary: String) -> [String] {
        let primarySeparators = Set("；;。!！?？\n")
        let primaryParts = protectThousandSeparators(in: summary)
            .split { primarySeparators.contains($0) }
            .map { cleanParagraph(restoreThousandSeparators(in: String($0))) }
            .filter { !$0.isEmpty }
        if primaryParts.count > 1 {
            return primaryParts
        }

        let fallbackSeparators = Set("，,")
        let fallbackParts = protectThousandSeparators(in: summary)
            .split { fallbackSeparators.contains($0) }
            .map { cleanParagraph(restoreThousandSeparators(in: String($0))) }
            .filter { !$0.isEmpty }
        let fallbackSummary = cleanParagraph(summary)
        // 逗号拆段只用于多信号长摘要（≥3 段）；单逗号的完整短句（如「最近一个月，日均 6,991 步」）
        // 保持一段，避免开篇被拆成两个碎片段。
        return fallbackParts.count >= 3 ? fallbackParts : [fallbackSummary]
    }

    private static func displayTitle(
        _ rawTitle: String,
        body: String,
        isFinanceLedgerMode: Bool,
        isHealthMode: Bool
    ) -> String {
        guard !rawTitle.isEmpty, !isGenericObservationTitle(rawTitle) else {
            if isFinanceLedgerMode { return String(localized: "账单结果") }
            if body.contains("步数") { return String(localized: "步数") }
            if body.contains("睡眠") { return String(localized: "睡眠") }
            if body.contains("站立") { return String(localized: "站立") }
            if body.contains("活动") || body.contains("运动") { return String(localized: "活动与运动") }
            if isHealthMode { return String(localized: "健康数据") }
            return String(localized: "值得留意的变化")
        }
        return rawTitle
    }

    /// 识别旧逻辑机械截取正文前几个字充当标题的脏数据（如「但 27 个晚上」「这一个月里有 7 晚睡不足」），
    /// 展示层直接隐去，避免存量旧报告继续显示半截句子当大标题；保留 2-4 字合法分类/指标短标题（如「餐饮」「房租」）。
    private static func isTruncatedBodyPrefix(_ rawTitle: String, body: String) -> Bool {
        guard !rawTitle.isEmpty else { return false }
        let normalizedTitle = normalizedForComparison(rawTitle)
        let normalizedBody = normalizedForComparison(body)
        guard normalizedTitle.count >= 5, normalizedBody.count > normalizedTitle.count else { return false }
        return normalizedBody.hasPrefix(normalizedTitle)
    }

    private static func normalizedForComparison(_ text: String) -> String {
        clean(text).lowercased().filter {
            !$0.isWhitespace && !"，,；;。.!！?？：:".contains($0)
        }
    }

    private static func isGenericObservationTitle(_ title: String) -> Bool {
        let normalized = title
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
        guard normalized.hasPrefix("观察") else { return false }
        let suffix = normalized.dropFirst("观察".count)
        return suffix.isEmpty || suffix.allSatisfy { $0.isNumber }
    }

    private static func twoDigit(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    private static func clean(_ text: String) -> String {
        protectMoneyTokens(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func cleanParagraph(_ text: String) -> String {
        var cleaned = clean(text)
        let trailingPunctuation = Set("，,；;。.!！?？")
        while let last = cleaned.last, trailingPunctuation.contains(last) {
            cleaned.removeLast()
        }
        return clean(cleaned)
    }

    private static func cleanSignalSummary(_ text: String) -> String {
        var cleaned = clean(text)
        let prefixes = ["近两周", "过去 14 天", "过去14天", "最近两周", "本期"]
        for prefix in prefixes where cleaned.hasPrefix(prefix) {
            cleaned.removeFirst(prefix.count)
            break
        }
        return clean(cleaned)
    }

    private static func protectMoneyTokens(_ text: String) -> String {
        guard !text.contains("\u{2060}") else { return text }
        let pattern = #"(\d+(?:\.\d+)?)(\s*)(元|万)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        var result = text
        for match in matches.reversed() {
            guard match.numberOfRanges >= 4,
                  let numberRange = Range(match.range(at: 1), in: result),
                  let unitRange = Range(match.range(at: 3), in: result),
                  let fullRange = Range(match.range(at: 0), in: result) else {
                continue
            }
            let rawNumber = String(result[numberRange])
            let number = protectNumber(rawNumber)
            let unit = result[unitRange]
            result.replaceSubrange(fullRange, with: "\(number)\u{00A0}\(unit)")
        }
        return result
    }

    private static func protectNumber(_ rawNumber: String) -> String {
        var protected = ""
        var previousWasDigit = false
        for character in rawNumber {
            if character == "." {
                protected.append(character)
                previousWasDigit = false
                continue
            }
            if previousWasDigit {
                protected.append("\u{2060}")
            }
            protected.append(character)
            previousWasDigit = character.isNumber
        }
        return protected
    }
}

struct AgentDeepAnalysisDetailSheet: View {

    let result: HoloRenderedAgentResult
    var onFinanceDrilldown: ((HoloRenderedFinanceDrilldown) -> Void)?
    /// 用户发起本次提问的时间；旧消息缺省时提问卡不显示时间行。
    var askedAt: Date? = nil
    /// 报告内追问控制器：非 nil 时底部显示追问输入条、正文尾部显示追问记录。
    /// nil（回放等无追问能力的入口）不显示追问 UI。
    var followUpController: ReportFollowUpController? = nil
    /// 追问记录条目点击 → 打开子报告详情（由路由层转消息快照）。
    var onOpenFollowUpReport: ((ChatMessageRepository.ReportArchiveDTO) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isEvidenceExpanded = false
    @State private var showsShareSheet = false
    /// 趋势速览：报告引用的数据集按本机序列回查（scope 有明确起止才画，
    /// 回查失败/序列太短静默不显示）
    @State private var trendCharts: [HoloReportTrendSeries] = []

    private var narrative: AgentDeepAnalysisNarrativeModel {
        AgentDeepAnalysisNarrativeModel(result: result)
    }

    var body: some View {
        let model = narrative
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                if result.continuationMetadata?.isFollowUp == true {
                    lineageBar
                }
                if let question = userQuestion {
                    ReportQuestionCard(question: question, askedAt: askedAt)
                }
                header
                if model.isEmptyState {
                    emptyState
                } else if let report = result.reportStructure {
                    // v27 研报式版式（图文分工：图管数据、文字管解读）；
                    // reportStructure 存在即启用，依据区与追问记录沿用原轨道。
                    AgentDeepReportView(
                        result: result,
                        report: report,
                        scopeLabel: model.scopeLabel
                    )
                    evidenceSection(model.evidence)
                    if let controller = followUpController {
                        ReportFollowUpRecordsSection(
                            controller: controller,
                            onOpen: { entry in
                                onOpenFollowUpReport?(entry)
                            }
                        )
                        .padding(.top, 2)
                    }
                } else {
                    opening(model)
                    if !result.components.isEmpty {
                        VStack(spacing: 10) {
                            ForEach(result.components) { component in
                                ReportComponentView(component: component)
                            }
                        }
                    }
                    recommendationsSection(model.recommendations)
                    observationsSection(model.observations)
                    trendSection
                    dataContextSection(model)
                    if model.shouldShowClosing {
                        closingSection(model)
                    }
                    evidenceSection(model.evidence)
                    if let controller = followUpController {
                        ReportFollowUpRecordsSection(
                            controller: controller,
                            onOpen: { entry in
                                onOpenFollowUpReport?(entry)
                            }
                        )
                        .padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, 23)
            .padding(.top, 10)
            .padding(.bottom, 38)
        }
        .background(sheetBackground)
        .presentationDetents([.medium, .large])
        // 产品埋点：报告详情被打开查看（生成≠查看，打开率是旗舰功能留存信号）
        .onAppear { HoloProductAnalytics.shared.track(.aiDeepReportViewed) }
        .task {
            await followUpController?.loadFollowUps()
        }
        .task(id: trendWindowKey) {
            await loadTrendCharts()
        }
        // 全屏形态（fullScreenCover）的返回栏：下拉关闭不可用时保证明确的退出路径
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.holoTextPrimary)
                        .frame(width: 32, height: 32)
                        .background(Color.holoTextSecondary.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "返回"))

                Spacer()

                VStack(spacing: 1) {
                    Text("深度分析")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.holoTextPrimary)

                    if let scopeText = result.scope?.displayLabel {
                        Text(scopeText)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.holoTextSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if model.isEmptyState {
                    Color.clear
                        .frame(width: 32, height: 32)
                } else {
                    Button {
                        showsShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.holoTextPrimary)
                            .frame(width: 32, height: 32)
                            .background(Color.holoTextSecondary.opacity(0.1), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "分享报告"))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.holoToolBackground)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.holoToolBorder.opacity(0.5)).frame(height: 0.5)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let controller = followUpController {
                ReportFollowUpDock(controller: controller)
            }
        }
        // 全屏页交互规则：边缘右滑返回（fullScreenCover 没有系统右滑返回）
        .holoEdgeSwipeBack { dismiss() }
        .sheet(isPresented: $showsShareSheet) {
            ReportShareSheet(
                narrative: narrative,
                question: userQuestion,
                scopeLabel: result.scope?.displayLabel,
                generatedAt: askedAt,
                digest: shareDigest,
                result: result
            )
        }
    }

    /// 一屏分享图摘要：研报版式取 reportStructure 小节，旧版式取观察章节
    private var shareDigest: ReportShareDigest {
        let model = narrative
        if let report = result.reportStructure {
            return .make(
                title: result.title,
                lede: model.keyInsight ?? result.narrativeSummary,
                sections: report.sections.map { .init(title: $0.title, paragraphs: $0.paragraphs) },
                conclusions: report.conclusionItems.map(\.text),
                recommendations: model.recommendations.map { (title: $0.title, body: $0.body) },
                components: result.components
            )
        }
        return .make(
            title: model.openingTitle,
            lede: model.keyInsight ?? model.openingBody,
            sections: model.observations.map { .init(title: $0.title, paragraphs: [$0.body]) },
            conclusions: [],
            recommendations: model.recommendations.map { (title: $0.title, body: $0.body) },
            components: result.components
        )
    }

    /// 详情页展示的提问：优先本次提问（question），旧报告退回追问链根问题；都为空时不渲染提问卡。
    private var userQuestion: String? {
        for candidate in [result.question, result.rootUserQuestion] {
            let trimmed = (candidate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// 子报告血统条：这份报告是某次追问的产物时，正文顶部交代「从哪问出来的」。
    /// 双模式配色（holoLineageTint），深色模式下依然可读。
    @ViewBuilder
    private var lineageBar: some View {
        let relation = result.continuationMetadata?.shortLabel ?? String(localized: "继续追问")
        let rootQuestion = result.continuationMetadata?.rootUserQuestion
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "link")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Color.holoLineageTint)
                .padding(.top, 2)
            Text(rootQuestion.map { String(localized: "\(relation) · 追问自报告「\($0)」") } ?? String(localized: "\(relation) · 追问生成的报告"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(Color.holoLineageTint)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(Color.holoLineageTint.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                .stroke(Color.holoLineageTint.opacity(0.3), lineWidth: 0.8)
        )
        .accessibilityLabel(String(localized: "追问来源：\(relation)"))
    }

    private var emptyState: some View {
        VStack(spacing: 22) {
            ZStack {
                Circle()
                    .fill(Color.holoPrimary.opacity(0.06))
                    .frame(width: 154, height: 154)
                Circle()
                    .stroke(Color.holoPrimary.opacity(0.10), lineWidth: 1)
                    .frame(width: 112, height: 112)
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 42, weight: .medium))
                    .foregroundColor(.holoPrimary.opacity(0.62))
                Image(systemName: "smallcircle.filled.circle")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(.holoPrimary)
                    .offset(x: 45, y: -43)
            }

            VStack(spacing: 10) {
                Text("这次没有形成可信结论")
                    .font(.system(size: 24, weight: .heavy))
                    .foregroundColor(.holoTextPrimary)
                    .multilineTextAlignment(.center)

                Text(emptyStateSubtitle)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.holoTextSecondary)
                    .lineSpacing(5)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 46)
    }

    /// 空状态副标题：区分"确实没数据"与"有数据但未通过校验"，避免一律甩锅"数据不足"。
    private var emptyStateSubtitle: String {
        switch narrative.emptyReason {
        case .unverifiable:
            return String(localized: "已查到相关数据，但未能形成通过核验的可信结论。可以换个问法或扩大时间范围再试一次。")
        case .noData, nil:
            return String(localized: "所选时间范围内没有足够的可用数据，暂时无法形成可信结论。请确认数据权限和记录覆盖后再试。")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center) {
            HStack(spacing: 10) {
                Image(systemName: "smallcircle.filled.circle")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.holoPrimary)
                    .frame(width: 34, height: 34)
                    .background(Color.holoPrimary.opacity(0.12))
                    .clipShape(Circle())

                Text(result.continuationMetadata?.isFollowUp == true
                    ? result.continuationMetadata?.shortLabel ?? String(localized: "继续追问")
                    : String(localized: "深度分析"))
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(.holoTextPrimary)
            }

            Spacer(minLength: 12)

            Label("结论已核对", systemImage: "checkmark.seal.fill")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundColor(.holoTextSecondary)
        }
    }

    // MARK: - Opening

    private func opening(_ model: AgentDeepAnalysisNarrativeModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(model.isFinanceLedgerMode ? String(localized: "HOLO 账单复核") : String(localized: "HOLO 数据分析"))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.holoPrimary)

                if let scope = model.scopeLabel {
                    Text(scope)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.holoTextSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.holoBackground.opacity(0.86))
                        .clipShape(Capsule())
                }
            }

            Text(model.openingTitle)
                .font(.system(size: 25, weight: .bold))
                .foregroundColor(.holoTextPrimary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(model.openingParagraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundColor(.holoTextPrimary.opacity(0.78))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            if let keyInsight = model.keyInsight {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.holoPrimary.opacity(0.55))
                        .frame(width: 3)
                    Text(keyInsight)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.holoPrimary.opacity(0.95))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.top, 2)
                .accessibilityLabel(String(localized: "核心发现"))
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 21)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.holoBorder.opacity(0.48))
                .frame(height: 1)
        }
    }

    private func signalStrip(_ summaries: [String]) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(summaries.enumerated()), id: \.offset) { index, summary in
                VStack(alignment: .leading, spacing: 8) {
                    Text(signalTitle(summary))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.holoTextPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)

                    Text(summary)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.holoTextSecondary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.78)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 13)
                .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
                .background(
                    LinearGradient(
                        colors: [Color.holoCardBackground, Color.holoBackground.opacity(0.84)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.holoBorder.opacity(index == 0 ? 0.62 : 0.42), lineWidth: 1)
                )
            }
        }
    }

    // MARK: - Observations

    @ViewBuilder
    private func recommendationsSection(
        _ recommendations: [AgentDeepAnalysisNarrativeModel.Recommendation]
    ) -> some View {
        if !recommendations.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("优先建议")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.holoTextPrimary)
                    Spacer()
                    Text("\(recommendations.count) 项")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.holoTextSecondary)
                }

                ForEach(Array(recommendations.enumerated()), id: \.offset) { index, recommendation in
                    HStack(alignment: .top, spacing: 13) {
                        Text("\(index + 1)")
                            .font(.system(size: 12, weight: .heavy))
                            .foregroundColor(.white)
                            .frame(width: 25, height: 25)
                            .background(Color.holoPrimary)
                            .clipShape(Circle())

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(recommendation.title)
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(.holoTextPrimary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .layoutPriority(1)

                                if let priority = recommendation.priorityLabel {
                                    Text(priority)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(.holoPrimary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.holoPrimary.opacity(0.09))
                                        .clipShape(Capsule())
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }

                            if let scope = recommendation.scopeLabel {
                                Label(scope, systemImage: "calendar")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.holoTextSecondary)
                            }

                            Text(recommendation.body)
                                .font(.system(size: 14.5, weight: .regular))
                                .foregroundColor(.holoTextPrimary.opacity(0.8))
                                .lineSpacing(5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.holoCardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Color.holoBorder.opacity(0.55), lineWidth: 1)
                    )
                }
            }
        }
    }

    private func observationsSection(_ observations: [AgentDeepAnalysisNarrativeModel.Observation]) -> some View {
        VStack(spacing: 14) {
            ForEach(Array(observations.enumerated()), id: \.offset) { _, observation in
                narrativeChapter(observation)
            }
        }
    }

    // MARK: - 趋势速览

    /// 趋势窗口指纹：scope 起止变化时重新回查（追问子报告换范围场景）。
    private var trendWindowKey: String {
        guard let scope = result.scope, let start = scope.start, let end = scope.end else { return "none" }
        return "\(start.timeIntervalSince1970)-\(end.timeIntervalSince1970)"
    }

    /// 报告引用的数据集里本机可画趋势的（保序去重，最多 2 个——
    /// 图是阅读辅助，超过 2 张又变回数据堆砌）。
    private var trendCandidateDatasets: [String] {
        var seen = Set<String>()
        return result.evidenceReferences
            .compactMap(\.datasetName)
            .filter { HoloReportTrendDataResolver.isSupported(dataset: $0) && seen.insert($0).inserted }
            .prefix(2)
            .map { $0 }
    }

    private func loadTrendCharts() async {
        guard let scope = result.scope, let start = scope.start, let end = scope.end, end > start else {
            trendCharts = []
            return
        }
        var series: [HoloReportTrendSeries] = []
        for dataset in trendCandidateDatasets {
            if let resolved = await HoloReportTrendDataResolver.resolve(dataset: dataset, start: start, end: end) {
                series.append(resolved)
            }
        }
        trendCharts = series
    }

    @ViewBuilder
    private var trendSection: some View {
        if !trendCharts.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("趋势速览")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.holoTextPrimary)
                ForEach(Array(trendCharts.enumerated()), id: \.offset) { _, series in
                    ReportTrendChart(series: series)
                }
            }
        }
    }

    /// 窗口 > 62 天时序列已被回查器聚合成周点（与 Resolver 的稠密阈值一致）。
    private var trendWindowSpansWeeks: Bool {
        guard let scope = result.scope, let start = scope.start, let end = scope.end else { return false }
        return end.timeIntervalSince(start) > 62 * 24 * 3600
    }

    private func narrativeChapter(_ observation: AgentDeepAnalysisNarrativeModel.Observation) -> some View {
        let accent = accentColor(for: observation.accentIndex)
        let dark = colorScheme == .dark
        return VStack(alignment: .leading, spacing: 11) {
            if !observation.label.isEmpty {
                Text(observation.label)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(dark ? Color.white.opacity(0.48) : .holoTextSecondary)
            }

            if !observation.title.isEmpty {
                Text(observation.title)
                    .font(.system(size: 18, weight: .heavy))
                    .foregroundColor(dark ? .white : .holoTextPrimary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 与研报版式同一可读性规则：超长段按句界拆分，只强调短主题句与数字
            ForEach(Array(AgentDeepReportView.readableParagraphs([observation.body]).enumerated()), id: \.offset) { _, paragraph in
                Text(AgentDeepReportView.emphasizedParagraph(paragraph))
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundColor(dark ? Color.white.opacity(0.78) : Color.holoTextPrimary.opacity(0.84))
                    .lineSpacing(7)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if let assertions = observation.metricAssertions,
               assertions.contains(where: { $0.value != nil }) {
                ReportMetricHighlight(assertions: assertions)
                    .padding(.top, 2)
            }

            if let interpretation = observation.interpretation {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "ellipsis.bubble")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(accent.opacity(0.72))
                        .padding(.top, 2.5)
                    Text(interpretation)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(dark ? Color.white.opacity(0.56) : .holoTextSecondary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.top, 1)
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 18)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(observationBackground(isDark: dark))
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(accent.opacity(0.62))
                .frame(width: 3)
                .padding(.vertical, 22)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(dark ? Color.white.opacity(0.08) : Color.holoBorder.opacity(0.48), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(dark ? 0.22 : 0.035), radius: 16, x: 0, y: 10)
    }

    // MARK: - Coverage & Boundaries

    @ViewBuilder
    private func dataContextSection(_ model: AgentDeepAnalysisNarrativeModel) -> some View {
        if model.contextSourceText != nil || model.coverageText != nil || !model.limitations.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if let context = model.contextSourceText {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.holoPrimary)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("个性化上下文")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.holoTextSecondary)
                            Text("本次读取：\(context)")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(.holoTextPrimary.opacity(0.8))
                                .lineSpacing(4)
                        }
                    }
                }

                if let coverage = model.coverageText {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "calendar.badge.checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.holoPrimary)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("数据范围")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.holoTextSecondary)
                            Text(coverage)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(.holoTextPrimary.opacity(0.8))
                                .lineSpacing(4)
                        }
                    }
                }

                ForEach(Array(model.limitations.enumerated()), id: \.offset) { _, limitation in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.holoTextSecondary)
                            .frame(width: 20)
                        Text(limitation)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundColor(.holoTextSecondary)
                            .lineSpacing(4)
                    }
                }
            }
            .padding(.horizontal, 17)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.holoPrimary.opacity(0.045))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.holoPrimary.opacity(0.11), lineWidth: 1)
            )
        }
    }

    // MARK: - Evidence

    @ViewBuilder
    private func evidenceSection(_ evidence: [AgentDeepAnalysisNarrativeModel.Evidence]) -> some View {
        if !evidence.isEmpty {
            let dark = colorScheme == .dark
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    withAnimation(HoloAnimation.standard) {
                        isEvidenceExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 8) {
                                Text("查看数据依据")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.holoTextPrimary.opacity(0.82))

                                // 橙点=来源条数预览（封顶 8），与下方「N 条可核对来源」一致，免得像卡住的加载圈
                                HStack(spacing: 4) {
                                    ForEach(0..<min(evidence.count, 8), id: \.self) { _ in
                                        Circle()
                                            .fill(Color.holoPrimary.opacity(0.55))
                                            .frame(width: 5, height: 5)
                                    }
                                }
                            }

                            Text("\(evidence.count) 条可核对来源")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.holoTextPrimary.opacity(0.70))
                        }

                        Spacer(minLength: 12)

                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.holoTextSecondary)
                            .frame(width: 26, height: 26)
                            .background(Color.holoTextPrimary.opacity(dark ? 0.09 : 0.05))
                            .clipShape(Circle())
                            .rotationEffect(.degrees(isEvidenceExpanded ? 180 : 0))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 15)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                if isEvidenceExpanded {
                    VStack(spacing: 0) {
                        // 区块说明（2026-11-21 东林实报看不懂依据区）：一句话交代它是干嘛的
                        Text("报告里的数字都出自下面这些核对条目，每条是从你的记录里算出的一句事实，可逐条对照。")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.holoTextSecondary.opacity(0.9))
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 16)
                            .padding(.top, 2)
                            .padding(.bottom, 8)
                        ForEach(Array(evidence.enumerated()), id: \.offset) { index, item in
                            if index > 0 {
                                Divider()
                                    .overlay(Color.holoBorder.opacity(0.42))
                                    .padding(.leading, 16)
                            }

                            if let drilldown = item.drilldown, let onFinanceDrilldown {
                                Button {
                                    // 「点按核对」必达（2026-11-10 东林实报「点不进去直接退回」）：
                                    // 报告页是全屏弹层，dismiss 动画未落定时深链要开的新页会被
                                    // SwiftUI 静默丢弃（同窗单呈现规则，2026-10-14 识图复核同款
                                    // 事故）——先收弹层，落定后再派发深链
                                    dismiss()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                                        onFinanceDrilldown(drilldown)
                                    }
                                } label: {
                                    evidenceCard(item)
                                }
                                .buttonStyle(.plain)
                            } else {
                                evidenceCard(item)
                            }
                        }
                    }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(dark ? Color.white.opacity(0.08) : Color.holoBorder.opacity(0.62), lineWidth: 1)
            )
            .shadow(color: HoloShadow.card.opacity(dark ? 0.72 : 0.45), radius: 12, x: 0, y: 6)
        }
    }

    private func evidenceCard(_ evidence: AgentDeepAnalysisNarrativeModel.Evidence) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(evidence.label)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.holoPrimary)

            if let value = evidence.metricValue {
                ReportEvidenceMetricRow(value: value, unit: evidence.metricUnit, baseline: nil)
            }

            Text(evidence.summary)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(.holoTextPrimary.opacity(0.78))
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)

            // 计算口径与对比基线：让「这个数怎么来的」可核对，不只给结果。
            // 只显示人话翻译；翻译不到（nil）整行隐藏——公式原文含 value/rows 等内部字段名，
            // 不对普通用户展示（东林 2026-09-01 拍板）。
            if let formula = evidence.formula,
               let readable = HoloEvidenceFormulaPresentation.text(formula) {
                Text("口径：\(readable)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.holoTextSecondary.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let baselineText = evidence.baselineText {
                Label(baselineText, systemImage: "arrow.left.arrow.right.square")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.holoTextSecondary.opacity(0.9))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Closing

    private func closingSection(_ model: AgentDeepAnalysisNarrativeModel) -> some View {
        let dark = colorScheme == .dark
        return VStack(alignment: .leading, spacing: 9) {
            Text("下一步")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(model.isFinanceLedgerMode ? Color.holoPrimary.opacity(dark ? 0.95 : 0.82) : .white.opacity(0.58))

            Text(model.closingTitle)
                .font(.system(size: 20, weight: .heavy))
                .foregroundColor(model.isFinanceLedgerMode ? (dark ? .white : .holoTextPrimary) : .white)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            Text(model.closingBody)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundColor(model.isFinanceLedgerMode ? (dark ? Color.white.opacity(0.76) : Color.holoTextPrimary.opacity(0.72)) : .white.opacity(0.78))
                .lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 19)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(closingBackground(isFinanceLedgerMode: model.isFinanceLedgerMode, isDark: dark))
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(model.isFinanceLedgerMode ? Color.holoPrimary.opacity(dark ? 0.24 : 0.18) : Color.clear, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(model.isFinanceLedgerMode ? (dark ? 0.18 : 0.045) : 0.16), radius: 18, x: 0, y: 12)
    }

    // MARK: - Styling Helpers

    private var sheetBackground: some View {
        ZStack {
            Color.holoBackground
            LinearGradient(
                colors: [
                    Color.holoCardBackground.opacity(colorScheme == .dark ? 0.34 : 0.62),
                    Color.holoBackground.opacity(colorScheme == .dark ? 0.72 : 0.30),
                    Color.holoBackground
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }

    private func accentColor(for index: Int) -> Color {
        let colors: [Color] = [
            Color(red: 0.43, green: 0.55, blue: 0.49),
            Color.holoPrimary,
            Color(red: 0.72, green: 0.52, blue: 0.38)
        ]
        return colors[index % colors.count]
    }

    private func observationBackground(isDark: Bool) -> some View {
        LinearGradient(
            colors: isDark
                ? [Color(red: 0.19, green: 0.19, blue: 0.20), Color(red: 0.12, green: 0.12, blue: 0.13)]
                : [Color.white.opacity(0.88), Color.holoCardBackground.opacity(0.9)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func closingBackground(isFinanceLedgerMode: Bool, isDark: Bool) -> some View {
        Group {
            if isFinanceLedgerMode {
                LinearGradient(
                    colors: isDark
                        ? [Color(red: 0.17, green: 0.21, blue: 0.21), Color(red: 0.10, green: 0.13, blue: 0.13)]
                        : [Color.white.opacity(0.94), Color(red: 0.91, green: 0.97, blue: 0.96).opacity(0.92)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.16, green: 0.14, blue: 0.12),
                        Color(red: 0.31, green: 0.25, blue: 0.20)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }

    private func signalTitle(_ summary: String) -> String {
        let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return String(localized: "观察") }
        let keywords = ["睡眠", "戒烟", "消费", "任务", "习惯", "收入", "支出", "步数", "心情"]
        if let keyword = keywords.first(where: { text.contains($0) }) {
            return keyword
        }
        return String(localized: "观察")
    }
}

/// 详情页顶部「你的提问」卡：报告是回答，读之前先看到问的是什么。
/// 提问为长句时默认折 3 行，点「展开」看全文；时间缺失时不显示时间行。
private struct ReportQuestionCard: View {

    let question: String
    let askedAt: Date?

    @State private var isExpanded = false
    @State private var needsExpansion = false

    private static let askedAtFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd HH:mm")
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.holoPrimary)
                    .frame(width: 5, height: 5)
                Text(String(localized: "你的提问"))
                    .font(.system(size: 11, weight: .bold))
                    .kerning(1)
                    .foregroundColor(Color.holoPrimary)
            }

            Text(question)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.holoTextPrimary)
                .lineSpacing(4)
                .lineLimit(isExpanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 13)
                .overlay(alignment: .topLeading) {
                    Text(verbatim: "“")
                        .font(.system(size: 20, weight: .bold, design: .serif))
                        .foregroundColor(Color.holoPrimary)
                        .offset(x: -2, y: -5)
                }
                .background(
                    // SwiftUI 没有「lineLimit 是否真的截断了文本」的 API，
                    // 拿到实际宽度后用同一字体做排版测量近似判断，超 3 行才给「展开」。
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { measureTruncation(width: geo.size.width) }
                    }
                )

            HStack(alignment: .firstTextBaseline) {
                if let askedAt {
                    Text(String(localized: "\(Self.askedAtFormatter.string(from: askedAt)) 提问"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.holoTextSecondary)
                }
                Spacer()
                if needsExpansion {
                    Button {
                        withAnimation(HoloAnimation.standard) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Text(isExpanded ? String(localized: "收起") : String(localized: "展开"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(Color.holoPrimary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.holoCardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.holoBorder.opacity(0.55), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "你的提问"))
        .accessibilityValue(question)
    }

    private func measureTruncation(width: CGFloat) {
        guard width > 0 else { return }
        let font = UIFont.systemFont(ofSize: 15, weight: .medium)
        let attributed = NSAttributedString(string: question, attributes: [.font: font])
        let bounds = attributed.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        #if canImport(UIKit)
        needsExpansion = bounds.height > font.lineHeight * 3 + 1
        #else
        needsExpansion = bounds.height > font.boundingRectForFont.height * 3 + 1
        #endif
    }
}
