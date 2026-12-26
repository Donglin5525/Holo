//
//  TodoRepository+SkipOccurrence.swift
//  Holo
//
//  重复任务「跳过这一次」的仓库入口（2026-12-22 功能完整性审计 TASK-001/002）。
//  用于「这周例会不开了」这类只想删掉这一期、以后照常重复的场景：
//  此前直接 deleteTask 会把重复规则连同当前期一起送进回收站，之后再也不出现，且没有任何提示。
//

import Foundation

extension TodoRepository {

    /// 跳过重复任务的当前这一期：先生成下一期并把重复规则接力过去，再把当前这一期移入回收站，
    /// 下一期的提醒随之排期。
    /// - Returns: 生成的下一期；任务不是重复任务或已达结束条件时为 nil（此时等同普通删除）
    @discardableResult
    func skipCurrentOccurrence(of task: TodoTask) throws -> TodoTask? {
        guard task.repeatRule != nil else {
            try deleteTask(task)
            return nil
        }
        let next = try TodoCompletionCore.skipCurrentOccurrence(of: task, in: context)
        try deleteTask(task)
        if let next {
            rescheduleRemindersIfNeeded(for: next)
        }
        return next
    }
}
