//
//  InstallmentAccessPolicyTests.swift
//  HoloTests
//
//  分期准入策略（2026-12-16 分期从 Plus 专属改为免费有限开放）：
//  - Plus 恒允许（过期后超额的现有分期也照常保留）
//  - 免费版：现存最多 3 个分期组，且一次只能有一个「未结束」的分期；
//    名额已满优先按名额挡，名额未满且另有未结束分期才按「一次一个」挡
//  - 库快照只认未软删的交易、按分期组折叠，iCloud 同 id 副本行按一笔计
//

import XCTest
import CoreData
@testable import Holo

@MainActor
final class InstallmentAccessPolicyTests: XCTestCase {

    private let calendar = Calendar.current
    private lazy var now: Date = calendar.date(
        from: DateComponents(year: 2026, month: 12, day: 16, hour: 12)
    )!

    // MARK: - Helpers

    private func monthsFromNow(_ months: Int) -> Date {
        calendar.date(byAdding: .month, value: months, to: now)!
    }

    /// 一个分期组快照：从 now 前后 `startOffset` 个月起，每期一个月，每期 100
    private func group(
        _ id: UUID = UUID(),
        note: String? = nil,
        startOffset: Int,
        periods: Int
    ) -> InstallmentGroupSnapshot {
        let start = monthsFromNow(startOffset)
        return InstallmentGroupSnapshot(
            groupId: id,
            note: note,
            perPeriodAmount: 100,
            dueDates: (0..<periods).map { calendar.date(byAdding: .month, value: $0, to: start)! }
        )
    }

    /// 已结束的分期（12 期全部到期）
    private func finishedGroup(_ id: UUID = UUID()) -> InstallmentGroupSnapshot {
        group(id, startOffset: -12, periods: 12)
    }

    /// 未结束的分期（已过 6 期、还剩 6 期，最后一期在 6 个月后）
    private func activeGroup(_ id: UUID = UUID(), note: String? = nil) -> InstallmentGroupSnapshot {
        group(id, note: note, startOffset: -5, periods: 12)
    }

    private func evaluate(
        _ groups: [InstallmentGroupSnapshot],
        isPlusActive: Bool = false
    ) -> InstallmentAccessDecision {
        InstallmentAccessPolicy.evaluate(
            isPlusActive: isPlusActive,
            groups: groups,
            now: now
        )
    }

    // MARK: - Plus 恒允许

    func test_plusAlwaysAllowedEvenWhenOverFreeLimits() {
        let groups = [activeGroup(), finishedGroup(), finishedGroup(), finishedGroup(), finishedGroup()]
        XCTAssertEqual(evaluate(groups, isPlusActive: true), .allowed(usedCount: 5))
    }

    // MARK: - 免费版：名额（最多 3 个）

    func test_freeWithNoInstallmentAllowed() {
        XCTAssertEqual(evaluate([]), .allowed(usedCount: 0))
    }

    func test_freeFinishedInstallmentFreesTheSlotAndCountsTowardQuota() {
        XCTAssertEqual(evaluate([finishedGroup()]), .allowed(usedCount: 1))
        XCTAssertEqual(evaluate([finishedGroup(), finishedGroup()]), .allowed(usedCount: 2))
    }

    func test_freeThreeFinishedGroupsBlockedByQuota() {
        let groups = [finishedGroup(), finishedGroup(), finishedGroup()]
        XCTAssertEqual(evaluate(groups), .blockedByQuota(usedCount: 3))
        // Plus 过期后超额同理：现有分期保留，只是不能再建新的
        XCTAssertEqual(evaluate(groups + [finishedGroup()]), .blockedByQuota(usedCount: 4))
    }

    // MARK: - 免费版：一次只能有一个未结束

    func test_freeBlockedWhileAnotherInstallmentIsActive() {
        let active = activeGroup(note: "相机")
        XCTAssertEqual(
            evaluate([active]),
            .blockedByActiveInstallment(occupying: InstallmentOccupancy(
                groupId: active.groupId,
                note: "相机",
                perPeriodAmount: 100,
                remainingPeriods: 6,
                lastDueDate: monthsFromNow(6)
            ))
        )
    }

    func test_installmentEndsOnlyWhenLastDueDateIsPast() {
        // 最后一期恰好是现在：不算未结束
        let dueRightNow = InstallmentGroupSnapshot(
            groupId: UUID(), note: nil, perPeriodAmount: 1, dueDates: [now]
        )
        XCTAssertEqual(evaluate([dueRightNow]), .allowed(usedCount: 1))

        // 晚于现在哪怕 1 秒：仍在占位
        let lastDueDate = now.addingTimeInterval(1)
        let aboutToEnd = InstallmentGroupSnapshot(
            groupId: UUID(), note: nil, perPeriodAmount: 1, dueDates: [now.addingTimeInterval(-60), lastDueDate]
        )
        XCTAssertEqual(
            evaluate([aboutToEnd]),
            .blockedByActiveInstallment(occupying: InstallmentOccupancy(
                groupId: aboutToEnd.groupId, note: nil, perPeriodAmount: 1,
                remainingPeriods: 1, lastDueDate: lastDueDate
            ))
        )
    }

    /// 名额已满时优先按名额挡（弹付费墙）：等未结束的分期到期也腾不出名额，说明卡的说法会落空
    func test_freeQuotaFullTakesPrecedenceOverOneAtATime() {
        let groups = [finishedGroup(), finishedGroup(), activeGroup()]
        XCTAssertEqual(evaluate(groups), .blockedByQuota(usedCount: 3))
    }

    /// 名额未满、另有未结束的分期 → 才按「一次一个」挡（说明卡：到期后确实能建下一个）
    func test_freeUnderQuotaBlockedWhileAnotherInstallmentIsActive() {
        let active = activeGroup()
        XCTAssertEqual(
            evaluate([finishedGroup(), active]),
            .blockedByActiveInstallment(occupying: InstallmentOccupancy(
                groupId: active.groupId, note: nil, perPeriodAmount: 100,
                remainingPeriods: 6, lastDueDate: monthsFromNow(6)
            ))
        )
    }

    // MARK: - 库快照

    private var context: NSManagedObjectContext!
    private var repo: FinanceRepository!
    private var account: Account!
    private var category: Holo.Category!

    override func setUp() async throws {
        try await super.setUp()
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Category", "Account"])

        repo = FinanceRepository(context: context)
        account = try repo.addAccount(name: "现金", type: .cash, initialBalance: 0)
        let parent = Holo.Category.create(
            in: context, name: "购物", icon: "bag", color: "#FF9500",
            type: TransactionType.expense.rawValue
        )
        category = Holo.Category.create(
            in: context, name: "数码", icon: "bag", color: "#FF9500",
            type: TransactionType.expense.rawValue, parentId: parent.id
        )
        try context.save()
    }

    override func tearDown() async throws {
        try CoreDataTestSupport.clearEntities(context, ["Transaction", "Category", "Account"])
        context = nil
        repo = nil
        account = nil
        category = nil
        try await super.tearDown()
    }

    private func addGroup(_ totalAmount: Decimal, note: String?) async throws -> [Transaction] {
        try await repo.addInstallmentTransactions(
            totalAmount: totalAmount, feePerPeriod: 0, periods: 3,
            type: .expense, category: category, account: account,
            startDate: now, note: note
        )
    }

    func test_currentGroups_foldsLiveInstallmentRowsByGroup() async throws {
        let camera = try await addGroup(1200, note: "相机")
        _ = try await addGroup(600, note: "耳机")
        // 普通交易不属于任何分期组
        _ = try await repo.addTransaction(
            amount: 50, type: .expense, category: category, account: account, date: now, note: "午饭"
        )

        let groups = InstallmentAccessPolicy.currentGroups(in: context)

        XCTAssertEqual(groups.count, 2)
        let cameraGroup = try XCTUnwrap(groups.first { $0.groupId == camera[0].installmentGroupId })
        XCTAssertEqual(cameraGroup.note, "相机")
        XCTAssertEqual(cameraGroup.perPeriodAmount, 400)
        XCTAssertEqual(cameraGroup.dueDates, camera.map(\.date))
        // 首期就是现在（不算晚于现在），未到期的是后两期
        XCTAssertEqual(cameraGroup.remainingPeriods(asOf: now), 2)
    }

    func test_currentGroups_ignoresSoftDeletedRowsAndCopyRows() async throws {
        let kept = try await addGroup(1200, note: "相机")
        let removed = try await addGroup(600, note: "耳机")
        // 软删整个分期组（同 deleteInstallmentGroup 口径）
        for transaction in removed {
            transaction.markDeleted(batchId: nil, at: now)
        }
        // iCloud 同 id 副本行：同属一期的另一行，期数不该翻倍
        let copy = Transaction(context: context)
        copy.id = kept[0].id
        copy.amount = kept[0].amount
        copy.type = kept[0].type
        copy.date = kept[0].date
        copy.note = kept[0].note
        copy.createdAt = kept[0].createdAt
        copy.updatedAt = kept[0].updatedAt
        copy.installmentGroupId = kept[0].installmentGroupId
        copy.installmentIndex = kept[0].installmentIndex
        copy.installmentTotal = kept[0].installmentTotal
        try context.save()

        let groups = InstallmentAccessPolicy.currentGroups(in: context)

        XCTAssertEqual(groups.count, 1, "软删的分期组不算现存名额")
        XCTAssertEqual(groups.first?.groupId, kept[0].installmentGroupId)
        XCTAssertEqual(groups.first?.dueDates.count, 3)
    }

    // MARK: - 分期金额口径（2026-12-22 全局审计 H-013：编辑分期时金额框是「每期」，预览与保存必须同一口径）

    /// 审计场景：12 期 × 500 的分期改成 18 期。金额框里是每期 500，预览与落库都应是每期 500、总价 9000
    /// （此前预览按「总额」算成每期 27.78，实际却存成每期 500）
    func test_editingInstallment_amountBoxMeansPerPeriod_forPreviewAndSave() {
        let breakdown = InstallmentAmountSemantics.breakdown(amountInBox: 500, feePerPeriod: 0, periods: 18, isEditingInstallment: true)
        XCTAssertEqual(breakdown.paidPerPeriod, 500, "预览里的每期金额")
        XCTAssertEqual(breakdown.totalBase, 9000, "交给仓库的本金总额")
        XCTAssertEqual(breakdown.totalFee, 0)
        XCTAssertEqual(breakdown.totalPaid, 9000, "预览里的实际总支出 = 落库总额")

        // 改少期数同理：每期不变，总价跟着期数走
        XCTAssertEqual(InstallmentAmountSemantics.breakdown(amountInBox: 500, feePerPeriod: 0, periods: 6, isEditingInstallment: true).totalBase, 3000)
        // 编辑态新填的手续费按每期叠加
        let withFee = InstallmentAmountSemantics.breakdown(amountInBox: 500, feePerPeriod: 2, periods: 12, isEditingInstallment: true)
        XCTAssertEqual(withFee.paidPerPeriod, 502)
        XCTAssertEqual(withFee.totalFee, 24)
        XCTAssertEqual(withFee.totalPaid, 6024)
    }

    func test_creatingInstallment_amountBoxMeansTotal() {
        let breakdown = InstallmentAmountSemantics.breakdown(amountInBox: 6000, feePerPeriod: 2, periods: 18, isEditingInstallment: false)
        XCTAssertEqual(breakdown.totalBase, 6000, "新建态总额原样不变，不做先除后乘")
        XCTAssertEqual(breakdown.paidPerPeriod, Decimal(6000) / Decimal(18) + 2)
        XCTAssertEqual(breakdown.totalFee, 36)
        XCTAssertEqual(breakdown.totalPaid, 6036)
    }

    /// 仓库层落库结果与预览一致：编辑态按「每期 × 期数」更新整组
    func test_updateInstallmentGroup_editingUsesPerPeriodTimesPeriods() async throws {
        let group = try await repo.addInstallmentTransactions(
            totalAmount: 6000, feePerPeriod: 0, periods: 12, type: .expense, category: category,
            account: account, startDate: now, note: "相机"
        )
        let edited = group[0]
        let saved = InstallmentAmountSemantics.breakdown(
            amountInBox: edited.amountAsDecimal, feePerPeriod: 0, periods: 18, isEditingInstallment: true
        )

        let updated = try await repo.updateInstallmentTransactions(
            groupId: edited.installmentGroupId!, totalAmount: saved.totalBase, feePerPeriod: 0, periods: 18,
            type: .expense, category: category, account: account, startDate: now, note: "相机"
        )

        XCTAssertEqual(updated.count, 18)
        XCTAssertTrue(updated.allSatisfy { $0.amountAsDecimal == saved.paidPerPeriod }, "每期落库金额 = 预览的每期金额")
        XCTAssertEqual(updated.reduce(Decimal(0)) { $0 + $1.amountAsDecimal }, saved.totalPaid, "落库总额 = 预览的实际总支出")
    }
}
