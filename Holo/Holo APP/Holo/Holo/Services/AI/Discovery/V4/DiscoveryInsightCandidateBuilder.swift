import Foundation

// 「一个发现」v4 候选构建器（2026-11-20 方案 03-I2，纯逻辑、可单测）。
//
// 输入三路材料，产出双件套：
// - InsightInputPacket：去标识化输入包（画像 + 特征 + 意图），上送模型；
// - SlotValueTable：真实数值表（不上传），CardBuilder 回填 evidence 模板用。
//
// 去标识化纪律（总纲 §4）：
// - 特征 description 一律走无数字模板，数值转为 slot（名称+单位上送，真值留本机）；
// - 意图短句来自用户自己的目标/习惯/想法，剥离数字后上送；
// - 构建完成后逐条断言 description 无数字（防御性仅此一处：入口材料即边界）。
nonisolated enum DiscoveryInsightCandidateBuilder {

    struct Output: Sendable {
        var packet: InsightInputPacket
        var slots: SlotValueTable
        /// featureId → 用户看得懂的短句（2026-11-21 Plus 分层 I2）。只在本机用于预告问题，
        /// 绝不放进 packet 上传；可以含用户自己的习惯名/消费概念名，但不含数字。
        var teaserPhrases: [String: String] = [:]
    }

    /// portrait + features < 3 → 返回 nil（数据不足，不请求）。
    static func build(
        requestId: String = UUID().uuidString,
        portraitStore: PortraitStore,
        featurePacket: CrossDomainFeaturePacket,
        proposals: [HoloKnowledgeRevision] = [],
        recentTopics: [String],
        rejectedAngles: [String],
        windowDays: Int = 28,
        now: Date = Date(),
        shortTermLedger: HoloShortTermEventLedger? = nil,
        allowedDomains: Set<String>? = nil
    ) -> Output? {
        var features: [InsightInputPacket.FeatureItem] = []
        var slots = SlotValueTable()
        var phrases: [String: String] = [:]

        // 1) 跨域异常信号（含睡眠同源个人基线偏移、身体负荷、习惯节律、任务积压、财务预算/支出变化）。
        appendAnomalies(featurePacket, into: &features, slots: &slots, phrases: &phrases)

        // 2) 习惯趋势与节律（断签/回涨与数值变化）。
        appendHabitTrends(featurePacket, into: &features, slots: &slots, phrases: &phrases)

        // 3) 财务反复消费概念（优先吸收财务标签与消费对象）。
        appendFinanceConcepts(featurePacket, into: &features, slots: &slots, phrases: &phrases)

        // 4) 健康睡眠/活动量基线对照。
        appendHealthBaselines(featurePacket, into: &features, slots: &slots, phrases: &phrases)

        // 5) 历史兼容提案（老挖掘器已退役，生产默认空数组）。
        if !proposals.isEmpty {
            appendMinerProposals(proposals, into: &features, slots: &slots)
        }

        // 按用户在「一个发现」设置里勾选的来源模块过滤特征。
        if let allowedDomains {
            features = features.filter { allowedDomains.contains($0.domain) }
        }

        // 数量上限（总纲 §5.1）：异常 > 习惯 > 财务 > 健康，超限截断。
        if features.count > InsightInputPacket.featureLimit {
            features = Array(features.prefix(InsightInputPacket.featureLimit))
        }
        // 截断后只保留还在 features 里的短句（2026-11-21 Plus 分层 I2）。
        let keptIds = Set(features.map(\.id))
        let keptPhrases = phrases.filter { keptIds.contains($0.key) }

        // 画像条目：confirmed/inferred（黑名单条目已被 reject() 移出 entries），
        // 按「用户授权来源模块」+「置信度优先 + 新近优先」过滤截断。
        let portraitItems = portraitStore.entries.values
            .filter { entry in
                guard entry.confidence == .confirmed || entry.confidence == .inferred else { return false }
                if let allowedDomains, !entry.sourceDomains.isEmpty {
                    return entry.sourceDomains.contains(where: { allowedDomains.contains($0) })
                }
                return true
            }
            .sorted {
                if ($0.confidence == .confirmed) != ($1.confidence == .confirmed) {
                    return $0.confidence == .confirmed
                }
                return $0.updatedAt > $1.updatedAt
            }
            .prefix(InsightInputPacket.portraitLimit)
            .map { entry in
                InsightInputPacket.PortraitItem(
                    id: entry.key,
                    dimension: entry.dimension.rawValue,
                    confidence: entry.confidence.rawValue,
                    statement: String(entry.statement.prefix(100)),
                    evidenceSummary: String(entry.evidenceSummary.prefix(100)),
                    sourceDomains: Array(entry.sourceDomains.prefix(7))
                )
            }

        // 用户意图：目标（desiredOutcome 优先）> 想法摘录 > 想坚持的习惯；按授权来源模块过滤，上限 10。
        let rawIntents = buildUserIntents(featurePacket, shortTermLedger: shortTermLedger, now: now)
        let intents: [InsightInputPacket.UserIntentItem]
        if let allowedDomains {
            intents = rawIntents.filter { allowedDomains.contains($0.source) }
        } else {
            intents = rawIntents
        }

        guard portraitItems.count + features.count >= 3 else { return nil }

        // 共用底座黑名单联动：合并「今天」或「画像」用户点「不适用我 / 不准」的规则摘要。
        var mergedRejected = rejectedAngles
        var seenRejected = Set(rejectedAngles)
        for blocked in portraitStore.rejectedBlacklist {
            let cleaned = stripNumerals(blocked.statement.trimmingCharacters(in: .whitespacesAndNewlines))
            guard cleaned.count >= 2, seenRejected.insert(cleaned).inserted else { continue }
            mergedRejected.append(cleaned)
            if mergedRejected.count >= 30 { break }
        }

        let packet = InsightInputPacket(
            schemaVersion: 1,
            kind: "insightInput",
            requestId: requestId,
            window: InsightInputPacket.Window(days: windowDays),
            portrait: Array(portraitItems),
            features: features,
            userIntents: Array(intents.prefix(InsightInputPacket.userIntentLimit)),
            recentTopics: Array(recentTopics.prefix(30)),
            rejectedAngles: Array(mergedRejected.prefix(30))
        )
        return Output(packet: packet, slots: slots, teaserPhrases: keptPhrases)
    }

    // MARK: - 特征蒸馏（无数字模板 + 槽位真值）

    private static func appendAnomalies(
        _ packet: CrossDomainFeaturePacket,
        into features: inout [InsightInputPacket.FeatureItem],
        slots: inout SlotValueTable,
        phrases: inout [String: String]
    ) {
        for (index, anomaly) in packet.anomalies.enumerated() {
            let id = "f_anomaly_\(index)"
            var description = ""
            var direction = "divergent"
            var slotList: [InsightInputPacket.Slot] = []
            var values: [String: String] = [:]
            // 本机预告短句（2026-11-21 Plus 分层 I2，逐字按 01 §5 短句表；default 不生成）。
            var phrase: String?

            switch anomaly.code {
            case "sleep_duration_shorter", "sleep_short":
                description = "近期主睡眠时长比个人常态更短"
                direction = "down"
                slotList = [
                    InsightInputPacket.Slot(name: "avgHours", unit: "hours"),
                    InsightInputPacket.Slot(name: "deltaMinutes", unit: "minutes"),
                ]
                if let avg = packet.health.sleep.recentAvgHours {
                    values["avgHours"] = String(format: "%.1f", avg)
                }
                if let delta = packet.health.sleep.durationDeltaMinutes {
                    values["deltaMinutes"] = String(abs(delta))
                }
                phrase = "最近你睡得比平时短"
            case "sleep_duration_longer":
                description = "近期主睡眠时长比个人常态更长"
                direction = "up"
                slotList = [
                    InsightInputPacket.Slot(name: "avgHours", unit: "hours"),
                    InsightInputPacket.Slot(name: "deltaMinutes", unit: "minutes"),
                ]
                if let avg = packet.health.sleep.recentAvgHours {
                    values["avgHours"] = String(format: "%.1f", avg)
                }
                if let delta = packet.health.sleep.durationDeltaMinutes {
                    values["deltaMinutes"] = String(abs(delta))
                }
                phrase = "最近你睡得比平时更充足"
            case "sleep_onset_later", "sleep_later", "sleep_late":
                description = "近期入睡时间比个人常态更晚"
                direction = "up"
                slotList = [
                    InsightInputPacket.Slot(name: "shiftMinutes", unit: "minutes"),
                    InsightInputPacket.Slot(name: "recentBedtime", unit: "clock"),
                ]
                if let shift = packet.health.sleep.bedtimeShiftMinutes { values["shiftMinutes"] = String(abs(shift)) }
                if let bed = packet.health.sleep.recentAvgBedtimeHHMM { values["recentBedtime"] = bed }
                phrase = "最近你睡得越来越晚"
            case "sleep_onset_earlier":
                description = "近期入睡时间比个人常态更早"
                direction = "down"
                slotList = [
                    InsightInputPacket.Slot(name: "shiftMinutes", unit: "minutes"),
                    InsightInputPacket.Slot(name: "recentBedtime", unit: "clock"),
                ]
                if let shift = packet.health.sleep.bedtimeShiftMinutes { values["shiftMinutes"] = String(abs(shift)) }
                if let bed = packet.health.sleep.recentAvgBedtimeHHMM { values["recentBedtime"] = bed }
                phrase = "最近你睡得比平时更早了"
            case "body_load_elevated":
                let cal = packet.health.bodyLoad?.recentCalibrations.first
                description = cal.map { "近期身体负荷偏高或晨起恢复偏弱，体感偏\($0)" } ?? "近期身体负荷偏高或晨起恢复偏弱"
                direction = "up"
                phrase = "最近身体负荷偏高、恢复偏弱"
            case "activity_drop":
                description = "活动量比之前明显减少"
                direction = "down"
                slotList = [
                    InsightInputPacket.Slot(name: "stepsChangePct", unit: "percent"),
                    InsightInputPacket.Slot(name: "recentAvgSteps", unit: "steps"),
                ]
                if let pct = packet.health.activity.stepsChangePercent { values["stepsChangePct"] = String(abs(pct)) }
                if let steps = packet.health.activity.recentAvgSteps { values["recentAvgSteps"] = String(steps) }
                phrase = "最近你走路、运动少了"
            case "activity_surge":
                description = "活动量比之前明显回升"
                direction = "up"
                slotList = [
                    InsightInputPacket.Slot(name: "stepsChangePct", unit: "percent"),
                    InsightInputPacket.Slot(name: "recentAvgSteps", unit: "steps"),
                ]
                if let pct = packet.health.activity.stepsChangePercent { values["stepsChangePct"] = String(abs(pct)) }
                if let steps = packet.health.activity.recentAvgSteps { values["recentAvgSteps"] = String(steps) }
                phrase = "最近你活动量明显回升了"
            case "habit_weekly_lag":
                description = stripNumerals("周频习惯\(wrappedName(habitName(from: anomaly.summary)))本周进度落后于往常节奏")
                direction = "down"
                phrase = "\(wrappedName(habitName(from: anomaly.summary)))这周进度比平时慢"
            case "bad_habit_over_limit":
                description = stripNumerals("待控习惯\(wrappedName(habitName(from: anomaly.summary)))昨日出现超限")
                direction = "up"
                phrase = "\(wrappedName(habitName(from: anomaly.summary)))昨天超限了"
            case "habit_drop":
                description = stripNumerals("习惯\(wrappedName(habitName(from: anomaly.summary)))近期打卡明显回落")
                direction = "down"
                phrase = "\(wrappedName(habitName(from: anomaly.summary)))最近打卡变少了"
            case "finance_over_budget":
                let cats = (packet.finance.overBudgetCategories ?? []).prefix(2).joined(separator: "、")
                description = cats.isEmpty ? "部分消费类目超出本月预算" : stripNumerals("\(cats)等类目超出本月预算")
                direction = "up"
                phrase = "本月部分消费超出了预算"
            case "finance_spend_up", "finance_spend_down":
                let isUp = anomaly.code == "finance_spend_up"
                description = "近期可控支出较上月明显\(isUp ? "增加" : "减少")"
                direction = isUp ? "up" : "down"
                slotList = [InsightInputPacket.Slot(name: "changePct", unit: "percent")]
                if let pct = packet.finance.recent30dExpenseChangePct { values["changePct"] = String(abs(pct)) }
                phrase = "最近可控支出比上月\(isUp ? "多了不少" : "省了不少")"
            case "task_overdue_backlog":
                let topList = packet.taskSummary?.topOverdueList.map { "，集中在「\($0)」" } ?? ""
                description = stripNumerals("近期有未完成逾期任务或反复延期事项\(topList)")
                direction = "up"
                slotList = [InsightInputPacket.Slot(name: "overdueCount", unit: "tasks")]
                if let count = packet.taskSummary?.openOverdueCount { values["overdueCount"] = String(count) }
                phrase = "最近有几项待办一直在延期或逾期"
            case "numeric_habit_up", "numeric_habit_down":
                let isUp = anomaly.code == "numeric_habit_up"
                description = stripNumerals("数值习惯\(wrappedName(habitName(from: anomaly.summary)))的记录值在\(isUp ? "变多" : "变少")")
                direction = isUp ? "up" : "down"
                phrase = "\(wrappedName(habitName(from: anomaly.summary)))最近记的数值在\(isUp ? "变多" : "变少")"
                // 数值真值在 habits.numerics 里按名匹配。
                if let trend = packet.habits.numerics.first(where: { anomaly.summary.contains($0.name) }) {
                    slotList = [
                        InsightInputPacket.Slot(name: "recentValue", unit: trend.unit ?? ""),
                        InsightInputPacket.Slot(name: "earlierValue", unit: trend.unit ?? ""),
                    ]
                    values["recentValue"] = trimNumber(trend.recentAvg)
                    values["earlierValue"] = trimNumber(trend.earliestAvg)
                }
            default:
                // 未知异常码：summary 含数字，不可直接上送——按域生成泛化描述。
                let domainText = ["finance": "财务", "health": "健康", "habit": "习惯"][anomaly.domain] ?? "生活"
                description = "\(domainText)域出现与平时不同的信号"
                direction = "divergent"
            }

            guard !description.isEmpty else { continue }
            features.append(InsightInputPacket.FeatureItem(
                id: id, domain: mapDomain(anomaly.domain), description: description,
                direction: direction, slots: slotList
            ))
            if !values.isEmpty { slots.values[id] = values }
            if let phrase { setPhrase(phrase, for: id, into: &phrases) }
        }
    }

    private static func appendHabitTrends(
        _ packet: CrossDomainFeaturePacket,
        into features: inout [InsightInputPacket.FeatureItem],
        slots: inout SlotValueTable,
        phrases: inout [String: String]
    ) {
        for (index, trend) in packet.habits.checkins.enumerated()
        where trend.direction != "flat" {
            let id = "f_checkin_\(index)"
            let isUp = trend.direction == "up"
            features.append(InsightInputPacket.FeatureItem(
                id: id,
                domain: "habit",
                description: stripNumerals("打卡习惯\(wrappedName(trend.name))近期完成比之前\(isUp ? "多" : "少")"),
                direction: isUp ? "up" : "down",
                slots: [
                    InsightInputPacket.Slot(name: "recentCount", unit: "times"),
                    InsightInputPacket.Slot(name: "baselineCount", unit: "times"),
                ]
            ))
            slots.values[id] = [
                "recentCount": String(trend.recent21dCount),
                "baselineCount": String(trend.baseline21dCount),
            ]
            // C 短句表（2026-11-21 Plus 分层 I2）
            setPhrase("\(wrappedName(trend.name))最近打卡比之前\(isUp ? "多了" : "少了")", for: id, into: &phrases)
        }
    }

    private static func appendFinanceConcepts(
        _ packet: CrossDomainFeaturePacket,
        into features: inout [InsightInputPacket.FeatureItem],
        slots: inout SlotValueTable,
        phrases: inout [String: String]
    ) {
        for (index, concept) in packet.finance.recurringConcepts.enumerated()
        where concept.dominantBand != nil || concept.recent30dCount >= 3 {
            let id = "f_concept_\(index)"
            let band = concept.dominantBand.map { "，多发生在\($0)" } ?? ""
            // 近 30 天占比过半 → up，否则 stable（概念持续存在本身即对照原料）。
            let isUp = Double(concept.recent30dCount) >= Double(concept.count) * 0.5 && concept.count >= 4
            features.append(InsightInputPacket.FeatureItem(
                id: id,
                domain: "finance",
                description: stripNumerals("反复出现的\(wrappedName(concept.concept))消费\(band)"),
                direction: isUp ? "up" : "stable",
                slots: [
                    InsightInputPacket.Slot(name: "recentCount", unit: "times"),
                    InsightInputPacket.Slot(name: "totalCount", unit: "times"),
                    InsightInputPacket.Slot(name: "spanDays", unit: "days"),
                ]
            ))
            slots.values[id] = [
                "recentCount": String(concept.recent30dCount),
                "totalCount": String(concept.count),
                "spanDays": String(concept.spanDays),
            ]
            // 短句表（2026-11-21 Plus 分层 I2）：时段含数字则不追加（setPhrase 兜底丢弃含数字整句）。
            let base = "你经常买\(wrappedName(concept.concept))"
            if let rawBand = concept.dominantBand, !rawBand.isEmpty {
                setPhrase("\(base)，多在\(rawBand)", for: id, into: &phrases)
            } else {
                setPhrase(base, for: id, into: &phrases)
            }
        }
    }

    private static func appendHealthBaselines(
        _ packet: CrossDomainFeaturePacket,
        into features: inout [InsightInputPacket.FeatureItem],
        slots: inout SlotValueTable,
        phrases: inout [String: String]
    ) {
        let sleep = packet.health.sleep
        if sleep.coverage != .none, let delta = sleep.durationDeltaMinutes, abs(delta) >= 20 {
            let id = "f_sleep_duration"
            let isShort = delta < 0
            features.append(InsightInputPacket.FeatureItem(
                id: id,
                domain: "health",
                description: "近期平均睡眠时长比之前\(isShort ? "更短" : "更长")",
                direction: isShort ? "down" : "up",
                slots: [
                    InsightInputPacket.Slot(name: "recentHours", unit: "hours"),
                    InsightInputPacket.Slot(name: "baselineHours", unit: "hours"),
                    InsightInputPacket.Slot(name: "deltaMinutes", unit: "minutes"),
                ]
            ))
            var values: [String: String] = ["deltaMinutes": String(delta)]
            if let r = sleep.recentAvgHours { values["recentHours"] = String(format: "%.1f", r) }
            if let b = sleep.baselineAvgHours { values["baselineHours"] = String(format: "%.1f", b) }
            slots.values[id] = values
            // 短句表（2026-11-21 Plus 分层 I2）
            setPhrase(isShort ? "最近你睡得比之前短了" : "最近你睡得比之前长了", for: id, into: &phrases)
        }

        let activity = packet.health.activity
        if activity.coverage != .none, let pct = activity.stepsChangePercent, abs(pct) >= 15 {
            let id = "f_steps_change"
            let isUp = pct > 0
            features.append(InsightInputPacket.FeatureItem(
                id: id,
                domain: "health",
                description: "近期日均步数比之前\(isUp ? "更多" : "更少")",
                direction: isUp ? "up" : "down",
                slots: [
                    InsightInputPacket.Slot(name: "changePct", unit: "percent"),
                    InsightInputPacket.Slot(name: "recentAvgSteps", unit: "steps"),
                ]
            ))
            var values: [String: String] = ["changePct": String(pct)]
            if let s = activity.recentAvgSteps { values["recentAvgSteps"] = String(s) }
            slots.values[id] = values
            // 短句表（2026-11-21 Plus 分层 I2）
            setPhrase(isUp ? "最近你每天走的路比之前多了" : "最近你每天走的路比之前少了", for: id, into: &phrases)
        }
    }

    /// 挖掘器提案 → 特征（槽位格式与 v3 DiscoveryTopicService.slotValues 完全同口径：
    /// finance "days|weeks|items"、lateNight "total|late|pct|latestHour"、
    /// trend "recent|previous|delta"、health "matching|higher/lower|total"）。
    private static func appendMinerProposals(
        _ proposals: [HoloKnowledgeRevision],
        into features: inout [InsightInputPacket.FeatureItem],
        slots: inout SlotValueTable
    ) {
        for (index, proposal) in proposals.enumerated() {
            guard let key = proposal.semantic.objectRef else { continue }
            let label = stripNumerals(proposal.topicLabel)
            var description = ""
            var direction = "stable"
            var slotList: [InsightInputPacket.Slot] = []
            var values: [String: String] = [:]
            if !label.isEmpty { values["label"] = label }

            if key.hasPrefix("finance-category:") {
                description = "\(wrappedName(label))的记录天数在变化"
                direction = textDirection(proposal)
                slotList = slotNames(["label", "weeks", "recordDays", "txCount"])
            } else if key.hasPrefix("finance-lateNight:") {
                description = "深夜时段\(wrappedName(label))消费模式与平时不同"
                direction = "divergent"
                slotList = slotNames(["label", "weeks", "latePct", "lateCount", "totalCount", "latestHour"])
            } else if key.hasPrefix("finance-trend:") {
                description = "\(wrappedName(label))近期次数与之前不同"
                direction = textDirection(proposal)
                slotList = slotNames(["label", "weeks", "recentCount", "previousCount", "absDelta"])
            } else if key.hasPrefix("health-metric:") {
                description = "\(wrappedName(label))工作日与周末表现不一致"
                direction = "divergent"
                slotList = slotNames(["label", "weeks", "matchWeeks", "recordDays"])
            } else {
                continue
            }

            // measured 真值拆解（v3 同款，格式注释见上）。
            let parts = (proposal.semantic.objectValue ?? "").split(separator: "|").map(String.init)
            if key.hasPrefix("finance-category:"), parts.count >= 3 {
                values["recordDays"] = parts[0]; values["weeks"] = parts[1]; values["txCount"] = parts[2]
            } else if key.hasPrefix("finance-lateNight:"), parts.count >= 4 {
                values["totalCount"] = parts[0]; values["lateCount"] = parts[1]
                values["latePct"] = parts[2]; values["latestHour"] = parts[3]; values["weeks"] = "4"
            } else if key.hasPrefix("finance-trend:"), parts.count >= 3 {
                values["recentCount"] = parts[0]; values["previousCount"] = parts[1]
                values["absDelta"] = String(abs(Int(parts[2]) ?? 0)); values["weeks"] = "4"
            } else if key.hasPrefix("health-metric:"), parts.count >= 2 {
                values["matchWeeks"] = parts[0]
                values["weeks"] = parts.count >= 3 ? parts[2] : parts[1]
                let events = proposal.initialEvidenceSnapshot.independentEventCount
                if events > 0 {
                    values["recordDays"] = String(events)
                }
            }

            let id = "f_miner_\(index)"
            features.append(InsightInputPacket.FeatureItem(
                id: id, domain: domainString(proposal), description: description,
                direction: direction, slots: slotList
            ))
            slots.values[id] = values
        }
    }

    // MARK: - 用户意图（goal > thought > habit）

    private static func buildUserIntents(
        _ packet: CrossDomainFeaturePacket,
        shortTermLedger: HoloShortTermEventLedger?,
        now: Date
    ) -> [InsightInputPacket.UserIntentItem] {
        // 仅抑制「今天」页 72h 内刚刚处理过的同主题事件，不再用关键词硬删短期想法（交给 AI 语义判断）。
        var suppressedSummaries: [String] = []
        if let shortTermLedger {
            for event in shortTermLedger.events.values where event.expiresAt > now {
                let recentlyHandledOnToday = event.addressedRecords.contains { rec in
                    rec.surface == .today && now.timeIntervalSince(rec.addressedAt) < 72 * 3600
                }
                if recentlyHandledOnToday {
                    suppressedSummaries.append(event.summary)
                }
            }
        }

        var intents: [InsightInputPacket.UserIntentItem] = []
        for (index, goal) in packet.activeGoals.enumerated() where goal.status == "active" {
            let text = stripNumerals(String((goal.desiredOutcome ?? goal.title).prefix(40)))
            guard text.count >= 2 else { continue }
            intents.append(InsightInputPacket.UserIntentItem(id: "u_goal_\(index)", source: "goal", text: text))
        }
        for (index, thought) in packet.thoughts.enumerated() {
            let excerpt = thought.excerpt
            let isSuppressed = suppressedSummaries.contains { summary in
                summary.count >= 4 && excerpt.count >= 4
                    && (summary.contains(excerpt) || excerpt.contains(summary))
            }
            if isSuppressed { continue }
            let text = stripNumerals(String(excerpt.prefix(40)))
            guard text.count >= 2 else { continue }
            intents.append(InsightInputPacket.UserIntentItem(id: "u_thought_\(index)", source: "thought", text: text))
        }
        // 习惯初衷：近期在下滑的打卡习惯（D4「回应」原料——排除用户有意减少的坏习惯）。
        let struggling = packet.habits.checkins.filter { $0.direction == "down" && $0.isBadHabit != true }.prefix(3)
        for (index, habit) in struggling.enumerated() {
            intents.append(InsightInputPacket.UserIntentItem(
                id: "u_habit_\(index)", source: "habit",
                text: stripNumerals("想坚持\(wrappedName(habit.name))")
            ))
        }
        return Array(intents.prefix(InsightInputPacket.userIntentLimit))
    }

    // MARK: - 工具

    /// 短句入表：含数字的直接丢弃（2026-11-21 Plus 分层 I2，数字纪律与判断句同口径）。
    private static func setPhrase(_ phrase: String, for id: String, into phrases: inout [String: String]) {
        guard !InsightNumberDiscipline.containsNumerals(in: phrase) else { return }
        phrases[id] = phrase
    }

    private static let quantitativeStripRegex = try? NSRegularExpression(
        pattern: "[0-9０-９]+(?:\\.[0-9０-９]+)?[周天日次个块笔杯元小时分钟秒月年点成倍斤公斤公里步%]?|[零一二两三四五六七八九十百千万亿半]+(?:小时|分钟|秒钟|周|天|日|次|个月|月|年|点|杯|笔|条|成|倍|元|块|斤|公斤|公里|步|%)|几分之[零一二两三四五六七八九十百千万亿]*|百分之[零一二两三四五六七八九十百千万亿]*"
    )

    /// 剥离定量统计数字（与新版定量数字纪律同口径）：
    /// 清除阿拉伯/全角数字和「数字+量词」，保留「一个人」「周二」「一会儿」「一般」「一直」等自然中文。
    static func stripNumerals(_ text: String) -> String {
        guard let regex = quantitativeStripRegex else {
            return text.trimmingCharacters(in: .whitespaces)
        }
        let range = NSRange(text.startIndex..., in: text)
        let stripped = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        return stripped
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func wrappedName(_ name: String) -> String {
        let clipped = stripNumerals(String(name.prefix(16)))
        return clipped.isEmpty ? "某个习惯" : "「\(clipped)」"
    }

    private static func habitName(from summary: String) -> String {
        // 异常摘要格式：数值习惯「name」近N天变化…——取书名号内。
        guard let start = summary.firstIndex(of: "「"), let end = summary.firstIndex(of: "」"), start < end else {
            return ""
        }
        return String(summary[summary.index(after: start)..<end])
    }

    private static func textDirection(_ proposal: HoloKnowledgeRevision) -> String {
        let text = proposal.semantic.displayText
        if text.contains("高于") || text.contains("更多") || text.contains("变多") { return "up" }
        if text.contains("低于") || text.contains("更少") || text.contains("变少") { return "down" }
        return "stable"
    }

    private static func domainString(_ proposal: HoloKnowledgeRevision) -> String {
        switch proposal.domains.first {
        case .finance: return "finance"
        case .health: return "health"
        case .habit: return "habit"
        case .task: return "task"
        case .goal: return "goal"
        case .thought: return "thought"
        default: return "profile"
        }
    }

    private static func mapDomain(_ raw: String) -> String {
        switch raw.lowercased() {
        case "finance": return "finance"
        case "health": return "health"
        case "habit": return "habit"
        case "task": return "task"
        case "goal": return "goal"
        case "profile": return "profile"
        default: return "thought"
        }
    }

    private static func slotNames(_ names: [String]) -> [InsightInputPacket.Slot] {
        names.map { InsightInputPacket.Slot(name: $0, unit: "") }
    }

    private static func trimNumber(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.2f", value)
    }
}
