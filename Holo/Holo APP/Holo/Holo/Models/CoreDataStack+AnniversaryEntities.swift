//
//  CoreDataStack+AnniversaryEntities.swift
//  Holo
//
//  纪念日相关 Core Data 实体定义
//

import CoreData

extension CoreDataStack {

    // MARK: - Anniversary Entity

    /// 创建纪念日实体
    nonisolated func createAnniversaryEntity() -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = "Anniversary"
        entity.managedObjectClassName = "Anniversary"

        var attributes: [NSAttributeDescription] = []

        let id = NSAttributeDescription()
        id.name = "id"
        id.attributeType = .UUIDAttributeType
        id.isOptional = false
        id.defaultValue = UUID()
        attributes.append(id)

        let title = NSAttributeDescription()
        title.name = "title"
        title.attributeType = .stringAttributeType
        title.isOptional = false
        title.defaultValue = ""
        attributes.append(title)

        let date = NSAttributeDescription()
        date.name = "date"
        date.attributeType = .dateAttributeType
        date.isOptional = false
        date.defaultValue = Date()
        attributes.append(date)

        let type = NSAttributeDescription()
        type.name = "type"
        type.attributeType = .stringAttributeType
        type.isOptional = false
        type.defaultValue = AnniversaryType.countdown.rawValue
        attributes.append(type)

        let icon = NSAttributeDescription()
        icon.name = "icon"
        icon.attributeType = .stringAttributeType
        icon.isOptional = false
        icon.defaultValue = AnniversaryType.countdown.defaultEmoji
        attributes.append(icon)

        let color = NSAttributeDescription()
        color.name = "color"
        color.attributeType = .stringAttributeType
        color.isOptional = false
        color.defaultValue = AnniversaryType.countdown.legacyDefaultColor
        attributes.append(color)

        let note = NSAttributeDescription()
        note.name = "note"
        note.attributeType = .stringAttributeType
        note.isOptional = true
        attributes.append(note)

        let isPinned = NSAttributeDescription()
        isPinned.name = "isPinned"
        isPinned.attributeType = .booleanAttributeType
        isPinned.isOptional = false
        isPinned.defaultValue = false
        attributes.append(isPinned)

        let isArchived = NSAttributeDescription()
        isArchived.name = "isArchived"
        isArchived.attributeType = .booleanAttributeType
        isArchived.isOptional = false
        isArchived.defaultValue = false
        attributes.append(isArchived)

        let isSoftDeleted = NSAttributeDescription()
        isSoftDeleted.name = "isSoftDeleted"
        isSoftDeleted.attributeType = .booleanAttributeType
        isSoftDeleted.isOptional = false
        isSoftDeleted.defaultValue = false
        attributes.append(isSoftDeleted)

        let sortOrder = NSAttributeDescription()
        sortOrder.name = "sortOrder"
        sortOrder.attributeType = .integer16AttributeType
        sortOrder.isOptional = false
        sortOrder.defaultValue = 0
        attributes.append(sortOrder)

        // 重复与提醒
        let repeatYearly = NSAttributeDescription()
        repeatYearly.name = "repeatYearly"
        repeatYearly.attributeType = .booleanAttributeType
        repeatYearly.isOptional = false
        repeatYearly.defaultValue = false
        attributes.append(repeatYearly)

        let isLunar = NSAttributeDescription()
        isLunar.name = "isLunar"
        isLunar.attributeType = .booleanAttributeType
        isLunar.isOptional = false
        isLunar.defaultValue = false
        attributes.append(isLunar)

        let reminderEnabled = NSAttributeDescription()
        reminderEnabled.name = "reminderEnabled"
        reminderEnabled.attributeType = .booleanAttributeType
        reminderEnabled.isOptional = false
        reminderEnabled.defaultValue = false
        attributes.append(reminderEnabled)

        let reminderDaysBefore = NSAttributeDescription()
        reminderDaysBefore.name = "reminderDaysBefore"
        reminderDaysBefore.attributeType = .integer16AttributeType
        reminderDaysBefore.isOptional = false
        reminderDaysBefore.defaultValue = 0
        attributes.append(reminderDaysBefore)

        let generateTask = NSAttributeDescription()
        generateTask.name = "generateTask"
        generateTask.attributeType = .booleanAttributeType
        generateTask.isOptional = false
        generateTask.defaultValue = false
        attributes.append(generateTask)

        let createdAt = NSAttributeDescription()
        createdAt.name = "createdAt"
        createdAt.attributeType = .dateAttributeType
        createdAt.isOptional = false
        createdAt.defaultValue = Date()
        attributes.append(createdAt)

        let updatedAt = NSAttributeDescription()
        updatedAt.name = "updatedAt"
        updatedAt.attributeType = .dateAttributeType
        updatedAt.isOptional = false
        updatedAt.defaultValue = Date()
        attributes.append(updatedAt)

        let anniversarySoftDelete = CoreDataStack.makeSoftDeleteAttributes()
        attributes.append(contentsOf: anniversarySoftDelete.attributes)

        entity.properties = attributes
        CoreDataStack.applyIndexes(to: entity, on: ["id": id, "isSoftDeleted": isSoftDeleted, "isPinned": isPinned, "deletedAt": anniversarySoftDelete.deletedAt, "deletedBatchId": anniversarySoftDelete.deletedBatchId])
        return entity
    }

    // MARK: - AnniversaryRing Entity（年轮）

    /// 纪念日年轮：每个周年一句话 + 可选照片。纯加新表；anniversaryId 为逻辑外键（不建 relationship）。
    nonisolated func createAnniversaryRingEntity() -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = "AnniversaryRing"
        entity.managedObjectClassName = "AnniversaryRing"

        func attr(_ name: String, _ type: NSAttributeType, optional: Bool = false,
                  default value: Any? = nil, external: Bool = false) -> NSAttributeDescription {
            let a = NSAttributeDescription()
            a.name = name
            a.attributeType = type
            a.isOptional = optional
            a.defaultValue = value
            a.allowsExternalBinaryDataStorage = external
            return a
        }

        let id = attr("id", .UUIDAttributeType, default: UUID())
        let anniversaryId = attr("anniversaryId", .UUIDAttributeType, default: UUID())
        let attributes = [
            id,
            anniversaryId,
            attr("cycleIndex", .integer16AttributeType, default: 0),
            attr("text", .stringAttributeType, default: ""),
            attr("photoData", .binaryDataAttributeType, optional: true, external: true),
            attr("createdAt", .dateAttributeType, default: Date()),
            attr("updatedAt", .dateAttributeType, default: Date()),
        ]
        entity.properties = attributes
        CoreDataStack.applyIndexes(to: entity, on: ["id": id, "anniversaryId": anniversaryId])
        return entity
    }
}
