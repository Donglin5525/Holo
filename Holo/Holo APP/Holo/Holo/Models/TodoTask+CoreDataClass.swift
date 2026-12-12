//
//  TodoTask+CoreDataClass.swift
//  Holo
//
//  待办任务实体类
//

import Foundation
import CoreData

@objc(TodoTask)
class TodoTask: NSManagedObject {
    @nonobjc nonisolated public class func fetchRequest() -> NSFetchRequest<TodoTask> {
        NSFetchRequest<TodoTask>(entityName: "TodoTask")
    }

    // MARK: - @NSManaged Properties

    @NSManaged var id: UUID
    @NSManaged var title: String
    @NSManaged var desc: String?
    @NSManaged var status: String
    @NSManaged var priority: Int16
    /// 轻重缓急：重要性 0=暂未判断 1=重要 2=不重要（枚举桥接见 TaskClassification.swift）
    @NSManaged var importanceRaw: Int16
    /// 轻重缓急：紧急方式 0=按日期 1=手动紧急 2=手动不紧急
    @NSManaged var urgencyModeRaw: Int16
    @NSManaged var dueDate: Date?
    @NSManaged var isAllDay: Bool
    /// 模糊时段 0=精确/未知 1=上午 2=中午 3=下午 4=晚上（枚举桥接见 TaskTimeWindow.swift）
    @NSManaged var timeWindowRaw: Int16
    /// 计划时间段开始（时间块）：与 plannedEnd 成对出现，两者同时有值或同时为空；不允许跨天
    @NSManaged var plannedStart: Date?
    /// 计划时间段结束
    @NSManaged var plannedEnd: Date?
    /// 实际用时（分钟）：完成带时间段任务时可选确认
    @NSManaged var actualDurationMinutes: NSNumber?
    @NSManaged var completed: Bool
    @NSManaged var completedAt: Date?
    @NSManaged var archived: Bool
    @NSManaged var deletedFlag: Bool
    /// AI 确认流程的来源消息 ID（对账用，与 Transaction.aiSourceMessageId 同构）
    @NSManaged var aiSourceMessageId: String?
    /// AI 确认流程的来源 execution item ID
    @NSManaged var aiSourceItemId: String?
    @NSManaged var deletedAt: Date?
    @NSManaged var createdAt: Date
    @NSManaged var updatedAt: Date

    // MARK: - Reminder Properties

    @NSManaged var reminders: Data?
    @NSManaged var hasDailyReminder: Bool
    @NSManaged var smartReminderEnabled: Bool
    @NSManaged var smartReminderSchedule: Data?

    // MARK: - Kanban Properties

    @NSManaged var isDailyRitual: Bool

    /// 累计延期次数（每次延期 +1，撤回时回滚；卡片以此显示「已延期 N 次」）
    @NSManaged var postponedCount: Int16

    // MARK: - Relationships

    @NSManaged var list: TodoList?
    @NSManaged var tags: NSSet?
    @NSManaged var checkItems: NSSet?
    @NSManaged var attachments: NSSet?
    @NSManaged var repeatRule: RepeatRule?

    // MARK: - Goal Relationship

    @NSManaged var goal: Goal?

    // MARK: - Source Thought Relationship（想法转任务后的来源关联）

    @NSManaged var sourceThought: Thought?

    // MARK: - Source Anniversary（纪念日自动生成任务的来源关联）

    /// 标记本任务由某个纪念日自动生成。用 UUID 而非 CoreData 关系，
    /// 解耦纪念日与任务的生命周期（删除纪念日时不强删任务）。
    @NSManaged var sourceAnniversaryId: UUID?

    // MARK: - Source Text Snippet（想法转任务的来源文字快照）

    /// 选中文字转任务时，被选中的文字原文快照。用于正文 ✅ 标记反向定位。
    /// nil = 非选中转化（整篇转化或纪念日生成等）。
    @NSManaged var sourceTextSnippet: String?

    // MARK: - Execution（分步推进兼容字段，2026-09-25 实施规格 §7.2-A）

    /// 0=普通任务（原有完成语义）；1=分步执行模型接管（清单全勾不再自动完成根）。
    /// 数据语义由此字段固定，不随灰度 flag 改变。
    @NSManaged var executionSchemaVersion: Int16

    /// 本地快速定位当前有效版本的提示指针；完整版本选择仍需验证版本链
    @NSManaged var activeExecutionRevisionID: UUID?
}

// MARK: - Core Data Generated Accessors

extension TodoTask {
    @objc(addTagsObject:)
    @NSManaged func addToTags(_ value: TodoTag)

    @objc(removeTagsObject:)
    @NSManaged func removeFromTags(_ value: TodoTag)

    @objc(addTags:)
    @NSManaged func addToTags(_ values: Set<TodoTag>)

    @objc(removeTags:)
    @NSManaged func removeFromTags(_ values: Set<TodoTag>)

    @objc(addCheckItemsObject:)
    @NSManaged func addCheckItems(_ value: CheckItem)

    @objc(removeCheckItemsObject:)
    @NSManaged func removeCheckItems(_ value: CheckItem)

    @objc(addCheckItems:)
    @NSManaged func addCheckItems(_ values: Set<CheckItem>)

    @objc(removeCheckItems:)
    @NSManaged func removeCheckItems(_ values: Set<CheckItem>)

    @objc(addAttachmentsObject:)
    @NSManaged func addAttachments(_ value: TaskAttachment)

    @objc(removeAttachmentsObject:)
    @NSManaged func removeFromAttachments(_ value: TaskAttachment)

    @objc(addAttachments:)
    @NSManaged func addAttachments(_ values: Set<TaskAttachment>)

    @objc(removeAttachments:)
    @NSManaged func removeFromAttachments(_ values: Set<TaskAttachment>)
}

// MARK: - 模糊时段枚举（与 TodoTask.timeWindowRaw 一一对应，放在 Models 层避免数据层逆向依赖 Services）

/// 任务的模糊时段（「周五下午去打球」里的「下午」）。
/// 冲突判定按整段算（宽松判断），落库值为 TodoTask.timeWindowRaw；0 = 精确钟点或未知。
/// 方案：docs/todo/plans/2026-11-27-任务日程冲突提示.md §2.2
nonisolated enum TaskTimeWindow: Int16, CaseIterable, Equatable, Sendable {
    case unspecified = 0
    case morning = 1
    case noon = 2
    case afternoon = 3
    case evening = 4

    /// 时段覆盖的钟点范围 [start, end)
    var hourRange: (start: Int, end: Int)? {
        switch self {
        case .unspecified: return nil
        case .morning: return (8, 12)
        case .noon: return (11, 14)
        case .afternoon: return (13, 18)
        case .evening: return (18, 22)
        }
    }

    /// 落库 dueDate 用的代表钟点，与意图解析的时段映射一致（上午 9 / 中午 12 / 下午 15 / 晚上 20）
    var representativeHour: Int? {
        switch self {
        case .unspecified: return nil
        case .morning: return 9
        case .noon: return 12
        case .afternoon: return 15
        case .evening: return 20
        }
    }

    var label: String {
        switch self {
        case .unspecified: return ""
        case .morning: return String(localized: "上午")
        case .noon: return String(localized: "中午")
        case .afternoon: return String(localized: "下午")
        case .evening: return String(localized: "晚上")
        }
    }

    /// 指定日期上该时段的区间
    func interval(on day: Date, calendar: Calendar) -> DateInterval? {
        guard let range = hourRange else { return nil }
        let dayStart = calendar.startOfDay(for: day)
        guard let start = calendar.date(byAdding: .hour, value: range.start, to: dayStart),
              let end = calendar.date(byAdding: .hour, value: range.end, to: dayStart) else { return nil }
        return DateInterval(start: start, end: end)
    }
}
