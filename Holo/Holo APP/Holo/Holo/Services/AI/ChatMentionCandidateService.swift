//
//  ChatMentionCandidateService.swift
//  Holo
//
//  P1-4 输入框 @ 引用真实生活对象（对标 Cursor @file）：
//  覆盖 4 类高频真实对象（未完成任务 / 进行中目标 / 消费预算与分类 / 近期想法），
//  严格过滤软删/回收站与不可见数据（遵循质量红线 §7 数据沙箱隔离）。
//

import CoreData
import Foundation

/// 可在对话输入舱通过 @ 引用的生活对象类型
nonisolated enum ChatMentionKind: String, Hashable, Sendable {
    case task
    case goal
    case budget
    case thought

    var displayLabel: String {
        switch self {
        case .task: return String(localized: "任务")
        case .goal: return String(localized: "目标")
        case .budget: return String(localized: "预算")
        case .thought: return String(localized: "想法")
        }
    }
}

/// 单个 @ 引用候选项（值类型，安全跨线程与视图渲染）
nonisolated struct ChatMentionCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let kind: ChatMentionKind
    let title: String
    let subtitle: String
    let entityId: UUID?
}

/// 待发送的图片附件（P1-5 先挂缩略图预览 + 配话同发）
nonisolated struct ChatPendingImageAttachment: Identifiable, Equatable, Sendable {
    let id: UUID
    let data: Data

    init(id: UUID = UUID(), data: Data) {
        self.id = id
        self.data = data
    }
}

/// @ 触发词解析与消息上下文拼装（纯函数，单测直接覆盖）
nonisolated enum ChatMentionQueryParser {

    /// 判定 `@` 前一个字符是否构成合法引用边界：排除邮箱地址（如 `test@gmail.com` / `a.b@foo.io`）。
    private static func isValidMentionBoundary(before atIndex: String.Index, in text: String) -> Bool {
        guard atIndex > text.startIndex else { return true }
        let prev = text[text.index(before: atIndex)]
        if prev.isASCII && (prev.isLetter || prev.isNumber || prev == "." || prev == "_" || prev == "-" || prev == "+") {
            return false
        }
        return true
    }

    /// 检查输入框末尾是否处于 `@` 或 `@关键词` 触发态；
    /// 遇到空白/换行或前接 ASCII 邮箱字符时退出触发态返回 nil。
    static func activeQuery(in text: String) -> String? {
        guard let atIndex = text.lastIndex(of: "@") else { return nil }
        guard isValidMentionBoundary(before: atIndex, in: text) else { return nil }
        let afterAt = text[text.index(after: atIndex)...]
        if afterAt.contains(where: { $0.isWhitespace || $0.isNewline }) {
            return nil
        }
        return String(afterAt)
    }

    /// 选中候选对象后移除末尾的 `@关键词` 触发片段
    static func removingTrailingMentionTrigger(from text: String) -> String {
        guard let atIndex = text.lastIndex(of: "@") else { return text }
        guard isValidMentionBoundary(before: atIndex, in: text) else { return text }
        let afterAt = text[text.index(after: atIndex)...]
        if afterAt.contains(where: { $0.isWhitespace || $0.isNewline }) {
            return text
        }
        return String(text[..<atIndex])
    }

    /// 将选中的生活对象组装成清晰的上下文锚点前缀随请求发送，消灭口语指代歧义
    static func composeMessage(body: String, mentions: [ChatMentionCandidate]) -> String {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mentions.isEmpty else { return trimmedBody }

        let anchorList = mentions.map { "\($0.kind.displayLabel)「\($0.title)」" }.joined(separator: "、")
        if trimmedBody.isEmpty {
            return String(localized: "关于 \(anchorList)")
        }
        return "[\(String(localized: "引用"))：\(anchorList)]\n\(trimmedBody)"
    }
}

/// 从本地真实生活记录拉取 @ 候选项（仅读取未删除的活跃记录）
@MainActor
final class ChatMentionCandidateService {
    static let shared = ChatMentionCandidateService()

    private var cachedPool: [ChatMentionCandidate] = []
    private var cachedAt: Date?
    private let cacheTTL: TimeInterval = 30
    private var saveObserver: NSObjectProtocol?

    private init() {
        saveObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSManagedObjectContextDidSave,
            object: CoreDataStack.shared.viewContext,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let userInfo = notification.userInfo
            let changed: [NSManagedObject] =
                Array((userInfo?[NSInsertedObjectsKey] as? Set<NSManagedObject>) ?? [])
                + Array((userInfo?[NSUpdatedObjectsKey] as? Set<NSManagedObject>) ?? [])
                + Array((userInfo?[NSDeletedObjectsKey] as? Set<NSManagedObject>) ?? [])
            let affectsCandidates = changed.contains {
                $0 is TodoTask || $0 is Goal || $0 is Budget || $0 is Category || $0 is Thought
            }
            if affectsCandidates {
                MainActor.assumeIsolated {
                    self.invalidateCache()
                }
            }
        }
    }

    func invalidateCache() {
        cachedAt = nil
    }

    func loadCandidates(query: String, limit: Int = 5) -> [ChatMentionCandidate] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pool: [ChatMentionCandidate]
        if let cachedAt, Date().timeIntervalSince(cachedAt) < cacheTTL {
            pool = cachedPool
        } else {
            pool = fetchFreshPool()
            cachedPool = pool
            cachedAt = Date()
        }

        // 按关键词过滤；无关键词时四类各优先露 1~2 条，保证多样性
        if keyword.isEmpty {
            return Self.balancedSelection(from: pool, limit: limit)
        }

        let filtered = pool.filter {
            $0.title.lowercased().contains(keyword)
                || $0.kind.displayLabel.lowercased().contains(keyword)
                || $0.subtitle.lowercased().contains(keyword)
        }
        return Array(filtered.prefix(limit))
    }

    private func fetchFreshPool() -> [ChatMentionCandidate] {
        var pool: [ChatMentionCandidate] = []

        // 1. 近期未完成任务（过滤已完成与软删）
        let tasks = TodoRepository.shared.activeTasks
            .filter { !$0.completed && !$0.deletedFlag }
            .prefix(8)
        for task in tasks {
            let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let dueHint = task.dueDate.map { Self.shortDateLabel($0) } ?? String(localized: "未完成")
            pool.append(ChatMentionCandidate(
                id: "task-\(task.id.uuidString)",
                kind: .task,
                title: title,
                subtitle: dueHint,
                entityId: task.id
            ))
        }

        // 2. 进行中的目标
        let goals = GoalRepository.shared.activeGoalsForAI(limit: 6)
        for goal in goals {
            let title = goal.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            pool.append(ChatMentionCandidate(
                id: "goal-\(goal.id.uuidString)",
                kind: .goal,
                title: title,
                subtitle: String(localized: "进行中"),
                entityId: goal.id
            ))
        }

        // 3. 常用预算 / 消费分类
        let financeRepo = FinanceRepository.shared
        let context = CoreDataStack.shared.viewContext
        var seenBudgetTitles: Set<String> = []
        if let defaultAccount = financeRepo.getDefaultAccountSync() {
            let categoryBudgets = BudgetRepository.shared.getCategoryBudgets(forAccount: defaultAccount.id)
            // 按 id 查分类名称（遵循红线 §3.8：使用 uniquingKeysWith 避免 iCloud 副本重复 id 崩溃）
            let catReq: NSFetchRequest<Category> = Category.fetchRequest()
            let allCategories = (try? context.fetch(catReq)) ?? []
            let categoryNameById = Dictionary(
                allCategories.map { ($0.id, $0.name) },
                uniquingKeysWith: { first, _ in first }
            )
            for budget in categoryBudgets.prefix(6) {
                let rawName = budget.categoryId.flatMap { categoryNameById[$0] } ?? ""
                let categoryName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = categoryName.isEmpty ? String(localized: "总预算") : "\(categoryName)预算"
                guard !seenBudgetTitles.contains(title) else { continue }
                seenBudgetTitles.insert(title)
                let amountValue = (budget.amount as Decimal?) ?? 0
                let subtitle = String(localized: "额度 ¥\(NSDecimalNumber(decimal: amountValue).intValue)")
                pool.append(ChatMentionCandidate(
                    id: "budget-\(budget.id.uuidString)",
                    kind: .budget,
                    title: title,
                    subtitle: subtitle,
                    entityId: budget.id
                ))
            }
        }
        // 若用户未设分类预算，补充常用支出分类（餐饮/交通/购物等）方便直接引用
        if seenBudgetTitles.isEmpty {
            let fallbackCategories = [
                String(localized: "餐饮预算"),
                String(localized: "交通预算"),
                String(localized: "本月总支出")
            ]
            for title in fallbackCategories {
                pool.append(ChatMentionCandidate(
                    id: "budget-fallback-\(title)",
                    kind: .budget,
                    title: title,
                    subtitle: String(localized: "财务"),
                    entityId: nil
                ))
            }
        }

        // 4. 近期想法（走 AI 可见谓词，过滤软删、归档与隐藏）
        let thoughtRequest: NSFetchRequest<Thought> = Thought.fetchRequest()
        thoughtRequest.predicate = ThoughtAIAudience.aiVisible(
            NSPredicate(format: "deletedAt == nil AND isSoftDeleted == NO AND isArchived == NO")
        )
        thoughtRequest.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
        thoughtRequest.fetchLimit = 5
        if let thoughts = try? context.fetch(thoughtRequest) {
            for thought in thoughts {
                let raw = thought.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { continue }
                let firstLine = raw.components(separatedBy: .newlines).first ?? raw
                let title = firstLine.count > 16 ? String(firstLine.prefix(16)) + "…" : firstLine
                pool.append(ChatMentionCandidate(
                    id: "thought-\(thought.id.uuidString)",
                    kind: .thought,
                    title: title,
                    subtitle: Self.shortDateLabel(thought.updatedAt),
                    entityId: thought.id
                ))
            }
        }

        return pool
    }

    /// 无搜索词时四类对象轮流优先露面，避免单一类型霸屏
    static func balancedSelection(from pool: [ChatMentionCandidate], limit: Int) -> [ChatMentionCandidate] {
        let order: [ChatMentionKind] = [.task, .goal, .budget, .thought]
        var buckets: [ChatMentionKind: [ChatMentionCandidate]] = [:]
        for item in pool {
            buckets[item.kind, default: []].append(item)
        }
        var result: [ChatMentionCandidate] = []
        var round = 0
        while result.count < limit {
            var addedThisRound = false
            for kind in order {
                guard result.count < limit else { break }
                if let list = buckets[kind], round < list.count {
                    result.append(list[round])
                    addedThisRound = true
                }
            }
            if !addedThisRound { break }
            round += 1
        }
        return result
    }

    private static func shortDateLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "今天") }
        if calendar.isDateInTomorrow(date) { return String(localized: "明天") }
        let comps = calendar.dateComponents([.month, .day], from: date)
        return "\(comps.month ?? 1)/\(comps.day ?? 1)"
    }
}
