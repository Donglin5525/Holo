//
//  GoalNextStepPrompt.swift
//  Holo
//
//  「目标快停下了」提示（首批 S3）：刚完成的任务是这个目标手上最后一件事时，
//  在完成撤回条里多一句「「交付作品集」还没有下一步 · 去安排」。平时完成关联任务不多一个字。
//  判定：目标进行中；除这条外没有未完成任务；没有在用的习惯；本条不是重复任务（完成会自动生成下一次）。
//

import CoreData
import Foundation

struct GoalNextStepPromptInfo: Equatable {
    let goalID: UUID
    let goalTitle: String
}

@MainActor
enum GoalNextStepPrompt {

    static func prompt(completingTaskID taskID: UUID, repository: TodoRepository? = nil) -> GoalNextStepPromptInfo? {
        let repository = repository ?? .shared
        guard let task = repository.findTask(by: taskID), !task.isInvalidated,
              let goal = task.goal, !goal.isInvalidated else { return nil }
        let otherOpenTasks = goal.sortedTasks.filter { $0.id != taskID && !$0.completed }.count
        guard shouldPrompt(goalIsActive: goal.goalStatus == .active && goal.deletedAt == nil,
                           isRepeatingTask: task.repeatRule != nil,
                           otherOpenTasks: otherOpenTasks,
                           activeHabits: goal.sortedHabits.count) else { return nil }
        return GoalNextStepPromptInfo(goalID: goal.id, goalTitle: goal.title)
    }

    /// 纯判定（可单测）
    static func shouldPrompt(goalIsActive: Bool, isRepeatingTask: Bool, otherOpenTasks: Int, activeHabits: Int) -> Bool {
        goalIsActive && !isRepeatingTask && otherOpenTasks == 0 && activeHabits == 0
    }
}
