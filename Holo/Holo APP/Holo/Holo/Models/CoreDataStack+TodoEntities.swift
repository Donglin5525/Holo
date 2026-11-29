//
//  CoreDataStack+TodoEntities.swift
//  Holo
//
//  待办相关 Core Data 实体定义
//

import CoreData

extension CoreDataStack {

    // MARK: - Todo Entities

    /// 创建待办相关实体（TodoFolder, TodoList, TodoTask, TodoTag, CheckItem, RepeatRule, TaskAttachment）
    nonisolated func createTodoEntities(goalEntity: NSEntityDescription, thoughtEntity: NSEntityDescription) -> [NSEntityDescription] {
        // MARK: - TodoFolder Entity
        // 待办文件夹实体，顶层容器
        let todoFolderEntity = NSEntityDescription()
        todoFolderEntity.name = "TodoFolder"
        todoFolderEntity.managedObjectClassName = "TodoFolder"

        var todoFolderAttributes: [NSAttributeDescription] = []

        let folderId = NSAttributeDescription()
        folderId.name = "id"
        folderId.attributeType = .UUIDAttributeType
        folderId.isOptional = false
        folderId.defaultValue = UUID()
        todoFolderAttributes.append(folderId)

        let folderName = NSAttributeDescription()
        folderName.name = "name"
        folderName.attributeType = .stringAttributeType
        folderName.isOptional = false
        folderName.defaultValue = ""
        todoFolderAttributes.append(folderName)

        let folderOrder = NSAttributeDescription()
        folderOrder.name = "sortOrder"
        folderOrder.attributeType = .integer16AttributeType
        folderOrder.isOptional = false
        folderOrder.defaultValue = 0
        todoFolderAttributes.append(folderOrder)

        let folderIsExpanded = NSAttributeDescription()
        folderIsExpanded.name = "isExpanded"
        folderIsExpanded.attributeType = .booleanAttributeType
        folderIsExpanded.isOptional = false
        folderIsExpanded.defaultValue = true
        todoFolderAttributes.append(folderIsExpanded)

        let folderCreatedAt = NSAttributeDescription()
        folderCreatedAt.name = "createdAt"
        folderCreatedAt.attributeType = .dateAttributeType
        folderCreatedAt.isOptional = false
        folderCreatedAt.defaultValue = Date()
        todoFolderAttributes.append(folderCreatedAt)

        let folderUpdatedAt = NSAttributeDescription()
        folderUpdatedAt.name = "updatedAt"
        folderUpdatedAt.attributeType = .dateAttributeType
        folderUpdatedAt.isOptional = false
        folderUpdatedAt.defaultValue = Date()
        todoFolderAttributes.append(folderUpdatedAt)

        // MARK: - TodoList Entity
        // 待办清单实体，文件夹下的具体列表
        let todoListEntity = NSEntityDescription()
        todoListEntity.name = "TodoList"
        todoListEntity.managedObjectClassName = "TodoList"

        var todoListAttributes: [NSAttributeDescription] = []

        let listId = NSAttributeDescription()
        listId.name = "id"
        listId.attributeType = .UUIDAttributeType
        listId.isOptional = false
        listId.defaultValue = UUID()
        todoListAttributes.append(listId)

        let listName = NSAttributeDescription()
        listName.name = "name"
        listName.attributeType = .stringAttributeType
        listName.isOptional = false
        listName.defaultValue = ""
        todoListAttributes.append(listName)

        let listOrder = NSAttributeDescription()
        listOrder.name = "sortOrder"
        listOrder.attributeType = .integer16AttributeType
        listOrder.isOptional = false
        listOrder.defaultValue = 0
        todoListAttributes.append(listOrder)

        let listColor = NSAttributeDescription()
        listColor.name = "color"
        listColor.attributeType = .stringAttributeType
        listColor.isOptional = true
        todoListAttributes.append(listColor)

        let listIsArchived = NSAttributeDescription()
        listIsArchived.name = "archived"
        listIsArchived.attributeType = .booleanAttributeType
        listIsArchived.isOptional = false
        listIsArchived.defaultValue = false
        todoListAttributes.append(listIsArchived)

        // 一次性清单（AI 归组/事项推进自动创建）：任务全部完成后自动归档退场
        let listIsEphemeral = NSAttributeDescription()
        listIsEphemeral.name = "isEphemeral"
        listIsEphemeral.attributeType = .booleanAttributeType
        listIsEphemeral.isOptional = false
        listIsEphemeral.defaultValue = false
        todoListAttributes.append(listIsEphemeral)

        let listCreatedAt = NSAttributeDescription()
        listCreatedAt.name = "createdAt"
        listCreatedAt.attributeType = .dateAttributeType
        listCreatedAt.isOptional = false
        listCreatedAt.defaultValue = Date()
        todoListAttributes.append(listCreatedAt)

        let listUpdatedAt = NSAttributeDescription()
        listUpdatedAt.name = "updatedAt"
        listUpdatedAt.attributeType = .dateAttributeType
        listUpdatedAt.isOptional = false
        listUpdatedAt.defaultValue = Date()
        todoListAttributes.append(listUpdatedAt)

        // MARK: - TodoTask Entity
        // 待办任务实体
        let todoTaskEntity = NSEntityDescription()
        todoTaskEntity.name = "TodoTask"
        todoTaskEntity.managedObjectClassName = "TodoTask"

        var todoTaskAttributes: [NSAttributeDescription] = []

        let taskId = NSAttributeDescription()
        taskId.name = "id"
        taskId.attributeType = .UUIDAttributeType
        taskId.isOptional = false
        taskId.defaultValue = UUID()
        todoTaskAttributes.append(taskId)

        let taskTitle = NSAttributeDescription()
        taskTitle.name = "title"
        taskTitle.attributeType = .stringAttributeType
        taskTitle.isOptional = false
        taskTitle.defaultValue = ""
        todoTaskAttributes.append(taskTitle)

        let taskDescription = NSAttributeDescription()
        taskDescription.name = "desc"
        taskDescription.attributeType = .stringAttributeType
        taskDescription.isOptional = true
        todoTaskAttributes.append(taskDescription)

        let taskStatus = NSAttributeDescription()
        taskStatus.name = "status"
        taskStatus.attributeType = .stringAttributeType
        taskStatus.isOptional = false
        taskStatus.defaultValue = "todo"
        todoTaskAttributes.append(taskStatus)

        let taskPriority = NSAttributeDescription()
        taskPriority.name = "priority"
        taskPriority.attributeType = .integer16AttributeType
        taskPriority.isOptional = false
        taskPriority.defaultValue = 1
        todoTaskAttributes.append(taskPriority)

        // 轻重缓急两个独立分类维度（2026-10-06 任务重构方案 §8.1；P 档体系 2026-10-07）：
        // importanceRaw 0=暂未判断 1=P1 2=P3 3=P2；urgencyModeRaw 0=按日期 1=手动P1 2=手动P3 3=手动P2。
        // raw 1/2 沿用 10-06 重要/不重要、紧急/不紧急取值，旧数据零迁移。
        // 与旧 priority 并存互不映射；不存象限与紧急分，均随日期实时解析。
        let taskImportanceRaw = NSAttributeDescription()
        taskImportanceRaw.name = "importanceRaw"
        taskImportanceRaw.attributeType = .integer16AttributeType
        taskImportanceRaw.isOptional = false
        taskImportanceRaw.defaultValue = 0
        todoTaskAttributes.append(taskImportanceRaw)

        let taskUrgencyModeRaw = NSAttributeDescription()
        taskUrgencyModeRaw.name = "urgencyModeRaw"
        taskUrgencyModeRaw.attributeType = .integer16AttributeType
        taskUrgencyModeRaw.isOptional = false
        taskUrgencyModeRaw.defaultValue = 0
        todoTaskAttributes.append(taskUrgencyModeRaw)

        let taskDueDate = NSAttributeDescription()
        taskDueDate.name = "dueDate"
        taskDueDate.attributeType = .dateAttributeType
        taskDueDate.isOptional = true
        todoTaskAttributes.append(taskDueDate)

        let taskIsAllDay = NSAttributeDescription()
        taskIsAllDay.name = "isAllDay"
        taskIsAllDay.attributeType = .booleanAttributeType
        taskIsAllDay.isOptional = false
        taskIsAllDay.defaultValue = false
        todoTaskAttributes.append(taskIsAllDay)

        // 模糊时段（2026-11-27 任务冲突提示）：0=精确钟点/未知 1=上午 2=中午 3=下午 4=晚上。
        // 增量字段带默认值，旧数据零迁移（全部按精确钟点处理）
        let taskTimeWindowRaw = NSAttributeDescription()
        taskTimeWindowRaw.name = "timeWindowRaw"
        taskTimeWindowRaw.attributeType = .integer16AttributeType
        taskTimeWindowRaw.isOptional = false
        taskTimeWindowRaw.defaultValue = 0
        todoTaskAttributes.append(taskTimeWindowRaw)

        // 计划时间段（时间块）：成对出现、可全部为空；与 dueDate（截止）语义分离
        let taskPlannedStart = NSAttributeDescription()
        taskPlannedStart.name = "plannedStart"
        taskPlannedStart.attributeType = .dateAttributeType
        taskPlannedStart.isOptional = true
        todoTaskAttributes.append(taskPlannedStart)

        let taskPlannedEnd = NSAttributeDescription()
        taskPlannedEnd.name = "plannedEnd"
        taskPlannedEnd.attributeType = .dateAttributeType
        taskPlannedEnd.isOptional = true
        todoTaskAttributes.append(taskPlannedEnd)

        // 实际用时（分钟）：完成带时间段任务时可选确认，供计划 vs 实际对比
        let taskActualDuration = NSAttributeDescription()
        taskActualDuration.name = "actualDurationMinutes"
        taskActualDuration.attributeType = .integer32AttributeType
        taskActualDuration.isOptional = true
        todoTaskAttributes.append(taskActualDuration)

        let taskIsCompleted = NSAttributeDescription()
        taskIsCompleted.name = "completed"
        taskIsCompleted.attributeType = .booleanAttributeType
        taskIsCompleted.isOptional = false
        taskIsCompleted.defaultValue = false
        todoTaskAttributes.append(taskIsCompleted)

        let taskCompletedAt = NSAttributeDescription()
        taskCompletedAt.name = "completedAt"
        taskCompletedAt.attributeType = .dateAttributeType
        taskCompletedAt.isOptional = true
        todoTaskAttributes.append(taskCompletedAt)

        let taskIsArchived = NSAttributeDescription()
        taskIsArchived.name = "archived"
        taskIsArchived.attributeType = .booleanAttributeType
        taskIsArchived.isOptional = false
        taskIsArchived.defaultValue = false
        todoTaskAttributes.append(taskIsArchived)

        let taskDeletedFlag = NSAttributeDescription()
        taskDeletedFlag.name = "deletedFlag"
        taskDeletedFlag.attributeType = .booleanAttributeType
        taskDeletedFlag.isOptional = false
        taskDeletedFlag.defaultValue = false
        todoTaskAttributes.append(taskDeletedFlag)

        // AI 确认流程来源标记（对账用，与 Transaction.aiSourceMessageId 同构）
        let taskAISourceMessageId = NSAttributeDescription()
        taskAISourceMessageId.name = "aiSourceMessageId"
        taskAISourceMessageId.attributeType = .stringAttributeType
        taskAISourceMessageId.isOptional = true
        todoTaskAttributes.append(taskAISourceMessageId)

        let taskAISourceItemId = NSAttributeDescription()
        taskAISourceItemId.name = "aiSourceItemId"
        taskAISourceItemId.attributeType = .stringAttributeType
        taskAISourceItemId.isOptional = true
        todoTaskAttributes.append(taskAISourceItemId)

        let taskDeletedAt = NSAttributeDescription()
        taskDeletedAt.name = "deletedAt"
        taskDeletedAt.attributeType = .dateAttributeType
        taskDeletedAt.isOptional = true
        todoTaskAttributes.append(taskDeletedAt)

        let taskCreatedAt = NSAttributeDescription()
        taskCreatedAt.name = "createdAt"
        taskCreatedAt.attributeType = .dateAttributeType
        taskCreatedAt.isOptional = false
        taskCreatedAt.defaultValue = Date()
        todoTaskAttributes.append(taskCreatedAt)

        let taskUpdatedAt = NSAttributeDescription()
        taskUpdatedAt.name = "updatedAt"
        taskUpdatedAt.attributeType = .dateAttributeType
        taskUpdatedAt.isOptional = false
        taskUpdatedAt.defaultValue = Date()
        todoTaskAttributes.append(taskUpdatedAt)

        // 提醒相关属性
        let taskReminders = NSAttributeDescription()
        taskReminders.name = "reminders"
        taskReminders.attributeType = .transformableAttributeType
        taskReminders.isOptional = true
        taskReminders.valueTransformerName = "NSSecureUnarchiveFromData"
        todoTaskAttributes.append(taskReminders)

        let taskHasDailyReminder = NSAttributeDescription()
        taskHasDailyReminder.name = "hasDailyReminder"
        taskHasDailyReminder.attributeType = .booleanAttributeType
        taskHasDailyReminder.isOptional = false
        taskHasDailyReminder.defaultValue = false
        todoTaskAttributes.append(taskHasDailyReminder)

        let taskSmartReminderEnabled = NSAttributeDescription()
        taskSmartReminderEnabled.name = "smartReminderEnabled"
        taskSmartReminderEnabled.attributeType = .booleanAttributeType
        taskSmartReminderEnabled.isOptional = false
        taskSmartReminderEnabled.defaultValue = false
        todoTaskAttributes.append(taskSmartReminderEnabled)

        let taskSmartReminderSchedule = NSAttributeDescription()
        taskSmartReminderSchedule.name = "smartReminderSchedule"
        taskSmartReminderSchedule.attributeType = .transformableAttributeType
        taskSmartReminderSchedule.isOptional = true
        taskSmartReminderSchedule.valueTransformerName = "NSSecureUnarchiveFromData"
        todoTaskAttributes.append(taskSmartReminderSchedule)

        // 看板相关属性
        let taskIsDailyRitual = NSAttributeDescription()
        taskIsDailyRitual.name = "isDailyRitual"
        taskIsDailyRitual.attributeType = .booleanAttributeType
        taskIsDailyRitual.isOptional = false
        taskIsDailyRitual.defaultValue = false
        todoTaskAttributes.append(taskIsDailyRitual)

        // 延期计数（任务被延期到之后日期的累计次数，卡片上以「已延期 N 次」透出）
        let taskPostponedCount = NSAttributeDescription()
        taskPostponedCount.name = "postponedCount"
        taskPostponedCount.attributeType = .integer16AttributeType
        taskPostponedCount.isOptional = false
        taskPostponedCount.defaultValue = 0
        todoTaskAttributes.append(taskPostponedCount)

        // 纪念日来源（纪念日自动生成任务时标记来源 ID，nil=普通任务）
        let taskSourceAnniversaryId = NSAttributeDescription()
        taskSourceAnniversaryId.name = "sourceAnniversaryId"
        taskSourceAnniversaryId.attributeType = .UUIDAttributeType
        taskSourceAnniversaryId.isOptional = true
        todoTaskAttributes.append(taskSourceAnniversaryId)

        // 想法转任务的来源文字快照（选中文字转化时记录，供正文 ✅ 标记反向定位；nil=非选中转化）
        let taskSourceTextSnippet = NSAttributeDescription()
        taskSourceTextSnippet.name = "sourceTextSnippet"
        taskSourceTextSnippet.attributeType = .stringAttributeType
        taskSourceTextSnippet.isOptional = true
        todoTaskAttributes.append(taskSourceTextSnippet)

        // 分步推进兼容字段（2026-09-25 实施规格 §7.2-A）：
        // executionSchemaVersion=1 表示该任务完成策略由执行模型接管（清单全勾不再自动完成根）。
        // 数据语义由此字段固定，不随灰度 flag 改变（规格 §9.4）。
        let taskExecutionSchemaVersion = NSAttributeDescription()
        taskExecutionSchemaVersion.name = "executionSchemaVersion"
        taskExecutionSchemaVersion.attributeType = .integer16AttributeType
        taskExecutionSchemaVersion.isOptional = false
        taskExecutionSchemaVersion.defaultValue = 0
        todoTaskAttributes.append(taskExecutionSchemaVersion)

        // 本地快速定位当前有效版本的提示指针；完整版本选择仍需验证版本链（规格 §7.2-A）
        let taskActiveExecutionRevisionID = NSAttributeDescription()
        taskActiveExecutionRevisionID.name = "activeExecutionRevisionID"
        taskActiveExecutionRevisionID.attributeType = .UUIDAttributeType
        taskActiveExecutionRevisionID.isOptional = true
        todoTaskAttributes.append(taskActiveExecutionRevisionID)

        // MARK: - TodoTag Entity
        // 待办标签实体
        let todoTagEntity = NSEntityDescription()
        todoTagEntity.name = "TodoTag"
        todoTagEntity.managedObjectClassName = "TodoTag"

        var todoTagAttributes: [NSAttributeDescription] = []

        let tagId = NSAttributeDescription()
        tagId.name = "id"
        tagId.attributeType = .UUIDAttributeType
        tagId.isOptional = false
        tagId.defaultValue = UUID()
        todoTagAttributes.append(tagId)

        let tagName = NSAttributeDescription()
        tagName.name = "name"
        tagName.attributeType = .stringAttributeType
        tagName.isOptional = false
        tagName.defaultValue = ""
        todoTagAttributes.append(tagName)

        let tagColor = NSAttributeDescription()
        tagColor.name = "color"
        tagColor.attributeType = .stringAttributeType
        tagColor.isOptional = false
        tagColor.defaultValue = "#64748B"
        todoTagAttributes.append(tagColor)

        let tagDeletedFlag = NSAttributeDescription()
        tagDeletedFlag.name = "deletedFlag"
        tagDeletedFlag.attributeType = .booleanAttributeType
        tagDeletedFlag.isOptional = false
        tagDeletedFlag.defaultValue = false
        todoTagAttributes.append(tagDeletedFlag)

        let tagCreatedAt = NSAttributeDescription()
        tagCreatedAt.name = "createdAt"
        tagCreatedAt.attributeType = .dateAttributeType
        tagCreatedAt.isOptional = false
        tagCreatedAt.defaultValue = Date()
        todoTagAttributes.append(tagCreatedAt)

        // MARK: - CheckItem Entity
        // 子任务实体（任务子步骤）
        let checkItemEntity = NSEntityDescription()
        checkItemEntity.name = "CheckItem"
        checkItemEntity.managedObjectClassName = "CheckItem"

        var checkItemAttributes: [NSAttributeDescription] = []

        let checkItemId = NSAttributeDescription()
        checkItemId.name = "id"
        checkItemId.attributeType = .UUIDAttributeType
        checkItemId.isOptional = false
        checkItemId.defaultValue = UUID()
        checkItemAttributes.append(checkItemId)

        let checkItemTitle = NSAttributeDescription()
        checkItemTitle.name = "title"
        checkItemTitle.attributeType = .stringAttributeType
        checkItemTitle.isOptional = false
        checkItemTitle.defaultValue = ""
        checkItemAttributes.append(checkItemTitle)

        let checkItemIsChecked = NSAttributeDescription()
        checkItemIsChecked.name = "isChecked"
        checkItemIsChecked.attributeType = .booleanAttributeType
        checkItemIsChecked.isOptional = false
        checkItemIsChecked.defaultValue = false
        checkItemAttributes.append(checkItemIsChecked)

        let checkItemOrder = NSAttributeDescription()
        checkItemOrder.name = "order"
        checkItemOrder.attributeType = .integer16AttributeType
        checkItemOrder.isOptional = false
        checkItemOrder.defaultValue = 0
        checkItemAttributes.append(checkItemOrder)

        let checkItemCreatedAt = NSAttributeDescription()
        checkItemCreatedAt.name = "createdAt"
        checkItemCreatedAt.attributeType = .dateAttributeType
        checkItemCreatedAt.isOptional = false
        checkItemCreatedAt.defaultValue = Date()
        checkItemAttributes.append(checkItemCreatedAt)

        // 等待态（2026-10-11 拆开瘦身：等待挂到子任务行上）
        // CloudKit 增量演进：非可选字段带默认值，可选项可不带
        let checkItemIsWaiting = NSAttributeDescription()
        checkItemIsWaiting.name = "isWaiting"
        checkItemIsWaiting.attributeType = .booleanAttributeType
        checkItemIsWaiting.isOptional = false
        checkItemIsWaiting.defaultValue = false
        checkItemAttributes.append(checkItemIsWaiting)

        let checkItemWaitNote = NSAttributeDescription()
        checkItemWaitNote.name = "waitNote"
        checkItemWaitNote.attributeType = .stringAttributeType
        checkItemWaitNote.isOptional = true
        checkItemAttributes.append(checkItemWaitNote)

        let checkItemReviewRemindAt = NSAttributeDescription()
        checkItemReviewRemindAt.name = "reviewRemindAt"
        checkItemReviewRemindAt.attributeType = .dateAttributeType
        checkItemReviewRemindAt.isOptional = true
        checkItemAttributes.append(checkItemReviewRemindAt)

        // AI 拆解时顺带生成的等待候选词（本地缓存，先等等弹层零调用直读）
        let checkItemWaitHintsJSON = NSAttributeDescription()
        checkItemWaitHintsJSON.name = "waitHintsJSON"
        checkItemWaitHintsJSON.attributeType = .stringAttributeType
        checkItemWaitHintsJSON.isOptional = true
        checkItemAttributes.append(checkItemWaitHintsJSON)

        // MARK: - RepeatRule Entity
        // 重复规则实体
        let repeatRuleEntity = NSEntityDescription()
        repeatRuleEntity.name = "RepeatRule"
        repeatRuleEntity.managedObjectClassName = "RepeatRule"

        var repeatRuleAttributes: [NSAttributeDescription] = []

        let ruleId = NSAttributeDescription()
        ruleId.name = "id"
        ruleId.attributeType = .UUIDAttributeType
        ruleId.isOptional = false
        ruleId.defaultValue = UUID()
        repeatRuleAttributes.append(ruleId)

        let ruleType = NSAttributeDescription()
        ruleType.name = "type"
        ruleType.attributeType = .stringAttributeType
        ruleType.isOptional = false
        ruleType.defaultValue = "daily"
        repeatRuleAttributes.append(ruleType)

        let ruleWeekdays = NSAttributeDescription()
        ruleWeekdays.name = "weekdays"
        ruleWeekdays.attributeType = .stringAttributeType
        ruleWeekdays.isOptional = true
        repeatRuleAttributes.append(ruleWeekdays)

        let ruleMonthDay = NSAttributeDescription()
        ruleMonthDay.name = "monthDay"
        ruleMonthDay.attributeType = .integer16AttributeType
        ruleMonthDay.isOptional = true
        repeatRuleAttributes.append(ruleMonthDay)

        let ruleMonthWeekOrdinal = NSAttributeDescription()
        ruleMonthWeekOrdinal.name = "monthWeekOrdinal"
        ruleMonthWeekOrdinal.attributeType = .integer16AttributeType
        ruleMonthWeekOrdinal.isOptional = true
        repeatRuleAttributes.append(ruleMonthWeekOrdinal)

        let ruleMonthWeekday = NSAttributeDescription()
        ruleMonthWeekday.name = "monthWeekday"
        ruleMonthWeekday.attributeType = .stringAttributeType
        ruleMonthWeekday.isOptional = true
        repeatRuleAttributes.append(ruleMonthWeekday)

        let ruleUntilCount = NSAttributeDescription()
        ruleUntilCount.name = "untilCount"
        ruleUntilCount.attributeType = .integer16AttributeType
        ruleUntilCount.isOptional = true
        repeatRuleAttributes.append(ruleUntilCount)

        let ruleUntilDate = NSAttributeDescription()
        ruleUntilDate.name = "untilDate"
        ruleUntilDate.attributeType = .dateAttributeType
        ruleUntilDate.isOptional = true
        repeatRuleAttributes.append(ruleUntilDate)

        let ruleSkipHolidays = NSAttributeDescription()
        ruleSkipHolidays.name = "skipHolidays"
        ruleSkipHolidays.attributeType = .booleanAttributeType
        ruleSkipHolidays.isOptional = false
        ruleSkipHolidays.defaultValue = false
        repeatRuleAttributes.append(ruleSkipHolidays)

        let ruleSkipWeekends = NSAttributeDescription()
        ruleSkipWeekends.name = "skipWeekends"
        ruleSkipWeekends.attributeType = .booleanAttributeType
        ruleSkipWeekends.isOptional = false
        ruleSkipWeekends.defaultValue = false
        repeatRuleAttributes.append(ruleSkipWeekends)

        let ruleInterval = NSAttributeDescription()
        ruleInterval.name = "interval"
        ruleInterval.attributeType = .integer16AttributeType
        ruleInterval.isOptional = false
        ruleInterval.defaultValue = 1
        repeatRuleAttributes.append(ruleInterval)

        let ruleCreatedAt = NSAttributeDescription()
        ruleCreatedAt.name = "createdAt"
        ruleCreatedAt.attributeType = .dateAttributeType
        ruleCreatedAt.isOptional = false
        ruleCreatedAt.defaultValue = Date()
        repeatRuleAttributes.append(ruleCreatedAt)

        // MARK: - TaskAttachment Entity
        // 任务附件实体（图片文件引用）
        let taskAttachmentEntity = NSEntityDescription()
        taskAttachmentEntity.name = "TaskAttachment"
        taskAttachmentEntity.managedObjectClassName = "TaskAttachment"

        var taskAttachmentAttributes: [NSAttributeDescription] = []

        let attachmentId = NSAttributeDescription()
        attachmentId.name = "id"
        attachmentId.attributeType = .UUIDAttributeType
        attachmentId.isOptional = false
        attachmentId.defaultValue = UUID()
        taskAttachmentAttributes.append(attachmentId)

        let attachmentFileName = NSAttributeDescription()
        attachmentFileName.name = "fileName"
        attachmentFileName.attributeType = .stringAttributeType
        attachmentFileName.isOptional = false
        attachmentFileName.defaultValue = ""
        taskAttachmentAttributes.append(attachmentFileName)

        let attachmentThumbnailFileName = NSAttributeDescription()
        attachmentThumbnailFileName.name = "thumbnailFileName"
        attachmentThumbnailFileName.attributeType = .stringAttributeType
        attachmentThumbnailFileName.isOptional = false
        attachmentThumbnailFileName.defaultValue = ""
        taskAttachmentAttributes.append(attachmentThumbnailFileName)

        let attachmentSortOrder = NSAttributeDescription()
        attachmentSortOrder.name = "sortOrder"
        attachmentSortOrder.attributeType = .integer16AttributeType
        attachmentSortOrder.isOptional = false
        attachmentSortOrder.defaultValue = 0
        taskAttachmentAttributes.append(attachmentSortOrder)

        let attachmentSourceType = NSAttributeDescription()
        attachmentSourceType.name = "sourceType"
        attachmentSourceType.attributeType = .stringAttributeType
        attachmentSourceType.isOptional = false
        attachmentSourceType.defaultValue = "photoLibrary"
        taskAttachmentAttributes.append(attachmentSourceType)

        // 原图二进制数据（iCloud 同步用）
        let attachmentImageData = NSAttributeDescription()
        attachmentImageData.name = "imageData"
        attachmentImageData.attributeType = .binaryDataAttributeType
        attachmentImageData.isOptional = true
        taskAttachmentAttributes.append(attachmentImageData)

        // 缩略图二进制数据
        let attachmentThumbnailData = NSAttributeDescription()
        attachmentThumbnailData.name = "thumbnailData"
        attachmentThumbnailData.attributeType = .binaryDataAttributeType
        attachmentThumbnailData.isOptional = true
        taskAttachmentAttributes.append(attachmentThumbnailData)

        let attachmentCreatedAt = NSAttributeDescription()
        attachmentCreatedAt.name = "createdAt"
        attachmentCreatedAt.attributeType = .dateAttributeType
        attachmentCreatedAt.isOptional = false
        attachmentCreatedAt.defaultValue = Date()
        taskAttachmentAttributes.append(attachmentCreatedAt)

        // MARK: - Todo Entity Relationships

        // TodoFolder ↔ TodoList 关系
        let folderListsRelation = NSRelationshipDescription()
        folderListsRelation.name = "lists"
        folderListsRelation.destinationEntity = todoListEntity
        folderListsRelation.minCount = 0
        folderListsRelation.maxCount = 0
        folderListsRelation.deleteRule = .cascadeDeleteRule
        folderListsRelation.isOptional = true

        let listFolderRelation = NSRelationshipDescription()
        listFolderRelation.name = "folder"
        listFolderRelation.destinationEntity = todoFolderEntity
        listFolderRelation.minCount = 0
        listFolderRelation.maxCount = 1
        listFolderRelation.deleteRule = .nullifyDeleteRule
        listFolderRelation.isOptional = true

        folderListsRelation.inverseRelationship = listFolderRelation
        listFolderRelation.inverseRelationship = folderListsRelation

        // TodoList ↔ TodoTask 关系
        let listTasksRelation = NSRelationshipDescription()
        listTasksRelation.name = "tasks"
        listTasksRelation.destinationEntity = todoTaskEntity
        listTasksRelation.minCount = 0
        listTasksRelation.maxCount = 0
        listTasksRelation.deleteRule = .cascadeDeleteRule
        listTasksRelation.isOptional = true

        let taskListRelation = NSRelationshipDescription()
        taskListRelation.name = "list"
        taskListRelation.destinationEntity = todoListEntity
        taskListRelation.minCount = 0
        taskListRelation.maxCount = 1
        taskListRelation.deleteRule = .nullifyDeleteRule
        taskListRelation.isOptional = true

        listTasksRelation.inverseRelationship = taskListRelation
        taskListRelation.inverseRelationship = listTasksRelation

        // TodoTask ↔ TodoTag 关系（多对多）
        let taskTagsRelation = NSRelationshipDescription()
        taskTagsRelation.name = "tags"
        taskTagsRelation.destinationEntity = todoTagEntity
        taskTagsRelation.minCount = 0
        taskTagsRelation.maxCount = 0
        taskTagsRelation.deleteRule = .nullifyDeleteRule
        taskTagsRelation.isOptional = true

        let tagTasksRelation = NSRelationshipDescription()
        tagTasksRelation.name = "tasks"
        tagTasksRelation.destinationEntity = todoTaskEntity
        tagTasksRelation.minCount = 0
        tagTasksRelation.maxCount = 0
        tagTasksRelation.deleteRule = .nullifyDeleteRule
        tagTasksRelation.isOptional = true

        taskTagsRelation.inverseRelationship = tagTasksRelation
        tagTasksRelation.inverseRelationship = taskTagsRelation

        // TodoTask ↔ CheckItem 关系（一对多）
        let taskCheckItemsRelation = NSRelationshipDescription()
        taskCheckItemsRelation.name = "checkItems"
        taskCheckItemsRelation.destinationEntity = checkItemEntity
        taskCheckItemsRelation.minCount = 0
        taskCheckItemsRelation.maxCount = 0
        taskCheckItemsRelation.deleteRule = .cascadeDeleteRule
        taskCheckItemsRelation.isOptional = true

        let checkItemTaskRelation = NSRelationshipDescription()
        checkItemTaskRelation.name = "task"
        checkItemTaskRelation.destinationEntity = todoTaskEntity
        checkItemTaskRelation.minCount = 0
        checkItemTaskRelation.maxCount = 1
        checkItemTaskRelation.deleteRule = .nullifyDeleteRule
        checkItemTaskRelation.isOptional = true

        taskCheckItemsRelation.inverseRelationship = checkItemTaskRelation
        checkItemTaskRelation.inverseRelationship = taskCheckItemsRelation

        // TodoTask ↔ RepeatRule 关系（一对一）
        let taskRepeatRuleRelation = NSRelationshipDescription()
        taskRepeatRuleRelation.name = "repeatRule"
        taskRepeatRuleRelation.destinationEntity = repeatRuleEntity
        taskRepeatRuleRelation.minCount = 0
        taskRepeatRuleRelation.maxCount = 1
        taskRepeatRuleRelation.deleteRule = .cascadeDeleteRule
        taskRepeatRuleRelation.isOptional = true

        let ruleTaskRelation = NSRelationshipDescription()
        ruleTaskRelation.name = "task"
        ruleTaskRelation.destinationEntity = todoTaskEntity
        ruleTaskRelation.minCount = 0
        ruleTaskRelation.maxCount = 1
        ruleTaskRelation.deleteRule = .nullifyDeleteRule
        ruleTaskRelation.isOptional = true

        taskRepeatRuleRelation.inverseRelationship = ruleTaskRelation
        ruleTaskRelation.inverseRelationship = taskRepeatRuleRelation

        // TodoTask ↔ TaskAttachment 关系（一对多）
        let taskAttachmentsRelation = NSRelationshipDescription()
        taskAttachmentsRelation.name = "attachments"
        taskAttachmentsRelation.destinationEntity = taskAttachmentEntity
        taskAttachmentsRelation.minCount = 0
        taskAttachmentsRelation.maxCount = 0
        taskAttachmentsRelation.deleteRule = .cascadeDeleteRule
        taskAttachmentsRelation.isOptional = true

        let attachmentTaskRelation = NSRelationshipDescription()
        attachmentTaskRelation.name = "task"
        attachmentTaskRelation.destinationEntity = todoTaskEntity
        attachmentTaskRelation.minCount = 0
        attachmentTaskRelation.maxCount = 1
        attachmentTaskRelation.deleteRule = .nullifyDeleteRule
        attachmentTaskRelation.isOptional = true

        taskAttachmentsRelation.inverseRelationship = attachmentTaskRelation
        attachmentTaskRelation.inverseRelationship = taskAttachmentsRelation

        // Goal ↔ TodoTask 关系
        let goalTasksRelation = NSRelationshipDescription()
        goalTasksRelation.name = "tasks"
        goalTasksRelation.destinationEntity = todoTaskEntity
        goalTasksRelation.minCount = 0
        goalTasksRelation.maxCount = 0
        goalTasksRelation.deleteRule = .nullifyDeleteRule
        goalTasksRelation.isOptional = true

        let taskGoalRelation = NSRelationshipDescription()
        taskGoalRelation.name = "goal"
        taskGoalRelation.destinationEntity = goalEntity
        taskGoalRelation.minCount = 0
        taskGoalRelation.maxCount = 1
        taskGoalRelation.deleteRule = .nullifyDeleteRule
        taskGoalRelation.isOptional = true

        goalTasksRelation.inverseRelationship = taskGoalRelation
        taskGoalRelation.inverseRelationship = goalTasksRelation

        goalEntity.properties.append(goalTasksRelation)

        // Thought ↔ TodoTask 关系（想法转任务后的来源关联）
        let thoughtTasksRelation = NSRelationshipDescription()
        thoughtTasksRelation.name = "createdTasks"
        thoughtTasksRelation.destinationEntity = todoTaskEntity
        thoughtTasksRelation.minCount = 0
        thoughtTasksRelation.maxCount = 0
        thoughtTasksRelation.deleteRule = .nullifyDeleteRule
        thoughtTasksRelation.isOptional = true

        let taskSourceThoughtRelation = NSRelationshipDescription()
        taskSourceThoughtRelation.name = "sourceThought"
        taskSourceThoughtRelation.destinationEntity = thoughtEntity
        taskSourceThoughtRelation.minCount = 0
        taskSourceThoughtRelation.maxCount = 1
        taskSourceThoughtRelation.deleteRule = .nullifyDeleteRule
        taskSourceThoughtRelation.isOptional = true

        thoughtTasksRelation.inverseRelationship = taskSourceThoughtRelation
        taskSourceThoughtRelation.inverseRelationship = thoughtTasksRelation

        thoughtEntity.properties.append(thoughtTasksRelation)
        // 清空批次 ID（deletedAt 软删标记见上方；批次删除进回收站，见 SoftDeletable.swift）
        let taskDeletedBatchId = NSAttributeDescription()
        taskDeletedBatchId.name = "deletedBatchId"
        taskDeletedBatchId.attributeType = .UUIDAttributeType
        taskDeletedBatchId.isOptional = true
        todoTaskAttributes.append(taskDeletedBatchId)

        todoTaskEntity.properties = todoTaskAttributes + [taskListRelation, taskTagsRelation, taskCheckItemsRelation, taskAttachmentsRelation, taskRepeatRuleRelation, taskGoalRelation, taskSourceThoughtRelation]
        CoreDataStack.applyIndexes(to: todoTaskEntity, on: ["id": taskId, "status": taskStatus, "priority": taskPriority, "dueDate": taskDueDate, "completed": taskIsCompleted, "archived": taskIsArchived, "deletedFlag": taskDeletedFlag, "sourceAnniversaryId": taskSourceAnniversaryId, "deletedAt": taskDeletedAt, "deletedBatchId": taskDeletedBatchId])

        let folderSoftDelete = CoreDataStack.makeSoftDeleteAttributes()
        todoFolderAttributes.append(contentsOf: folderSoftDelete.attributes)

        todoFolderEntity.properties = todoFolderAttributes + [folderListsRelation]
        CoreDataStack.applyIndexes(to: todoFolderEntity, on: ["id": folderId, "deletedAt": folderSoftDelete.deletedAt, "deletedBatchId": folderSoftDelete.deletedBatchId])
        let listSoftDelete = CoreDataStack.makeSoftDeleteAttributes()
        todoListAttributes.append(contentsOf: listSoftDelete.attributes)
        todoListEntity.properties = todoListAttributes + [listFolderRelation, listTasksRelation]
        CoreDataStack.applyIndexes(to: todoListEntity, on: ["id": listId, "deletedAt": listSoftDelete.deletedAt, "deletedBatchId": listSoftDelete.deletedBatchId])
        let tagSoftDelete = CoreDataStack.makeSoftDeleteAttributes()
        todoTagAttributes.append(contentsOf: tagSoftDelete.attributes)
        todoTagEntity.properties = todoTagAttributes + [tagTasksRelation]
        CoreDataStack.applyIndexes(to: todoTagEntity, on: ["id": tagId, "deletedFlag": tagDeletedFlag, "deletedAt": tagSoftDelete.deletedAt, "deletedBatchId": tagSoftDelete.deletedBatchId])
        checkItemEntity.properties = checkItemAttributes + [checkItemTaskRelation]
        CoreDataStack.applyIndexes(to: checkItemEntity, on: ["id": checkItemId])
        repeatRuleEntity.properties = repeatRuleAttributes + [ruleTaskRelation]
        CoreDataStack.applyIndexes(to: repeatRuleEntity, on: ["id": ruleId])
        taskAttachmentEntity.properties = taskAttachmentAttributes + [attachmentTaskRelation]
        CoreDataStack.applyIndexes(to: taskAttachmentEntity, on: ["id": attachmentId])

        return [todoFolderEntity, todoListEntity, todoTaskEntity, todoTagEntity, checkItemEntity, repeatRuleEntity, taskAttachmentEntity]
    }

}
