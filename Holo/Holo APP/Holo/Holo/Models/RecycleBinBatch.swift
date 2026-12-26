//
//  RecycleBinBatch.swift
//  Holo
//
//  回收站「清空事件」批次实体
//
//  每次模块清空 / 清空所有数据创建一条批次记录，业务实体的 deletedBatchId 指向它。
//  回收站 UI 以批次为展示单元（按删除事件分组，而非平铺条目）。
//  随主库 CloudKit 同步——A 设备清空，B 设备回收站同样可见可恢复。
//  批次内全部条目物理清除后，批次记录自身一并删除。
//
//  本文件同时编进小组件 target：仓库层（如 HabitRepository，主 App 与小组件共用）
//  够不到 RecycleBinService，建批次与「带批次软删」的落点都在这里。
//

import Foundation
import CoreData

@objc(RecycleBinBatch)
final class RecycleBinBatch: NSManagedObject {
    /// 批次唯一标识（对应各业务实体的 deletedBatchId）
    @NSManaged var id: UUID
    /// 清空执行时刻
    @NSManaged var createdAt: Date
    /// 批次范围：module = 单模块清空；global = 清空所有数据
    @NSManaged var scope: String
    /// 涉及模块码，逗号分隔（RecycleBinModule.rawValue，见 RecycleBinService）
    @NSManaged var modules: String
    /// 展示摘要（如「清空财务数据 · 仅交易」/「清空所有数据」）
    @NSManaged var summary: String?

    var moduleList: [String] {
        modules.split(separator: ",").map(String.init)
    }
}

// MARK: - 建批次

extension RecycleBinBatch {

    /// 批次里记的模块码，与 RecycleBinModule.rawValue 一一对应。
    /// 那个枚举在服务层，仓库层（Models/）引用它会触发「数据层不得依赖业务服务」闸门，
    /// 仓库里建批次统一从这里取；对应关系由 App 测试守住。
    enum ModuleCode {
        static let habit = "habit"
        static let task = "task"
        static let anniversary = "anniversary"
        static let goal = "goal"
    }

    /// 单条删除批次（scope = single）：想法 / 任务 / 习惯 / 纪念日 / 目标的单条删除共用，
    /// 使删除物在回收站可见、可自助恢复；与模块清空共用同一套展示 / 恢复 / 30 天清理链路。
    /// - Parameter modules: 涉及模块码（RecycleBinModule.rawValue；一次删除带走多个模块时传多个，
    ///   按字典序逗号拼接）
    @discardableResult
    nonisolated static func makeSingleItem(modules: [String], summary: String,
                                           in context: NSManagedObjectContext, now: Date = Date()) -> RecycleBinBatch {
        let batch = RecycleBinBatch(context: context)
        batch.id = UUID()
        batch.createdAt = now
        batch.scope = "single"
        batch.modules = modules.sorted().joined(separator: ",")
        batch.summary = summary
        return batch
    }

    /// 带批次软删：一次删除事件 = 一条批次 + 一组打上同一批次号的对象。
    /// 传入的对象应当是本次删除的根与其随行数据（如习惯本体 + 全部打卡记录），
    /// 恢复时整批回来。只改内存不保存，由调用方与其余写入（解绑、联动处理）合成一次 save。
    @discardableResult
    nonisolated static func softDeleting(_ objects: [SoftDeletable], modules: [String], summary: String,
                                         in context: NSManagedObjectContext, now: Date = Date()) -> RecycleBinBatch {
        let batch = makeSingleItem(modules: modules, summary: summary, in: context, now: now)
        for object in objects {
            object.markDeleted(batchId: batch.id, at: now)
        }
        return batch
    }
}

// MARK: - 条目标题

extension String {
    /// 回收站条目摘要里的对象标题：去首尾空白，超过 16 字截断加省略号
    /// （与任务 / 目标单条删除摘要的既有写法一致）
    nonisolated var holoRecycleBinItemTitle: String {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 16 ? String(trimmed.prefix(16)) + "…" : trimmed
    }
}
