//
//  TransactionLineItem.swift
//  Holo
//
//  购物小账明细 · CoreData 实体类、纯值快照与本地规格单位价计算器（一期 M2，2026-12-20）
//

import Foundation
import CoreData

// MARK: - CoreData 托管对象

@objc(TransactionReceiptMeta)
public final class TransactionReceiptMeta: NSManagedObject {
    @NSManaged public var id: UUID
    @NSManaged public var transactionId: UUID
    @NSManaged public var merchant: String?
    @NSManaged public var listTotal: NSDecimalNumber
    @NSManaged public var shippingFee: NSDecimalNumber
    @NSManaged public var discountTotal: NSDecimalNumber
    @NSManaged public var paidTotal: NSDecimalNumber
    @NSManaged public var allocationModeRaw: String
    @NSManaged public var residualAmount: NSDecimalNumber
    @NSManaged public var warningReason: String?
    @NSManaged public var createdAt: Date
    @NSManaged public var updatedAt: Date

    @nonobjc nonisolated public class func fetchRequest() -> NSFetchRequest<TransactionReceiptMeta> {
        NSFetchRequest<TransactionReceiptMeta>(entityName: "TransactionReceiptMeta")
    }
}

@objc(TransactionLineItem)
public final class TransactionLineItem: NSManagedObject {
    @NSManaged public var id: UUID
    @NSManaged public var transactionId: UUID
    @NSManaged public var sortOrder: Int32
    @NSManaged public var rawName: String
    @NSManaged public var normalizedName: String
    @NSManaged public var brand: String?
    @NSManaged public var merchant: String?
    @NSManaged public var specText: String?
    @NSManaged public var standardAmount: Double
    @NSManaged public var standardUnit: String?
    @NSManaged public var quantity: Double
    @NSManaged public var listAmount: NSDecimalNumber
    @NSManaged public var paidAmount: NSDecimalNumber
    @NSManaged public var unitPricePerStandard: Double
    @NSManaged public var unitPriceLabel: String?
    @NSManaged public var categoryId: UUID?
    @NSManaged public var categoryCandidate: String?
    @NSManaged public var attributeTagsRaw: String?
    @NSManaged public var needsReview: Bool
    @NSManaged public var reviewHint: String?
    @NSManaged public var purchasedAt: Date
    @NSManaged public var createdAt: Date
    @NSManaged public var updatedAt: Date

    @nonobjc nonisolated public class func fetchRequest() -> NSFetchRequest<TransactionLineItem> {
        NSFetchRequest<TransactionLineItem>(entityName: "TransactionLineItem")
    }
}

// MARK: - 纯值 Sendable 快照

nonisolated struct TransactionReceiptMetaSnapshot: Sendable, Equatable, Identifiable {
    var id: UUID
    var transactionId: UUID
    var merchant: String?
    var listTotal: Decimal
    var shippingFee: Decimal
    var discountTotal: Decimal
    var paidTotal: Decimal
    /// "exact" | "proportional" | "partial_with_residual"
    var allocationModeRaw: String
    var residualAmount: Decimal
    var warningReason: String?

    init(
        id: UUID = UUID(),
        transactionId: UUID,
        merchant: String? = nil,
        listTotal: Decimal = 0,
        shippingFee: Decimal = 0,
        discountTotal: Decimal = 0,
        paidTotal: Decimal = 0,
        allocationModeRaw: String = "exact",
        residualAmount: Decimal = 0,
        warningReason: String? = nil
    ) {
        self.id = id
        self.transactionId = transactionId
        self.merchant = merchant
        self.listTotal = listTotal
        self.shippingFee = shippingFee
        self.discountTotal = discountTotal
        self.paidTotal = paidTotal
        self.allocationModeRaw = allocationModeRaw
        self.residualAmount = residualAmount
        self.warningReason = warningReason
    }

    init(managedObject obj: TransactionReceiptMeta) {
        self.init(
            id: obj.id,
            transactionId: obj.transactionId,
            merchant: obj.merchant,
            listTotal: obj.listTotal.decimalValue,
            shippingFee: obj.shippingFee.decimalValue,
            discountTotal: obj.discountTotal.decimalValue,
            paidTotal: obj.paidTotal.decimalValue,
            allocationModeRaw: obj.allocationModeRaw,
            residualAmount: obj.residualAmount.decimalValue,
            warningReason: obj.warningReason
        )
    }
}

nonisolated struct TransactionLineItemSnapshot: Sendable, Equatable, Identifiable {
    var id: UUID
    var transactionId: UUID
    var sortOrder: Int
    var rawName: String
    var normalizedName: String
    var brand: String?
    var merchant: String?
    var specText: String?
    var standardAmount: Double?
    var standardUnit: String?
    var quantity: Double
    var listAmount: Decimal
    var paidAmount: Decimal
    var unitPricePerStandard: Double?
    var unitPriceLabel: String?
    var categoryId: UUID?
    var categoryCandidate: String?
    var attributeTags: [String]
    var needsReview: Bool
    var reviewHint: String?
    var purchasedAt: Date

    init(
        id: UUID = UUID(),
        transactionId: UUID,
        sortOrder: Int = 0,
        rawName: String,
        normalizedName: String? = nil,
        brand: String? = nil,
        merchant: String? = nil,
        specText: String? = nil,
        standardAmount: Double? = nil,
        standardUnit: String? = nil,
        quantity: Double = 1,
        listAmount: Decimal,
        paidAmount: Decimal,
        unitPricePerStandard: Double? = nil,
        unitPriceLabel: String? = nil,
        categoryId: UUID? = nil,
        categoryCandidate: String? = nil,
        attributeTags: [String] = [],
        needsReview: Bool = false,
        reviewHint: String? = nil,
        purchasedAt: Date = Date()
    ) {
        self.id = id
        self.transactionId = transactionId
        self.sortOrder = sortOrder
        self.rawName = rawName
        self.normalizedName = (normalizedName?.isEmpty == false) ? normalizedName! : rawName
        self.brand = brand
        self.merchant = merchant
        self.specText = specText
        self.standardAmount = standardAmount
        self.standardUnit = standardUnit
        self.quantity = quantity > 0 ? quantity : 1
        self.listAmount = listAmount
        self.paidAmount = paidAmount
        self.unitPricePerStandard = unitPricePerStandard
        self.unitPriceLabel = unitPriceLabel
        self.categoryId = categoryId
        self.categoryCandidate = categoryCandidate
        self.attributeTags = attributeTags
        self.needsReview = needsReview
        self.reviewHint = reviewHint
        self.purchasedAt = purchasedAt
    }

    init(managedObject obj: TransactionLineItem) {
        let tags = (obj.attributeTagsRaw ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.init(
            id: obj.id,
            transactionId: obj.transactionId,
            sortOrder: Int(obj.sortOrder),
            rawName: obj.rawName,
            normalizedName: obj.normalizedName,
            brand: obj.brand,
            merchant: obj.merchant,
            specText: obj.specText,
            standardAmount: obj.standardAmount > 0 ? obj.standardAmount : nil,
            standardUnit: obj.standardUnit,
            quantity: obj.quantity,
            listAmount: obj.listAmount.decimalValue,
            paidAmount: obj.paidAmount.decimalValue,
            unitPricePerStandard: obj.unitPricePerStandard > 0 ? obj.unitPricePerStandard : nil,
            unitPriceLabel: obj.unitPriceLabel,
            categoryId: obj.categoryId,
            categoryCandidate: obj.categoryCandidate,
            attributeTags: tags,
            needsReview: obj.needsReview,
            reviewHint: obj.reviewHint,
            purchasedAt: obj.purchasedAt
        )
    }
}

/// 账本行与聊天轻条共用的摘要快照
nonisolated struct TransactionLineItemSummary: Sendable, Equatable {
    let transactionId: UUID
    let itemCount: Int
    let categoryCount: Int
    let needsReviewCount: Int
    let totalPaid: Decimal
    let topCategoryNames: [String]
}

/// 分类下钻中来自带小账主账单的贡献条目
nonisolated struct LineItemCategoryContribution: Sendable, Equatable, Identifiable {
    var id: UUID { transactionId }
    let transactionId: UUID
    let merchantName: String
    let date: Date
    let itemCount: Int
    let allocatedAmount: Decimal
}

// MARK: - 本地规格换算与单位价计算器（与后端 receiptLineItemsContract.js 同口径）

nonisolated enum ReceiptSpecUnitCalculator {

    struct ParsedSpec: Equatable, Sendable {
        let standardAmount: Double
        let standardUnit: String // "ml" | "g" | "pcs"
        let displayUnitWord: String
    }

    struct UnitPriceResult: Equatable, Sendable {
        let unitPricePerStandard: Double
        let unitPriceLabel: String
    }

    private static let volumeFactors: [String: Double] = [
        "l": 1000, "升": 1000, "ml": 1, "毫升": 1,
        "fl oz": 29.57353, "fl.oz": 29.57353, "floz": 29.57353, "液盎司": 29.57353,
        "gal": 3785.41, "gallon": 3785.41, "加仑": 3785.41
    ]
    private static let weightFactors: [String: Double] = [
        "kg": 1000, "千克": 1000, "公斤": 1000, "斤": 500, "g": 1, "克": 1,
        "lb": 453.59237, "lbs": 453.59237, "磅": 453.59237,
        "oz": 28.349523, "盎司": 28.349523
    ]
    private static let pieceUnits: Set<String> = [
        "枚", "个", "颗", "只", "包", "袋", "瓶", "罐", "盒", "片", "支", "抽", "卷", "听", "桶"
    ]
    /// fl oz / 液盎司 必须放在 oz / 盎司 之前，避免 `12 fl oz` 被误识别为重量单位 oz
    private static let unitPattern = "fl\\s*\\.?\\s*oz|floz|液盎司|gallon|gal|加仑|lbs|lb|磅|oz|盎司|kg|千克|公斤|斤|ml|毫升|l|升|g|克|枚|个|颗|只|包|袋|瓶|罐|盒|片|支|抽|卷|听|桶"

    static func parseSpec(_ specText: String?, quantity: Double = 1) -> ParsedSpec? {
        guard let raw = specText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let qty = quantity > 0 ? quantity : 1
        var baseNum: Double?
        var unitRaw: String?
        var multiplier: Double = 1

        if let m = firstMatch(pattern: "(\\d+(?:\\.\\d+)?)\\s*(\(unitPattern))\\s*[xX×*]\\s*(\\d+(?:\\.\\d+)?)", in: raw) {
            baseNum = Double(m[1])
            unitRaw = m[2]
            multiplier = Double(m[3]) ?? 1
        } else if let m = firstMatch(pattern: "(\\d+(?:\\.\\d+)?)\\s*[xX×*]\\s*(\\d+(?:\\.\\d+)?)\\s*(\(unitPattern))", in: raw) {
            multiplier = Double(m[1]) ?? 1
            baseNum = Double(m[2])
            unitRaw = m[3]
        } else if let m = firstMatch(pattern: "(\\d+(?:\\.\\d+)?)\\s*(\(unitPattern))", in: raw) {
            baseNum = Double(m[1])
            unitRaw = m[2]
        }

        guard let num = baseNum, num > 0, multiplier > 0, let unit = unitRaw else {
            return nil
        }
        let normalizedUnit = unit
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let compactUnit = normalizedUnit.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: "")
        if let factor = volumeFactors[normalizedUnit] ?? volumeFactors[compactUnit] {
            return ParsedSpec(standardAmount: (num * factor * multiplier * qty * 100).rounded() / 100, standardUnit: "ml", displayUnitWord: "L")
        }
        if let factor = weightFactors[normalizedUnit] ?? weightFactors[compactUnit] {
            return ParsedSpec(standardAmount: (num * factor * multiplier * qty * 100).rounded() / 100, standardUnit: "g", displayUnitWord: "kg")
        }
        if pieceUnits.contains(unit) {
            return ParsedSpec(standardAmount: (num * multiplier * qty * 1000).rounded() / 1000, standardUnit: "pcs", displayUnitWord: unit)
        }
        return nil
    }

    static func computeUnitPrice(paidAmount: Decimal, parsed: ParsedSpec?) -> UnitPriceResult? {
        guard let parsed, parsed.standardAmount > 0 else { return nil }
        let paid = NSDecimalNumber(decimal: paidAmount).doubleValue
        guard paid > 0 else { return nil }
        switch parsed.standardUnit {
        case "ml":
            let perL = (paid / (parsed.standardAmount / 1000.0) * 100).rounded() / 100
            return UnitPriceResult(unitPricePerStandard: perL, unitPriceLabel: String(format: "¥%.2f/L", perL))
        case "g":
            let perKg = (paid / (parsed.standardAmount / 1000.0) * 100).rounded() / 100
            return UnitPriceResult(unitPricePerStandard: perKg, unitPriceLabel: String(format: "¥%.2f/kg", perKg))
        case "pcs":
            let perPc = (paid / parsed.standardAmount * 100).rounded() / 100
            return UnitPriceResult(unitPricePerStandard: perPc, unitPriceLabel: String(format: "¥%.2f/%@", perPc, parsed.displayUnitWord))
        default:
            return nil
        }
    }

    private static func firstMatch(pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange) else {
            return nil
        }
        return (0..<match.numberOfRanges).map { idx in
            guard let range = Range(match.range(at: idx), in: text) else { return "" }
            return String(text[range])
        }
    }
}
