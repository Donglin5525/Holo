//
//  CoreDataStack+FocusEntities.swift
//  Holo
//
//  专注（番茄钟）会话实体程序化定义（2026-12-04，纯加表）。
//  方案：docs/habits/plans/2026-12-04-专注模块实施方案.md §3
//
//  设计约束（与 TaskExecution / Matter 同构）：
//  - 关联对象用逻辑外键（boundKindRaw + boundID + boundTitle 标题快照），不建 relationship
//    （CloudKit 不支持跨实体强一致；对象被删后记录仍可展示）
//  - 非空属性全部带默认值（CloudKit 要求）
//  - 未知 themeRaw 由 FocusTheme.resolve 兜底，不启动崩溃
//

import CoreData

nonisolated enum FocusSchemaDefaults {
    nonisolated static let zeroUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    /// 默认计划时长 25 分钟
    nonisolated static let plannedSeconds: Int32 = 25 * 60
}

nonisolated extension CoreDataStack {

    nonisolated func createFocusEntities() -> [NSEntityDescription] {
        [makeFocusSessionEntity()]
    }

    private func makeFocusSessionEntity() -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = "FocusSession"
        entity.managedObjectClassName = "FocusSession"

        var attributes: [NSAttributeDescription] = []
        @discardableResult
        func attr(_ name: String, _ type: NSAttributeType, optional: Bool, default value: Any? = nil) -> NSAttributeDescription {
            let a = NSAttributeDescription()
            a.name = name
            a.attributeType = type
            a.isOptional = optional
            if let value { a.defaultValue = value }
            attributes.append(a)
            return a
        }

        let id = attr("id", .UUIDAttributeType, optional: false, default: FocusSchemaDefaults.zeroUUID)
        let startedAt = attr("startedAt", .dateAttributeType, optional: false, default: Date())
        attr("endedAt", .dateAttributeType, optional: true)
        attr("plannedSeconds", .integer32AttributeType, optional: false, default: FocusSchemaDefaults.plannedSeconds)
        attr("spentSeconds", .integer32AttributeType, optional: false, default: 0)
        attr("completed", .booleanAttributeType, optional: false, default: false)
        // 关联对象：空串 = 未关联；habit / task
        attr("boundKindRaw", .stringAttributeType, optional: false, default: "")
        let boundID = attr("boundID", .UUIDAttributeType, optional: true)
        attr("boundTitle", .stringAttributeType, optional: true)
        attr("themeRaw", .stringAttributeType, optional: false, default: FocusTheme.moon.rawValue)
        attr("createdAt", .dateAttributeType, optional: false, default: Date())
        attr("updatedAt", .dateAttributeType, optional: false, default: Date())
        let soft = CoreDataStack.makeSoftDeleteAttributes()
        attributes.append(contentsOf: soft.attributes)

        entity.properties = attributes
        CoreDataStack.applyIndexes(to: entity, on: [
            "id": id,
            "startedAt": startedAt,
            "boundID": boundID,
        ])
        return entity
    }
}
