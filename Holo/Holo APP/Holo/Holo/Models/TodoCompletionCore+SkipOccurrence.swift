//
//  TodoCompletionCore+SkipOccurrence.swift
//  Holo
//
//  重复任务「跳过这一次」的核心（2026-12-22 功能完整性审计 TASK-001/002）：
//  重复规则同一时刻只挂在「当前这一期」上（见 TodoCompletionCore），直接删除当前期会让
//  规则随它一起走，整条重复就此静默终止。跳过 = 先按规则生成下一期并把规则接力过去，
//  当前这一期保持未完成，由调用方决定删除还是保留。
//

import Foundation
import CoreData

extension TodoCompletionCore {

    /// 跳过当前这一期：生成下一期，重复规则接力到下一期（「重复 N 次」的剩余期数随之递减）。
    /// - Returns: 生成的下一期；任务不是重复任务或已达结束条件（不会再有下一期）时为 nil
    @discardableResult
    static func skipCurrentOccurrence(
        of task: TodoTask,
        in context: NSManagedObjectContext,
        now: Date = Date()
    ) throws -> TodoTask? {
        guard let rule = task.repeatRule else { return nil }
        guard let nextDate = rule.nextOccurrence(from: task.dueDate ?? now, now: now) else {
            return nil
        }

        let nextTask = makeNextOccurrence(of: task, dueDate: nextDate, now: now, in: context)
        nextTask.repeatRule = rule
        rule.untilCount = max(0, rule.untilCount - 1)

        try context.save()
        return nextTask
    }
}
