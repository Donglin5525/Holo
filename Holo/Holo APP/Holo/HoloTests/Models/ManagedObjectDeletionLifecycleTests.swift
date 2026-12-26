//
//  ManagedObjectDeletionLifecycleTests.swift
//  HoloTests
//
//  新建信用卡账户全链路 + 托管对象删除后包装结构静态 ID 与 isRenderable 存活防线回归测试
//  （2026-12-26 随删除账户 AccountRowItem.id 真机 SIGTRAP 事故设立）
//

import XCTest
import CoreData
@testable import Holo

@MainActor
final class ManagedObjectDeletionLifecycleTests: XCTestCase {

    private var context: NSManagedObjectContext!

    override func setUp() async throws {
        try await super.setUp()
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try? CoreDataTestSupport.clearAllEntities(context)
    }

    override func tearDown() async throws {
        try? CoreDataTestSupport.clearAllEntities(context)
        context = nil
        try await super.tearDown()
    }

    /// 新建信用卡账户（含账单日、还款日、额度、还款提醒、卡片色板与行快照）全链路不崩溃
    func test_createCreditCardAccount_fullBillingAndPresentation_succeeds() throws {
        let card = Account.create(
            in: context,
            name: "招商银行信用卡",
            type: AccountType.creditCard.rawValue,
            initialBalance: NSDecimalNumber(decimal: -1280.50),
            color: AccountType.creditCard.defaultColor
        )
        card.billingDay = NSNumber(value: 5)
        card.dueDay = NSNumber(value: 25)
        card.creditLimit = NSDecimalNumber(decimal: 30000)
        card.dueReminderEnabled = true
        card.dueReminderLeadDays = 3
        try context.save()

        let row = AccountRowItem(account: card, balance: -1280.50, reconcileBadge: .none)
        XCTAssertEqual(row.id, card.id)
        XCTAssertEqual(row.outstanding, 1280.50)
        XCTAssertFalse(row.isDebt)

        // 卡片材质色板（默认色 + 自定义色）
        _ = AccountCardPalette.palette(for: card)
        card.color = "#C85A32"
        _ = AccountCardPalette.palette(for: card)

        // 还款提醒排程请求
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 10))!
        let requests = CreditCardDueReminderScheduler.makeRequests(now: now, accounts: [card])
        XCTAssertFalse(requests.isEmpty)
    }

    /// 复现 2026-12-26 删除账户真机崩溃：
    /// 详情页离场后物理删除账户并 save，列表页旧 AccountRowItem 访问 .id 绝不能触发 SIGTRAP
    func test_deleteAccount_wrappedInAccountRowItem_idRemainsSafeAndFiltered() throws {
        let card = Account.create(
            in: context,
            name: "待删信用卡",
            type: AccountType.creditCard.rawValue
        )
        try context.save()
        let originalID = card.id

        let row = AccountRowItem(account: card, balance: 0, reconcileBadge: .none)
        XCTAssertEqual(row.id, originalID)

        // 模拟详情页 onDisappear 物理删除 + 保存
        context.delete(card)
        try context.save()

        // 关键断言：旧行快照的 id 仍是静态固化值，不读死对象 UUID；且存活过滤能剔除已删行
        XCTAssertEqual(row.id, originalID)
        XCTAssertFalse(card.isRenderable)
        XCTAssertFalse(card.safeObjectIdentifier.isEmpty)
        XCTAssertTrue([row].filter { $0.account.isRenderable }.isEmpty)
        XCTAssertNil(Optional(card).renderable)
    }

    /// 同病同治回归：删除财务项目后，旧 FinanceProjectRowItem 访问 .id 不崩且被过滤
    func test_deleteFinanceProject_wrappedInRowItem_idRemainsSafeAndFiltered() throws {
        let project = FinanceProject(context: context)
        project.id = UUID()
        project.name = "待删旅行项目"
        project.icon = "airplane"
        project.color = "#C85A32"
        project.status = "active"
        project.createdAt = Date()
        project.updatedAt = Date()
        try context.save()
        let originalID = project.id

        let row = FinanceProjectRowItem(project: project, totalExpense: 520)
        XCTAssertEqual(row.id, originalID)

        context.delete(project)
        try context.save()

        XCTAssertEqual(row.id, originalID)
        XCTAssertFalse(project.isRenderable)
        XCTAssertTrue([row].filter { $0.project.isRenderable }.isEmpty)
    }

    /// 同病同治回归：删除想法标签后，旧 AIScopeTagInfo 访问 .id 不崩
    func test_deleteThoughtTag_wrappedInAIScopeTagInfo_idRemainsSafe() throws {
        let tag = ThoughtTag(context: context)
        tag.id = UUID()
        tag.name = "待删标签"
        try context.save()
        let originalID = tag.id

        let info = ThoughtRepository.AIScopeTagInfo(tag: tag, userThoughtCount: 2)
        XCTAssertEqual(info.id, originalID)

        context.delete(tag)
        try context.save()

        XCTAssertEqual(info.id, originalID)
        XCTAssertFalse(tag.isRenderable)
    }
}
