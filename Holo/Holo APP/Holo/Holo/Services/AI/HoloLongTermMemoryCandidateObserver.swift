//
//  HoloLongTermMemoryCandidateObserver.swift
//  Holo
//
//  监听 MemoryInsight 生成事件，异步提取长期记忆候选
//  通知携带 card 数据，避免后台线程访问 Core Data
//

import Foundation
import os.log

enum HoloLongTermMemoryCandidateObserver {

    private static let logger = Logger(subsystem: "com.holo.app", category: "MemoryCandidateObserver")
    private static var observer: NSObjectProtocol?

    private nonisolated struct RawCardInput: Sendable {
        let id: String
        let title: String
        let summary: String
        let patternType: String
        let cardTypeRaw: String
        let evidence: [[String: String]]
        let memoryCandidate: [String: String]?
    }

    // MARK: - Start Observing

    static func startObserving() {
        guard observer == nil else { return }

        observer = NotificationCenter.default.addObserver(
            forName: .memoryInsightDidGenerate,
            object: nil,
            queue: OperationQueue()
        ) { notification in
            guard let insightID = notification.userInfo?["insightID"] as? String,
                  let cards = notification.userInfo?["cards"] as? [[String: Any]] else { return }
            let parsedCards: [RawCardInput] = cards.compactMap { cardData in
                guard let cardID = cardData["id"] as? String,
                      let title = cardData["title"] as? String,
                      let summary = cardData["summary"] as? String,
                      let patternType = cardData["patternType"] as? String,
                      !patternType.isEmpty,
                      let evidenceData = cardData["evidence"] as? [[String: String]],
                      !evidenceData.isEmpty else { return nil }
                return RawCardInput(
                    id: cardID,
                    title: title,
                    summary: summary,
                    patternType: patternType,
                    cardTypeRaw: cardData["cardType"] as? String ?? "habit",
                    evidence: evidenceData,
                    memoryCandidate: cardData["memoryCandidate"] as? [String: String]
                )
            }
            guard !parsedCards.isEmpty else { return }
            // 写入权切换（报告融合理解方案 §九）：新链路已拥有该回放时旧链路跳过，
            // 禁止双写晋升。两链路开关同时开启才可能命中。
            Task.detached(priority: .utility) {
                if await HoloReportUnderstandingCoordinator.ownsReplay(insightID: insightID) {
                    return
                }
                await extractCandidates(from: insightID, cards: parsedCards)
            }
        }
    }

    static func stopObserving() {
        if let obs = observer {
            NotificationCenter.default.removeObserver(obs)
            observer = nil
        }
    }

    // MARK: - Extract Candidates

    private static func extractCandidates(from insightID: String, cards: [RawCardInput]) {
        guard HoloAIFeatureFlags.memoryInsightCandidateExtractionEnabled else { return }

        logger.info("开始从洞察 \(insightID) 提取长期记忆候选")

        var candidates: [HoloLongTermMemory] = []

        for card in cards {
            let evidence = card.evidence.enumerated().map { index, ev -> HoloLongTermMemoryEvidence in
                HoloLongTermMemoryEvidence(
                    id: "\(insightID)-\(card.id)-ev\(index)",
                    source: .memoryInsight,
                    sourceID: ev["sourceID"],
                    excerpt: ev["excerpt"] ?? "",
                    observedAt: Date()
                )
            }

            guard let mcData = card.memoryCandidate,
                  let subjectKey = mcData["subjectKey"],
                  let semanticType = mcData["semanticType"],
                  let displaySummary = mcData["displaySummary"],
                  let aiUseSummary = mcData["aiUseSummary"] else {
                logger.info("卡片 \(card.id) 没有完整新格式 memoryCandidate，跳过")
                continue
            }

            let mcPayload = MemoryCandidatePayload(
                subjectKey: subjectKey,
                semanticType: semanticType,
                displaySummary: displaySummary,
                aiUseSummary: aiUseSummary
            )

            let cardType = MemoryInsightCardType(rawValue: card.cardTypeRaw) ?? .habit
            let tempCard = MemoryInsightCard(
                id: card.id,
                type: cardType,
                title: card.title,
                body: card.summary,
                evidence: [],
                suggestedQuestion: nil,
                memoryCandidate: mcPayload
            )

            guard let mapped = MemoryCandidateSemanticMapper.validateAndMap(
                candidate: mcPayload,
                card: tempCard,
                evidence: evidence
            ) else {
                logger.info("Mapper 丢弃不合格新格式候选 \(card.id)")
                continue
            }
            candidates.append(mapped)
        }

        // 候选进入晋升策略
        for candidate in candidates {
            let isNewMemory = !HoloLongTermMemoryStore.load().contains { $0.id == candidate.id }
            // driftSignal 自动设置 21 天过期
            var processedCandidate = candidate
            if candidate.semanticType == .driftSignal && candidate.expiresAt == nil {
                processedCandidate.expiresAt = Calendar.current.date(byAdding: .day, value: 21, to: Date())
            }

            // statMilestone 强制 useScopes 为 displayOnly
            if candidate.semanticType == .statMilestone {
                processedCandidate.useScopes = [.displayOnly, .retrospective]
            }

            let decision = HoloMemoryPromotionPolicy.evaluate(candidate: processedCandidate)
            var didPersist = false
            var receiptMessage: String?
            switch decision {
            case .discard(let reason):
                logger.info("丢弃候选 \(processedCandidate.id)：\(reason)")
            case .observe(let reason):
                logger.info("观察候选 \(processedCandidate.id)：\(reason)")
                didPersist = HoloLongTermMemoryStore.upsertCandidate(processedCandidate)
                receiptMessage = "发现一条可能有用的记忆，等待更多证据：\(processedCandidate.displaySummary)"
            case .silentlyAccept(let reason):
                logger.info("静默写入 \(processedCandidate.id)：\(reason)")
                var accepted = processedCandidate
                accepted.confirmationState = .silentlyAccepted
                didPersist = HoloLongTermMemoryStore.upsertCandidate(accepted)
                receiptMessage = "Holo 已记住：\(accepted.displaySummary)"
            case .requireConfirmation(let reason):
                logger.info("要求确认 \(processedCandidate.id)：\(reason)")
                didPersist = HoloLongTermMemoryStore.upsertCandidate(processedCandidate)
                receiptMessage = "发现一条需要你确认的记忆：\(processedCandidate.displaySummary)"
            }

            if isNewMemory, didPersist, let receiptMessage {
                HoloMemoryReceiptStore.record(
                    kind: .write,
                    channel: .insight,
                    memoryIDs: [processedCandidate.id],
                    message: receiptMessage
                )
            }
        }

        logger.info("从洞察 \(insightID) 提取了 \(candidates.count) 个候选")
    }
}

// MARK: - Notification Name

extension Notification.Name {
    static let memoryInsightDidGenerate = Notification.Name("memoryInsightDidGenerate")
}
