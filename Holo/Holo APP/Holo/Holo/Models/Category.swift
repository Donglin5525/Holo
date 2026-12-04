//
//  Category.swift
//  Holo
//
//  分类实体类
//

import Foundation
import CoreData
import SwiftUI

/// 分类实体
@objc(Category)
public class Category: NSManagedObject {
    
    // MARK: - Properties
    
    @NSManaged public var id: UUID
    @NSManaged public var name: String
    @NSManaged public var icon: String
    @NSManaged public var color: String
    @NSManaged public var type: String
    @NSManaged public var isDefault: Bool
    @NSManaged public var sortOrder: Int16
    /// 父分类 ID：nil 表示一级分类，非 nil 指向所属一级分类
    @NSManaged public var parentId: UUID?
    /// 是否为系统内置分类（不可删除/编辑，如"余额调整"）
    @NSManaged public var isSystem: Bool
    /// 导入批次 ID：标记由某次导入自动创建的分类，撤回时据此判断可否删除
    @NSManaged public var importBatchId: UUID?

    /// 反向关系：该分类下的所有交易（Core Data 自动维护）
    @NSManaged public var transactions: Set<Transaction>?
    
    // MARK: - Computed Properties
    
    /// 解析后的展示 hex（仅对系统/默认分类将旧高饱和默认色升级为新纸本双模色，用户自建分类保持原值）
    public var resolvedColorHex: String {
        guard !isDeleted else { return HoloEntityPalette.terracotta.lightHex }
        return HoloEntityPalette.resolvedCategoryHex(color, isDefaultOrSystem: isDefault || isSystem)
    }

    /// SwiftUI 颜色（防御：已删除对象回退默认色；默认分类自动日夜双模适配，用户手选色不动）
    public var swiftUIColor: Color {
        guard !isDeleted else { return .holoPrimary }
        return HoloEntityPalette.resolvedCategoryColor(hex: color, isDefaultOrSystem: isDefault || isSystem)
    }
    
    /// 交易类型枚举
    var transactionType: TransactionType {
        TransactionType(rawValue: type) ?? .expense
    }
    
    /// 是否为一级分类（没有父分类）
    var isTopLevel: Bool { parentId == nil }
    
    /// 是否为二级子分类（有父分类）
    var isSubCategory: Bool { parentId != nil }
    
    // MARK: - Methods
    
    /// 删除分类
    public func delete() {
        managedObjectContext?.delete(self)
    }
}

// MARK: - Concurrency
/// 允许在并发闭包中安全捕获 Category（当前场景下使用）
extension Category: @unchecked Sendable {}
