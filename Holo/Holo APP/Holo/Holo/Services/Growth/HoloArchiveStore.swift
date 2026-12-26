//
//  HoloArchiveStore.swift
//  Holo
//
//  「我的积累 · 案头书案」本地 CoreData 读取层。
//  严格遵循后台 context 投影原则：不向主线程传递任何 NSManagedObject，100% 本地计算、0 AI 成本。
//

import Combine
import CoreData
import Foundation
import OSLog

@MainActor
final class HoloArchiveStore: ObservableObject {
    @Published private(set) var snapshot: HoloArchiveSnapshot?
    @Published private(set) var isLoading = false

    private static let logger = Logger(subsystem: "com.holo.app", category: "ArchiveStore")
    private let loader: @Sendable () async throws -> HoloArchiveSnapshot

    init(loader: (@Sendable () async throws -> HoloArchiveSnapshot)? = nil) {
        self.loader = loader ?? {
            await CoreDataStack.shared.waitUntilReady()
            return try await CoreDataStack.shared.performBackgroundTask { context in
                let raw = Self.fetchRawInput(context: context)
                return HoloArchiveBuilder.build(input: raw, now: Date())
            }
        }
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            snapshot = try await loader()
        } catch {
            Self.logger.error("案头书案加载失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - 后台 CoreData 投影（无托管对象逃逸）

    nonisolated static func fetchRawInput(context: NSManagedObjectContext) -> HoloArchiveRawInput {
        let txDates = fetchTransactionDates(context: context)
        let thoughts = fetchThoughts(context: context)
        let habitDays = fetchHabitCheckInDays(context: context)
        let taskDates = fetchCompletedTaskDates(context: context)
        return HoloArchiveRawInput(
            transactionDates: txDates,
            thoughts: thoughts,
            habitCheckInDays: habitDays,
            completedTaskDates: taskDates
        )
    }

    private nonisolated static func fetchTransactionDates(context: NSManagedObjectContext) -> [Date] {
        let request = NSFetchRequest<NSDictionary>(entityName: "Transaction")
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND (type == %@ OR type == %@) AND (isReconciliationAdjustment == NO OR isReconciliationAdjustment == nil)",
            "income", "expense"
        )
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id", "date"]
        let rows = (try? context.fetch(request)) ?? []
        var unique: [UUID: Date] = [:]
        for row in rows {
            guard let id = row["id"] as? UUID, let date = row["date"] as? Date else { continue }
            if unique[id] == nil { unique[id] = date }
        }
        return Array(unique.values)
    }

    private nonisolated static func fetchThoughts(context: NSManagedObjectContext) -> [HoloArchiveRawThought] {
        let request = NSFetchRequest<Thought>(entityName: "Thought")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "deletedAt == nil AND isSoftDeleted == NO"),
            WelcomeNoteSeed.exclusionPredicate
        ])
        request.relationshipKeyPathsForPrefetching = ["tags", "topics"]
        let rows = (try? context.fetch(request)) ?? []
        var seen = Set<UUID>()
        var result: [HoloArchiveRawThought] = []
        result.reserveCapacity(rows.count)

        for thought in rows {
            let id = thought.id
            guard seen.insert(id).inserted else { continue }
            let rawText = thought.content
            let cleaned = rawText
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let excerpt = String(cleaned.prefix(58)) + (cleaned.count > 58 ? "…" : "")

            var names: [String] = []
            if let tagSet = thought.tags as? Set<ThoughtTag> {
                for tag in tagSet where tag.deletedAt == nil {
                    let trimmed = tag.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { names.append(trimmed) }
                }
            }
            if names.isEmpty, let topicSet = thought.topics as? Set<Topic> {
                for topic in topicSet where topic.deletedAt == nil {
                    let trimmed = topic.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { names.append(trimmed) }
                }
            }

            result.append(
                HoloArchiveRawThought(
                    date: thought.createdAt,
                    wordCount: cleaned.count,
                    excerpt: excerpt,
                    topicNames: names
                )
            )
        }
        return result
    }

    private nonisolated static func fetchHabitCheckInDays(context: NSManagedObjectContext) -> [Date] {
        let activeIds = MemoryDayCountQuery.activeHabitIds(context: context)
        guard !activeIds.isEmpty else { return [] }
        let request = NSFetchRequest<NSDictionary>(entityName: "HabitRecord")
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "habitId IN %@ AND deletedAt == nil", activeIds),
            MemoryDayCountQuery.excludeCancelledCheckInPredicate
        ])
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id", "date"]
        let rows = (try? context.fetch(request)) ?? []
        var unique: [UUID: Date] = [:]
        for row in rows {
            guard let id = row["id"] as? UUID, let date = row["date"] as? Date else { continue }
            if unique[id] == nil { unique[id] = date }
        }
        return Array(unique.values)
    }

    private nonisolated static func fetchCompletedTaskDates(context: NSManagedObjectContext) -> [Date] {
        let request = NSFetchRequest<NSDictionary>(entityName: "TodoTask")
        request.predicate = NSPredicate(
            format: "deletedAt == nil AND archived == NO AND completed == YES AND completedAt != nil"
        )
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id", "completedAt"]
        let rows = (try? context.fetch(request)) ?? []
        var unique: [UUID: Date] = [:]
        for row in rows {
            guard let id = row["id"] as? UUID, let date = row["completedAt"] as? Date else { continue }
            if unique[id] == nil { unique[id] = date }
        }
        return Array(unique.values)
    }
}
