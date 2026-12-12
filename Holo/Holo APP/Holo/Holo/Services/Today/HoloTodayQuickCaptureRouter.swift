//
//  HoloTodayQuickCaptureRouter.swift
//  Holo
//
//  Phase 2：「今天」底部快捷输入本地零成本分流器。
//  - 纯文字自动归档为今日待办或想法（不额外消耗模型额度）。
//

import Foundation

nonisolated enum HoloTodayQuickCaptureIntent: Equatable, Sendable {
    case task(title: String)
    case thought(content: String)
}

nonisolated enum HoloTodayQuickCaptureRouter {

    private static let explicitTaskPrefixes = ["待办：", "待办:", "待办 ", "todo:", "todo ", "TODO ", "提醒：", "提醒:", "提醒 "]
    private static let actionCues = ["记得", "别忘了", "别忘记", "要记得"]

    static func classify(_ rawText: String) -> HoloTodayQuickCaptureIntent? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        for prefix in explicitTaskPrefixes {
            if trimmed.lowercased().hasPrefix(prefix.lowercased()) {
                let body = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    return .task(title: String(body.prefix(80)))
                }
            }
        }

        if trimmed.count <= 40, actionCues.contains(where: { trimmed.contains($0) }) {
            return .task(title: String(trimmed.prefix(80)))
        }

        return .thought(content: trimmed)
    }

    @MainActor
    static func capture(_ rawText: String) -> String? {
        guard let intent = classify(rawText) else { return nil }
        switch intent {
        case .task(let title):
            do {
                _ = try TodoRepository.shared.createTask(
                    title: title,
                    dueDate: Calendar.current.startOfDay(for: Date()),
                    isAllDay: true
                )
                return "已加入今日待办"
            } catch {
                return "保存待办失败，请稍后重试"
            }

        case .thought(let content):
            do {
                let thought = try ThoughtRepository().create(content: content)
                let now = Date()
                let dir = UnderstandingShadowRunner.storageDirectory()
                var ledger = HoloShortTermEventLedger.load(directory: dir, now: now)
                HoloShortTermEventIngestor.ingestSingleThought(
                    ThoughtFeatureInput(id: thought.id.uuidString, text: content, createdAt: thought.createdAt),
                    into: &ledger,
                    now: now
                )
                try? ledger.save(to: dir)
                NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
                return "已记为想法"
            } catch {
                return "保存想法失败，请稍后重试"
            }
        }
    }
}
