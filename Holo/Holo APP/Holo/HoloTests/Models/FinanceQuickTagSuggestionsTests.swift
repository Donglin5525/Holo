//
//  FinanceQuickTagSuggestionsTests.swift
//  HoloTests
//
//  记一笔历史名称快捷栏：近期权重、分期尾缀去重、分层兜底与边打字边联想
//

import XCTest
import CoreData
@testable import Holo

private typealias Category = Holo.Category

@MainActor
final class FinanceQuickTagSuggestionsTests: XCTestCase {

    private var context: NSManagedObjectContext!
    private var repository: FinanceRepository!

    override func setUp() {
        super.setUp()
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try? CoreDataTestSupport.clearAllEntities(context)
        repository = FinanceRepository(context: context)
    }

    override func tearDown() {
        try? CoreDataTestSupport.clearAllEntities(context)
        repository = nil
        context = nil
        super.tearDown()
    }

    // MARK: - Helpers

    @discardableResult
    private func makeCategory(name: String, parentId: UUID? = nil, id: UUID = UUID()) -> Category {
        let category = Category.create(
            in: context,
            name: name,
            icon: "tag",
            color: "#13A4EC",
            type: "expense",
            isDefault: false,
            parentId: parentId,
            isSystem: false
        )
        category.id = id
        return category
    }

    @discardableResult
    private func makeTransaction(
        note: String?,
        category: Category?,
        daysAgo: Double = 1,
        amount: Decimal = 25,
        deleted: Bool = false
    ) -> Transaction {
        let tx = context.insertTestObject(Transaction.self)
        tx.id = UUID()
        tx.amount = NSDecimalNumber(decimal: amount)
        tx.type = "expense"
        tx.date = Date().addingTimeInterval(-daysAgo * 86_400)
        tx.category = category
        tx.note = note
        if deleted {
            tx.deletedAt = Date()
        }
        return tx
    }

    // MARK: - Tests

    func test空库返回空数组() {
        let items = repository.getSmartNoteSuggestions(for: nil)
        XCTAssertTrue(items.isEmpty)
        XCTAssertTrue(repository.getAllHistoricalNotesRanked().isEmpty)
    }

    func test近90天权重优先于陈年旧高频() throws {
        let cat = makeCategory(name: "饮品")
        // 200 天前用了 4 次（总分 4）
        for day in [200.0, 205.0, 210.0, 215.0] {
            makeTransaction(note: "旧店名", category: cat, daysAgo: day)
        }
        // 近 10 天内用了 2 次（总分 6）
        makeTransaction(note: "瑞幸咖啡", category: cat, daysAgo: 2)
        makeTransaction(note: "瑞幸咖啡", category: cat, daysAgo: 8)
        try context.save()

        let notes = repository.getHistoricalNotes(for: cat)
        XCTAssertEqual(notes.map(\.note), ["瑞幸咖啡", "旧店名"])
    }

    func test分期前缀自动清洗并去重聚合() throws {
        let cat = makeCategory(name: "数码")
        makeTransaction(note: "[分期 1/12] MacBook Pro", category: cat, daysAgo: 30)
        makeTransaction(note: "[分期 2/12] MacBook Pro", category: cat, daysAgo: 1)
        makeTransaction(note: "AirPods", category: cat, daysAgo: 5)
        // 已软删记录不应混入
        makeTransaction(note: "已删除商品", category: cat, daysAgo: 1, deleted: true)
        try context.save()

        let notes = repository.getHistoricalNotes(for: cat)
        XCTAssertEqual(notes.map(\.note), ["MacBook Pro", "AirPods"])
        XCTAssertEqual(notes.first?.frequency, 2)
    }

    func test低频分类按当前分类同大类全账本分层兜底() throws {
        let dailyParentId = UUID()
        _ = makeCategory(name: "日用", id: dailyParentId)
        let laundry = makeCategory(name: "洗衣", parentId: dailyParentId)
        let cleaning = makeCategory(name: "保洁", parentId: dailyParentId)

        let foodParentId = UUID()
        _ = makeCategory(name: "餐饮", id: foodParentId)
        let coffee = makeCategory(name: "饮品", parentId: foodParentId)

        // 当前分类 1 条
        makeTransaction(note: "蓝月亮洗衣液", category: laundry, daysAgo: 3)
        // 同大类（日用 → 保洁）1 条
        makeTransaction(note: "阿姨保洁", category: cleaning, daysAgo: 2)
        // 其他大类（餐饮 → 饮品）2 条
        makeTransaction(note: "瑞幸咖啡", category: coffee, daysAgo: 1)
        makeTransaction(note: "瑞幸咖啡", category: coffee, daysAgo: 4)
        makeTransaction(note: "星巴克", category: coffee, daysAgo: 6)
        try context.save()

        let suggestions = repository.getSmartNoteSuggestions(for: laundry, limit: 8)
        XCTAssertEqual(suggestions.map(\.value), ["蓝月亮洗衣液", "阿姨保洁", "瑞幸咖啡", "星巴克"])
        XCTAssertEqual(suggestions.map(\.isFallback), [false, true, true, true])
    }

    func test完全无记录的新分类也会兜底全账本常用() throws {
        let newCat = makeCategory(name: "新分类")
        let otherCat = makeCategory(name: "餐饮")
        makeTransaction(note: "美团外卖", category: otherCat, daysAgo: 1)
        makeTransaction(note: "盒马鲜生", category: otherCat, daysAgo: 2)
        try context.save()

        let suggestions = repository.getSmartNoteSuggestions(for: newCat, limit: 8)
        XCTAssertEqual(suggestions.map(\.value), ["美团外卖", "盒马鲜生"])
        XCTAssertTrue(suggestions.allSatisfy(\.isFallback))
    }

    func test边打字边联想前缀优先且大小写不敏感() {
        let pool = ["美团外卖", "Manner咖啡", "瑞幸咖啡", "早安瑞幸", "manner拿铁", "盒马鲜生"]

        let zh = QuickTagNoteMatcher.filter(query: "瑞幸", candidates: pool)
        XCTAssertEqual(zh.map(\.value), ["瑞幸咖啡", "早安瑞幸"])

        let en = QuickTagNoteMatcher.filter(query: "MAN", candidates: pool)
        XCTAssertEqual(en.map(\.value), ["Manner咖啡", "manner拿铁"])

        XCTAssertTrue(QuickTagNoteMatcher.filter(query: "   ", candidates: pool).isEmpty)
        XCTAssertTrue(QuickTagNoteMatcher.filter(query: "不存在的店", candidates: pool).isEmpty)
    }
}
