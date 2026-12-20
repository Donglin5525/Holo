//
//  CoreDataStack+ReceiptLineItems.swift
//  Holo
//
//  购物小账明细 · 程序化 CoreData 纯加表定义（一期 M2，2026-12-20）
//  设计约束：
//  - 零改动 Transaction 实体，纯加表兼容 CloudKit 与老库 .additiveTables 自动轻量迁移；
//  - 通过 transactionId 逻辑外键关联主账单，不建跨域 relationship；
//  - 非空属性全部带默认值（CloudKit 要求）。
//

import CoreData

nonisolated enum ReceiptLineItemSchemaDefaults {
    nonisolated static let zeroUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    /// 与 CoreDataStack+FinanceEntities 同口径：使用新分配实例，严禁共用 NSDecimalNumber.zero 单例
    /// （iOS 26 模拟器 CoreData 模型释放阶段会触发 malloc freeing unallocated pointer 崩溃）
    nonisolated static var zeroDecimal: NSDecimalNumber { NSDecimalNumber(value: 0) }
}

nonisolated extension CoreDataStack {

    nonisolated func createReceiptLineItemEntities() -> [NSEntityDescription] {
        [
            makeTransactionReceiptMetaEntity(),
            makeTransactionLineItemEntity()
        ]
    }

    private func makeTransactionReceiptMetaEntity() -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = "TransactionReceiptMeta"
        entity.managedObjectClassName = "TransactionReceiptMeta"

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

        let id = attr("id", .UUIDAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroUUID)
        let transactionId = attr("transactionId", .UUIDAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroUUID)
        attr("merchant", .stringAttributeType, optional: true)
        attr("listTotal", .decimalAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroDecimal)
        attr("shippingFee", .decimalAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroDecimal)
        attr("discountTotal", .decimalAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroDecimal)
        attr("paidTotal", .decimalAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroDecimal)
        attr("allocationModeRaw", .stringAttributeType, optional: false, default: "exact")
        attr("residualAmount", .decimalAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroDecimal)
        attr("warningReason", .stringAttributeType, optional: true)
        attr("createdAt", .dateAttributeType, optional: false, default: Date())
        attr("updatedAt", .dateAttributeType, optional: false, default: Date())

        entity.properties = attributes
        CoreDataStack.applyIndexes(to: entity, on: [
            "id": id,
            "transactionId": transactionId
        ])
        return entity
    }

    private func makeTransactionLineItemEntity() -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = "TransactionLineItem"
        entity.managedObjectClassName = "TransactionLineItem"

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

        let id = attr("id", .UUIDAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroUUID)
        let transactionId = attr("transactionId", .UUIDAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroUUID)
        attr("sortOrder", .integer32AttributeType, optional: false, default: 0)
        attr("rawName", .stringAttributeType, optional: false, default: "")
        let normalizedName = attr("normalizedName", .stringAttributeType, optional: false, default: "")
        attr("brand", .stringAttributeType, optional: true)
        attr("merchant", .stringAttributeType, optional: true)
        attr("specText", .stringAttributeType, optional: true)
        attr("standardAmount", .doubleAttributeType, optional: false, default: 0.0)
        attr("standardUnit", .stringAttributeType, optional: true)
        attr("quantity", .doubleAttributeType, optional: false, default: 1.0)
        attr("listAmount", .decimalAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroDecimal)
        attr("paidAmount", .decimalAttributeType, optional: false, default: ReceiptLineItemSchemaDefaults.zeroDecimal)
        attr("unitPricePerStandard", .doubleAttributeType, optional: false, default: 0.0)
        attr("unitPriceLabel", .stringAttributeType, optional: true)
        attr("categoryId", .UUIDAttributeType, optional: true)
        attr("categoryCandidate", .stringAttributeType, optional: true)
        attr("attributeTagsRaw", .stringAttributeType, optional: true)
        attr("needsReview", .booleanAttributeType, optional: false, default: false)
        attr("reviewHint", .stringAttributeType, optional: true)
        let purchasedAt = attr("purchasedAt", .dateAttributeType, optional: false, default: Date())
        attr("createdAt", .dateAttributeType, optional: false, default: Date())
        attr("updatedAt", .dateAttributeType, optional: false, default: Date())

        entity.properties = attributes
        CoreDataStack.applyIndexes(to: entity, on: [
            "id": id,
            "transactionId": transactionId,
            "normalizedName": normalizedName,
            "purchasedAt": purchasedAt
        ])
        return entity
    }
}
