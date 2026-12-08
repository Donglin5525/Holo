//
//  SoftDeletable.swift
//  Holo
//
//  统一软删除协议（数据清理与回收站功能）
//
//  全库统一约定：
//  - deletedAt == nil        → 正常数据
//  - deletedAt != nil        → 已删除（值为删除时刻）
//  - deletedBatchId != nil   → 清空批次删除（回收站展示、30 天内可恢复）
//  - deletedBatchId == nil   → 单条软删（回收站不展示、30 天后物理清理）
//
//  实体子类的属性声明集中在本文件（@NSManaged 允许在 NSManagedObject 子类的
//  extension 中声明），避免分散改动约 25 个子类文件。
//  对应模型字段定义见各 CoreDataStack+*Entities.swift 工厂中的
//  CoreDataStack.makeSoftDeleteAttributes()。
//

import Foundation
import CoreData

// MARK: - Finance

nonisolated extension Transaction: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension Account: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension Category: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension Budget: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

// MARK: - Thoughts

nonisolated extension Thought: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension ThoughtTag: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension Topic: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

// MARK: - Todo
// TodoTask.deletedAt 已在 TodoTask+CoreDataClass.swift 声明，这里仅补批次字段





// MARK: - Habits



// MARK: - Anniversary
// Anniversary 旧字段 isSoftDeleted 保留兼容，读写统一迁移到 deletedAt

nonisolated extension Anniversary: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

// MARK: - Goals

nonisolated extension Goal: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension GoalMetricLog: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

// MARK: - Chat

nonisolated extension ChatMessage: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

// MARK: - Memory Insights

// MARK: - Holo Memory（六实体；主库与敏感库共用同一模型）

nonisolated extension HoloMemoryRecordMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension HoloMemoryEvidenceMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension HoloMemoryAnchorAliasMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension HoloMemoryObservationRunMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension HoloMemoryTombstoneMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

// 通用知识修订（内容本体，2026-10-27 v2.2）：参与回收站/全清。
nonisolated extension HoloMemoryKnowledgeRevisionMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

// 注：HoloMemoryControlStateMO 为全局运行状态单例（非用户数据），不参与软删除。
// 注：HoloMemoryKnowledgeOperationMO 与 HoloMemoryControlEventMO 同口径——控制事实
//（不准确/停用/遗忘/来源失效等限制操作）是「必要阻断」的载体，清空数据后保留
//（不参与软删除/回收站），防止被拒内容随清理复活；内容型载荷（纠正正文/证据快照）
// 的清理由知识层的清理链路在操作行内收敛（HoloKnowledgeLifecycleService）。

// MARK: - LifePlan

nonisolated extension LifePlanMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension PlanPriorityMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension PlanActionMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension PlanSignalMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension PlanFeedbackMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

nonisolated extension PlanRunMO: SoftDeletable {
    @NSManaged var deletedAt: Date?
    @NSManaged var deletedBatchId: UUID?
}

// 「今天减负」当日计划版本：属性已在实体类声明，此处仅接入统一软删除协议
// （回收站清空/恢复/物理清理覆盖；辅助实体不计入用户可见数量）
nonisolated extension HoloTodayPlanRevision: SoftDeletable {
}
