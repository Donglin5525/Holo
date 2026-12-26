//
//  CategoryOrphanRepairTests.swift
//  HoloTests
//
//  孤儿分类修复 + 回收站恢复父子联动的 Core Data 集成测试。
//  背景：活子+死父的孤儿二级分类会在统计分析聚合中冒充一级混入饼图
//  （2026-09-25 东林实报），修复 = 恢复联动 + 启动自愈双通道。
//  另收「删除进回收站」整批进、整批恢复的用例（2026-12-23 东林拍板，习惯 / 纪念日）：
//  恢复走 RecycleBinRestoreEngine 的静态核心（判定 + 落库），与回收站页面的主线程入口同一套；
//  主线程入口只多接共享库、通知重排与广播，不进内存库单测。
//

import XCTest
import CoreData
@testable import Holo

// iOS 26 SDK 的某模块也导出 Category 名字，与 Holo.Category 冲突；
// 显式指回被测类型
private typealias Category = Holo.Category

@MainActor
final class CategoryOrphanRepairTests: XCTestCase {

    private var context: NSManagedObjectContext!

    override func setUp() {
        super.setUp()
        context = CoreDataTestSupport.sharedTestContainer.viewContext
        try? CoreDataTestSupport.clearAllEntities(context)
    }

    override func tearDown() {
        try? CoreDataTestSupport.clearAllEntities(context)
        context = nil
        super.tearDown()
    }

    // MARK: - Helpers

    @discardableResult
    private func makeCategory(
        name: String,
        type: String = "expense",
        parentId: UUID? = nil,
        id: UUID = UUID()
    ) -> Category {
        let category = Category.create(
            in: context,
            name: name,
            icon: "tag",
            color: "#13A4EC",
            type: type,
            isDefault: false,
            parentId: parentId,
            isSystem: false
        )
        category.id = id
        return category
    }

    // MARK: - 孤儿修复

    func test孤儿修复_活子软删父_联动恢复父一级() throws {
        let parentId = UUID()
        let parent = makeCategory(name: "餐饮", id: parentId)
        parent.markDeleted(batchId: UUID())
        let child = makeCategory(name: "午饭", parentId: parentId)

        let result = try CategoryOrphanRepair.repair(in: context)

        XCTAssertEqual(result.restoredParents, 1)
        XCTAssertEqual(result.danglingChildren, 0)
        XCTAssertNil(parent.deletedAt, "父一级应被联动恢复")
        XCTAssertNil(child.deletedAt, "子分类保持活跃")
    }

    func test孤儿修复_父已活_不动作() throws {
        let parentId = UUID()
        makeCategory(name: "餐饮", id: parentId)
        let child = makeCategory(name: "午饭", parentId: parentId)

        let result = try CategoryOrphanRepair.repair(in: context)

        XCTAssertEqual(result.restoredParents, 0)
        XCTAssertEqual(result.danglingChildren, 0)
    }

    func test孤儿修复_父行悬空_计数暴露不崩() throws {
        makeCategory(name: "午饭", parentId: UUID())

        let result = try CategoryOrphanRepair.repair(in: context)

        XCTAssertEqual(result.danglingChildren, 1)
        XCTAssertEqual(result.restoredParents, 0)
    }

    func test孤儿修复_同id父副本_优先活行不复活死行() throws {
        let parentId = UUID()
        makeCategory(name: "餐饮副本死行", id: parentId).markDeleted(batchId: UUID())
        makeCategory(name: "餐饮正身", id: parentId)
        let child = makeCategory(name: "午饭", parentId: parentId)

        let result = try CategoryOrphanRepair.repair(in: context)

        XCTAssertEqual(result.restoredParents, 0, "已有活父时不得复活软删副本，否则制造新副本")
        let parentRows = try context.fetch(Category.fetchRequest()).filter { $0.id == parentId }
        XCTAssertEqual(parentRows.count, 2)
        XCTAssertTrue(parentRows.contains { $0.deletedAt != nil }, "软删副本行保持原状")
        XCTAssertTrue(parentRows.contains { $0.deletedAt == nil }, "活行保持活跃")
    }

    func test孤儿修复_软删子分类不参与判定() throws {
        let parentId = UUID()
        let parent = makeCategory(name: "餐饮", id: parentId)
        parent.markDeleted(batchId: UUID())
        let child = makeCategory(name: "午饭", parentId: parentId)
        child.markDeleted(batchId: UUID())

        let result = try CategoryOrphanRepair.repair(in: context)

        XCTAssertEqual(result.restoredParents, 0, "子分类自身在回收站时不算孤儿，父保持软删")
        XCTAssertNotNil(parent.deletedAt)
    }

    // MARK: - 回收站恢复联动

    func test恢复联动_恢复二级分类_连带恢复软删父一级() throws {
        let parentId = UUID()
        let parent = makeCategory(name: "餐饮", id: parentId)
        parent.markDeleted(batchId: UUID())
        let child = makeCategory(name: "午饭", parentId: parentId)

        let linked = RecycleBinService.restoreLinkedParents(of: child, in: context)

        XCTAssertEqual(linked, 1)
        XCTAssertNil(parent.deletedAt, "恢复二级分类时父一级应一并恢复")
    }

    func test恢复联动_一级分类无父_返回零() throws {
        let top = makeCategory(name: "餐饮")

        let linked = RecycleBinService.restoreLinkedParents(of: top, in: context)

        XCTAssertEqual(linked, 0)
    }

    // MARK: - 待分类兜底不变量（2026-11-01 实报「记账必须选择二级分类」根治）
    // 场景复刻：用户自定义分类树删光/改名了「其他」一级，旧版 ensurePendingCategory
    // 会默默建出一级「待分类」——入账闸门只认二级，兜底分类被自己拦成死路。

    func test待分类兜底_父级全缺时补种其他一级_绝不降级为一级() async throws {
        let repo = FinanceRepository(context: context)

        let pending = repo.ensurePendingCategory(type: .expense)
        try context.save()

        // 不变量：待分类必须是二级（入账闸门只认二级）
        let parentID = try XCTUnwrap(pending.parentId, "待分类必须挂父级，一级兜底会被入账闸门拦下")
        // 父级是活的「其他」一级（与种子同词表，按名查重可命中）
        let request = Category.fetchRequest()
        request.predicate = NSPredicate(
            format: "id == %@ AND parentId == nil AND deletedAt == nil",
            parentID as CVarArg
        )
        let parent = try XCTUnwrap(context.fetch(request).first, "补种的父一级必须真实存在")
        XCTAssertEqual(parent.name, FinanceSeedVocabulary.other.value(for: .seedLanguage))
        XCTAssertEqual(parent.type, TransactionType.expense.rawValue)

        // 幂等：再次调用返回同一条待分类，不重复建行
        let again = repo.ensurePendingCategory(type: .expense)
        XCTAssertEqual(again.objectID, pending.objectID, "重复调用不得重复建行")
    }

    func test待分类兜底_软删的其他父级不算存在_不挂回收站行() async throws {
        // 用户删了「其他」（软删进回收站）——待分类不得挂到回收站行上
        let deadParent = makeCategory(name: FinanceSeedVocabulary.other.value(for: .seedLanguage))
        deadParent.markDeleted(batchId: UUID())
        try context.save()

        let repo = FinanceRepository(context: context)
        let pending = repo.ensurePendingCategory(type: .expense)
        try context.save()

        let parentID = try XCTUnwrap(pending.parentId, "待分类必须挂活父级")
        let request = Category.fetchRequest()
        request.predicate = NSPredicate(
            format: "id == %@ AND parentId == nil AND deletedAt == nil",
            parentID as CVarArg
        )
        _ = try XCTUnwrap(context.fetch(request).first, "必须补种新的活父级，而不是复用回收站行")
    }

    func test孤儿待分类清理_一级系统行软删_用户自建与正常二级不动() async throws {
        // 1. BUG 产物：一级 isSystem「待分类」孤儿 → 应被软删
        let orphan = makeCategory(name: FinancePendingCategory.currentName)
        orphan.isSystem = true
        // 2. legacy 名（待确认）一级系统孤儿 → 同样应被软删
        let legacyOrphan = makeCategory(name: FinancePendingCategory.legacyName)
        legacyOrphan.isSystem = true
        // 3. 用户自建一级「待分类」（isSystem=false）→ 不动
        let userTop = makeCategory(name: FinancePendingCategory.currentName)
        // 4. 正常挂靠的二级待分类 → 不动
        let parent = makeCategory(name: FinanceSeedVocabulary.other.value(for: .seedLanguage))
        let sub = makeCategory(name: FinancePendingCategory.currentName, parentId: parent.id)
        try context.save()

        FinanceRepository(context: context).softDeleteOrphanPendingCategories()

        XCTAssertNotNil(orphan.deletedAt, "一级系统孤儿应被软删")
        XCTAssertNotNil(legacyOrphan.deletedAt, "legacy 一级孤儿应被软删")
        XCTAssertNil(userTop.deletedAt, "用户自建的同名一级不动")
        XCTAssertNil(sub.deletedAt, "正常二级待分类不动")
        XCTAssertNil(parent.deletedAt, "正常父级不动")
    }

    func test孤儿待分类清理_有交易引用的孤儿留置不动() async throws {
        let repo = FinanceRepository(context: context)
        let account = try repo.addAccount(name: "现金", type: .cash, initialBalance: 0)
        let orphan = makeCategory(name: FinancePendingCategory.currentName)
        orphan.isSystem = true
        let tx = Transaction(context: context)
        tx.id = UUID()
        tx.amount = NSDecimalNumber(decimal: 10)
        tx.type = TransactionType.expense.rawValue
        tx.category = orphan
        tx.account = account
        tx.date = Date()
        try context.save()

        repo.softDeleteOrphanPendingCategories()

        XCTAssertNil(orphan.deletedAt, "有真实交易引用的孤儿留置（动它等于丢账）")
    }

    // MARK: - 删除进回收站（2026-12-23 东林拍板：习惯 / 纪念日的删除整批进、整批恢复）

    /// 不过滤软删标记的行数：证明「还在库里」而不是「被物理删掉」
    private func rowCount(_ entityName: String, matching predicate: NSPredicate) throws -> Int {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = predicate
        return try context.count(for: request)
    }

    private func recycleBatch(_ id: UUID) throws -> RecycleBinBatch? {
        let request = NSFetchRequest<RecycleBinBatch>(entityName: "RecycleBinBatch")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func makeHabit(name: String = "阅读", sortOrder: Int16 = 0, folderID: UUID? = nil) -> Habit {
        let habit = Habit.create(in: context, name: name, icon: "book.fill", color: "#81708D",
                                 type: .checkIn, targetCount: 1, sortOrder: sortOrder)
        habit.folderID = folderID
        return habit
    }

    /// 最近 days 天每天一条已完成打卡（旧 → 新）；今天那条不写到未来
    @discardableResult
    private func seedCheckIns(for habit: Habit, days: Int) -> [UUID] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<days).reversed().compactMap { offset -> UUID? in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let record = HabitRecord.createCheckIn(in: context, habit: habit, isCompleted: true)
            record.date = offset == 0 ? min(Date(), day.addingTimeInterval(60)) : day.addingTimeInterval(60)
            record.createdAt = record.date
            return record.id
        }
    }

    private func restore(_ batchID: UUID, modules: [RecycleBinModule]) throws -> RecycleBinBatchRestoreResult {
        let entityNames = modules.flatMap { RecycleBinModule.entityNamesForRestore(module: $0) }
        let contents = try RecycleBinBatchContents(batchId: batchID, entityNames: entityNames, in: context)
        let result = RecycleBinService.restore(contents, by: RecycleBinRestoreDecision(contents), in: context)
        try context.save()
        return result
    }

    /// 删除习惯进回收站：本体与全部打卡记录（含没建关系的旧记录）同批次留在库里；
    /// 仓库、日历 / 周报取数、记忆长廊成就与高光、AI 长期记忆来源都不再返回它；提醒数据源已把它排除
    func test删除习惯_进回收站_各读取入口不再返回_提醒数据源已排除() async throws {
        let folderID = UUID()
        let habit = makeHabit(sortOrder: 7, folderID: folderID)
        let other = makeHabit(name: "冥想", sortOrder: 8)
        let recordIDs = seedCheckIns(for: habit, days: 30)
        XCTAssertEqual(recordIDs.count, 30)
        // 导入 / 旧记录可能只有 habitId、没建关系
        let legacy = HabitRecord.createCheckIn(in: context, habit: habit, isCompleted: true)
        legacy.habit = nil
        try context.save()
        let repo = HabitRepository(context: context)
        CoreDataTestSupport.retain(repo)
        repo.setup()
        XCTAssertEqual(repo.calculateStreakInfo(for: habit).value, 30)

        try repo.deleteHabit(habit)

        // 本体与记录都在库里，挂同一条回收站批次
        let batchID = try XCTUnwrap(habit.deletedBatchId, "删除习惯应进回收站批次")
        let byHabit = NSPredicate(format: "habitId == %@", habit.id as CVarArg)
        XCTAssertEqual(try rowCount("Habit", matching: NSPredicate(format: "id == %@", habit.id as CVarArg)), 1, "不再物理删除")
        XCTAssertEqual(try rowCount("HabitRecord", matching: byHabit), 31, "全部打卡记录随本体保留")
        XCTAssertEqual(try RecycleBinService.fetchBatchObjects(entityName: "Habit", batchId: batchID, in: context).count, 1)
        XCTAssertEqual(try RecycleBinService.fetchBatchObjects(entityName: "HabitRecord", batchId: batchID, in: context).count, 31,
                       "记录（含没建关系的）与本体同一批次")
        let batch = try XCTUnwrap(recycleBatch(batchID))
        XCTAssertEqual(batch.scope, "single")
        XCTAssertEqual(batch.moduleList, [RecycleBinModule.habit.rawValue])
        XCTAssertEqual(batch.summary, String(localized: "删除习惯 · 阅读"))

        // 仓库读取入口
        XCTAssertEqual(repo.activeHabits.map(\.id), [other.id])
        XCTAssertTrue(repo.pausedHabits.isEmpty)
        XCTAssertFalse(repo.fetchArchivedHabits().contains { $0.id == habit.id })
        XCTAssertFalse(repo.fetchAllHabitsForReview().contains { $0.id == habit.id })
        XCTAssertNil(repo.findHabit(by: habit.id))
        XCTAssertTrue(repo.getAllRecords(for: habit).isEmpty)
        XCTAssertEqual(repo.calculateStreakInfo(for: habit).value, 0)
        XCTAssertEqual(repo.calculateLifetimeTotal(for: habit), 0, "累计随记录一起从读取入口消失")
        // 提醒调度器 / 小组件 / 日历共用的数据源：已删习惯不在其中，滚动重排后它的提醒随之下线
        XCTAssertEqual(repo.getActiveHabits().map(\.id), [other.id])
        // 跨习惯入口（日历 / 周报 / 记忆长廊日索引）
        let since = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -40, to: Date()))
        XCTAssertFalse(repo.getRecords(from: since, to: Date().addingTimeInterval(86_400)).contains { $0.habitId == habit.id })
        XCTAssertFalse(try repo.tryAllRecordFacts().contains { $0.habitId == habit.id })
        // 回收站里的习惯不再接新记录
        XCTAssertFalse(try repo.toggleCheckIn(for: habit))
        XCTAssertThrowsError(try repo.addNumericRecord(for: habit, value: 1))
        XCTAssertEqual(try rowCount("HabitRecord", matching: byHabit), 31, "不新增记录")

        // 记忆长廊：成就快照与高光
        let snapshot = MemoryAchievementSnapshot(context: context)
        XCTAssertNil(snapshot.streaks[habit.id], "成就快照不含回收站里的习惯")
        XCTAssertFalse(HighlightDetector.detectStreakAchievements(context: context, achievements: snapshot)
            .contains { $0.data.title.contains("阅读") }, "不给已删习惯发连续打卡成就")
        // 全勤日：只剩「冥想」一个在用习惯，它今天已打卡 → 应判全勤；已删习惯不参与
        seedCheckIns(for: other, days: 1)
        try context.save()
        let today = Calendar.current.startOfDay(for: Date())
        let perfect = (HighlightDetector.detect(for: [today], context: context)[today] ?? [])
            .first { $0.category == .habitPerfect }
        XCTAssertEqual(perfect?.subtitle, "1 个习惯全部完成", "已删习惯不计入全勤判定")

        // AI 长期记忆的生活来源：不再被当作现有数据；删除被识别为「来源消失」
        let paging = HoloHabitContextSourcePaging(repository: repo)
        let page = try await paging.fetchContextSourcePage(after: nil, limit: 1_000, baseline: nil)
        let sourceIDs = Set(page.sources.map(\.sourceID))
        XCTAssertFalse(sourceIDs.contains(HoloLifeSourceKeys.habitKey(habit.id)))
        XCTAssertTrue(sourceIDs.contains(HoloLifeSourceKeys.habitKey(other.id)))
        XCTAssertFalse(recordIDs.contains { sourceIDs.contains(HoloLifeSourceKeys.habitCheckinKey($0)) })
        let checkinKey = HoloLifeSourceKeys.habitCheckinKey(try XCTUnwrap(recordIDs.last))
        let revisions = HoloLifeSourceObservation.currentRevisionDigests(
            sourceKeys: [HoloLifeSourceKeys.habitKey(habit.id), checkinKey], context: context)
        XCTAssertEqual(revisions[HoloLifeSourceKeys.habitKey(habit.id)], "deleted", "习惯删除要被识别为来源消失")
        XCTAssertEqual(revisions[checkinKey], "deleted", "它的打卡同样视同来源消失")
    }

    /// 整批恢复：记录条数与身份、连续天数、累计、排序、文件夹归属与删除前一致
    func test删除习惯_整批恢复_记录连续累计排序文件夹与删除前一致() async throws {
        let folderID = UUID()
        let habit = makeHabit(sortOrder: 7, folderID: folderID)
        let other = makeHabit(name: "冥想", sortOrder: 8)
        let recordIDs = seedCheckIns(for: habit, days: 30)
        try context.save()
        let repo = HabitRepository(context: context)
        CoreDataTestSupport.retain(repo)
        repo.setup()
        let streakBefore = repo.calculateStreakInfo(for: habit).value
        let totalBefore = repo.calculateLifetimeTotal(for: habit)
        let completedBefore = repo.calculatePeriodCompletionCount(for: habit, dateRange: nil)
        XCTAssertEqual(streakBefore, 30)
        XCTAssertEqual(completedBefore, 30)

        try repo.deleteHabit(habit)
        let batchID = try XCTUnwrap(habit.deletedBatchId)

        let contents = try RecycleBinBatchContents(
            batchId: batchID, entityNames: RecycleBinModule.habit.entityNames, in: context)
        let preview = try RecycleBinService.makePreview(contents, requestedEntityNames: nil, in: context)
        XCTAssertFalse(preview.hasConflicts)
        XCTAssertEqual(preview.restorableCount, 31, "预检：习惯 + 30 条打卡记录")
        let result = try restore(batchID, modules: [.habit])
        repo.loadActiveHabits()

        XCTAssertEqual(result.restored, 31, "预检说恢复几条、实际就恢复几条")
        XCTAssertEqual(result.linkedRestored, 0, "同批的记录与习惯互不重复计数")
        XCTAssertEqual(result.skippedConflicts, 0)
        XCTAssertNil(habit.deletedAt)
        XCTAssertNil(habit.deletedBatchId)
        XCTAssertEqual(Set(repo.getAllRecords(for: habit).map(\.id)), Set(recordIDs))
        XCTAssertEqual(repo.getAllRecords(for: habit).count, 30)
        XCTAssertEqual(repo.calculateStreakInfo(for: habit).value, streakBefore)
        XCTAssertEqual(repo.calculateLifetimeTotal(for: habit), totalBefore)
        XCTAssertEqual(repo.calculatePeriodCompletionCount(for: habit, dateRange: nil), completedBefore)
        XCTAssertEqual(habit.sortOrder, 7)
        XCTAssertEqual(habit.folderID, folderID)
        XCTAssertFalse(habit.isPaused)
        XCTAssertEqual(repo.activeHabits.map(\.id), [habit.id, other.id], "恢复后回到原来的排序位置")
        // 恢复后的习惯重新出现在 AI 生活来源里
        let page = try await HoloHabitContextSourcePaging(repository: repo)
            .fetchContextSourcePage(after: nil, limit: 1_000, baseline: nil)
        XCTAssertTrue(page.sources.contains { $0.sourceID == HoloLifeSourceKeys.habitKey(habit.id) })
    }

    /// 预检查出同名习惯（疑似重复）时只跳过根：打卡记录跟着留在回收站，不单独放出来成为无主记录
    func test回收站恢复_习惯疑似重复被跳过_打卡记录跟着留在回收站() throws {
        let repo = HabitRepository(context: context)
        CoreDataTestSupport.retain(repo)
        repo.setup()
        let habit = makeHabit(name: "阅读")
        seedCheckIns(for: habit, days: 3)
        try context.save()
        try repo.deleteHabit(habit)
        _ = makeHabit(name: "阅读")   // 删除之后又新建了同名习惯
        try context.save()
        let batchID = try XCTUnwrap(habit.deletedBatchId)

        let contents = try RecycleBinBatchContents(
            batchId: batchID, entityNames: RecycleBinModule.habit.entityNames, in: context)
        let preview = try RecycleBinService.makePreview(contents, requestedEntityNames: nil, in: context)
        XCTAssertEqual(preview.conflicts.map(\.id), [habit.id])
        XCTAssertEqual(preview.conflicts.first?.module, .habit)
        XCTAssertEqual(preview.restorableCount, 0, "随行打卡记录不单独恢复")

        // 默认跳过（冲突页按钮——这一幕一条都不会恢复，按钮写的是「全部跳过」）
        let skipped = RecycleBinService.restore(
            contents, by: RecycleBinRestoreDecision(contents, skipConflictIds: [habit.id]), in: context)
        try context.save()
        XCTAssertEqual(skipped.restored, 0)
        XCTAssertEqual(skipped.skippedConflicts, 1, "只数根那一处重复，不把随行记录算成重复")
        XCTAssertNotNil(habit.deletedAt)
        XCTAssertEqual(try RecycleBinService.fetchBatchObjects(entityName: "HabitRecord", batchId: batchID, in: context).count, 3,
                       "打卡记录跟着留在回收站")
        // 结果提示走真实链路：不再说「已恢复 0 条」，写明原因（来自冲突明细）与数据去向
        let notice = RecycleBinRestoreNotice.message(
            restored: skipped.restored, linkedRestored: skipped.linkedRestored,
            skippedConflicts: skipped.skippedConflicts, conflicts: preview.conflicts, skipIds: [habit.id])
        XCTAssertEqual(notice, "没有恢复任何，1 条已跳过：已存在同名习惯（仍留在最近删除，到期后清除）")

        // 冲突页勾选「仍然恢复」= 跳过名单清空：整组一起回来
        let forced = RecycleBinService.restore(contents, by: RecycleBinRestoreDecision(contents), in: context)
        try context.save()
        XCTAssertEqual(forced.restored, 4)
        XCTAssertNil(habit.deletedAt)
    }

    /// 恢复结果的提示如实：区分「已恢复多少」与「多少条因为什么被跳过」，全部跳过时不再说「已恢复 0 条」；
    /// 原因取自冲突明细，勾了「仍然恢复」的不算跳过，多种原因混在一起时用通用说法
    func test回收站恢复提示_区分已恢复与因原因跳过及去向() {
        let habitID = UUID()
        let sameName = RestoreConflictItem(id: habitID, module: .habit, title: "阅读", detail: "习惯 · 打卡型", existingDetail: "已存在同名习惯")
        let taskID = UUID()
        let sameTask = RestoreConflictItem(id: taskID, module: .task, title: "买牛奶", detail: "无截止日", existingDetail: "已存在同名同截止日的任务")

        // 全部跳过（删了习惯又新建了一个同名的）
        XCTAssertEqual(
            RecycleBinRestoreNotice.message(restored: 0, linkedRestored: 0, skippedConflicts: 1, conflicts: [sameName], skipIds: [habitID]),
            "没有恢复任何，1 条已跳过：已存在同名习惯（仍留在最近删除，到期后清除）")
        // 部分跳过
        XCTAssertEqual(
            RecycleBinRestoreNotice.message(restored: 5, linkedRestored: 0, skippedConflicts: 1, conflicts: [sameName], skipIds: [habitID]),
            "已恢复 5 条，1 条已跳过：已存在同名习惯（仍留在最近删除，到期后清除）")
        // 没有跳过时不带跳过字样，连带恢复照旧接在后面
        XCTAssertEqual(
            RecycleBinRestoreNotice.message(restored: 7, linkedRestored: 2, skippedConflicts: 0, conflicts: [sameName], skipIds: []),
            "已恢复 7 条，连带恢复 2 条关联数据")
        // 多种原因混在一起：给通用说法
        XCTAssertEqual(
            RecycleBinRestoreNotice.message(restored: 0, linkedRestored: 0, skippedConflicts: 2, conflicts: [sameName, sameTask], skipIds: [habitID, taskID]),
            "没有恢复任何，2 条已跳过：与现有数据重复（仍留在最近删除，到期后清除）")
    }

    /// 回收站里的习惯不接新记录、不改状态：补卡（可补日列表与写入）、恢复暂停、归档都不生效；
    /// 整批恢复后仍是删除前的样子
    func test回收站里的习惯_不接补卡_恢复暂停与归档都不生效() throws {
        let repo = HabitRepository(context: context)
        CoreDataTestSupport.retain(repo)
        repo.setup()
        let plain = makeHabit(name: "冥想")
        seedCheckIns(for: plain, days: 2)
        let paused = makeHabit(name: "午休")
        try context.save()
        try repo.pauseHabit(paused)
        try repo.deleteHabit(plain)
        try repo.deleteHabit(paused)
        let byPlain = NSPredicate(format: "habitId == %@", plain.id as CVarArg)
        XCTAssertEqual(try rowCount("HabitRecord", matching: byPlain), 2)

        // 补卡：可补日与已补录日都是空；写入被拒（在额度判断之前，不扣补卡次数、不新增记录）
        XCTAssertTrue(repo.retroactiveEligibleDays(for: plain).isEmpty)
        XCTAssertTrue(repo.retroactiveDaysInWindow(for: plain).isEmpty)
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: Date())))
        guard case .invalidDate = try repo.retroactiveCheckIn(for: plain, on: yesterday, value: 1) else {
            return XCTFail("回收站里的习惯不应接受补卡")
        }
        XCTAssertEqual(try rowCount("HabitRecord", matching: byPlain), 2, "不新增记录")

        // 恢复暂停 / 归档：按编号也够不到它，状态与删除前一致
        try repo.resumeHabitById(paused.id)
        XCTAssertTrue(paused.isPaused, "回收站里的习惯不应被恢复暂停")
        try repo.archiveHabitById(plain.id)
        XCTAssertFalse(plain.isArchived, "回收站里的习惯不应被归档")
        XCTAssertNotNil(plain.deletedAt)
        XCTAssertNotNil(paused.deletedAt)

        // 整批恢复后：一个回到今天列表（未归档），一个仍在暂停区
        for deleted in [plain, paused] {
            let contents = try RecycleBinBatchContents(
                batchId: try XCTUnwrap(deleted.deletedBatchId), entityNames: RecycleBinModule.habit.entityNames, in: context)
            _ = RecycleBinService.restore(contents, by: RecycleBinRestoreDecision(contents), in: context)
        }
        try context.save()
        repo.loadActiveHabits()
        XCTAssertEqual(repo.activeHabits.map(\.id), [plain.id])
        XCTAssertEqual(repo.pausedHabits.map(\.id), [paused.id], "恢复出来的仍是删除前的暂停态")
        XCTAssertFalse(plain.isArchived)
    }

    /// 旧版软删标记（任务 / 标签的 deletedFlag、想法的 isSoftDeleted）随统一标记一起清除，
    /// 否则恢复回来的对象会被仍读旧字段的入口继续判成「已删除」
    func test回收站恢复_旧版软删标记随统一标记清除() throws {
        let batch = RecycleBinBatch.makeSingleItem(modules: [RecycleBinBatch.ModuleCode.task], summary: "t", in: context)
        let thought = Thought(context: context)
        thought.id = UUID()
        thought.content = "一条想法"
        thought.createdAt = Date()
        thought.updatedAt = Date()
        thought.organizedStatus = "disabled"
        thought.isSoftDeleted = true
        thought.markDeleted(batchId: batch.id)
        let tag = TodoTag(context: context)
        tag.id = UUID()
        tag.name = "标签"
        tag.color = "#000000"
        tag.createdAt = Date()
        tag.deletedFlag = true
        tag.markDeleted(batchId: batch.id)
        let task = TodoTask.create(in: context, title: "任务")
        task.deletedFlag = true
        task.markDeleted(batchId: batch.id)
        try context.save()

        let contents = try RecycleBinBatchContents(
            batchId: batch.id, entityNames: ["Thought", "TodoTask", "TodoTag"], in: context)
        let result = RecycleBinService.restore(contents, by: RecycleBinRestoreDecision(contents), in: context)
        try context.save()

        XCTAssertEqual(result.restored, 3)
        XCTAssertFalse(thought.isSoftDeleted)
        XCTAssertFalse(tag.deletedFlag)
        XCTAssertFalse(task.deletedFlag)
        XCTAssertNil(thought.deletedAt)
    }

    // MARK: 纪念日

    private func makeAnniversary(title: String) -> Anniversary {
        Anniversary.create(in: context, title: title, date: Date(timeIntervalSince1970: 1_700_000_000),
                           type: .anniversary, repeatYearly: true, reminderEnabled: true, reminderDaysBefore: 1)
    }

    /// 删除纪念日进回收站（此前是无批次软删，回收站里看不到）；恢复后置顶 / 提醒配置 / 年轮原样回来
    func test删除纪念日_进回收站_恢复后年轮与提醒配置完整() async throws {
        let item = makeAnniversary(title: "在一起")
        item.isPinned = true
        try context.save()
        let rings = AnniversaryRingStore(context: context)
        try rings.upsertRing(anniversaryId: item.id, cycleIndex: 1, text: "第一年", photoData: nil)
        try rings.upsertRing(anniversaryId: item.id, cycleIndex: 2, text: "第二年", photoData: Data([1, 2, 3]))
        let repo = AnniversaryRepository(context: context)
        CoreDataTestSupport.retain(repo, rings)
        repo.loadActiveAnniversaries()

        try await repo.softDeleteAnniversary(item)

        let batchID = try XCTUnwrap(item.deletedBatchId, "删除纪念日应进回收站批次")
        XCTAssertTrue(item.isSoftDeleted)
        XCTAssertTrue(repo.allAnniversaries().isEmpty)
        XCTAssertNil(repo.anniversary(by: item.id))
        XCTAssertEqual(rings.rings(for: item.id).count, 2, "在回收站期间年轮不动")
        XCTAssertEqual(try recycleBatch(batchID)?.moduleList, [RecycleBinModule.anniversary.rawValue])
        XCTAssertEqual(try recycleBatch(batchID)?.summary, String(localized: "删除纪念日 · 在一起"))

        let result = try restore(batchID, modules: [.anniversary])
        repo.loadActiveAnniversaries()

        XCTAssertEqual(result.restored, 1)
        XCTAssertEqual(result.restoredAnniversaryIDs, [item.id], "恢复的纪念日要重排提醒与里程碑通知")
        XCTAssertNil(item.deletedAt)
        XCTAssertFalse(item.isSoftDeleted, "旧标记不清掉的话，详情页仍会把它当已删除并自动关闭")
        XCTAssertEqual(repo.sortedForDisplay.map(\.id), [item.id])
        XCTAssertTrue(item.isPinned)
        XCTAssertTrue(item.reminderEnabled)
        XCTAssertEqual(item.reminderDaysBefore, 1)
        XCTAssertTrue(item.repeatYearly)
        XCTAssertEqual(rings.rings(for: item.id).map(\.text), ["第一年", "第二年"])
    }

    /// 「删除纪念日及 N 条关联任务」：纪念日与关联任务同一次保存进同一批次，恢复时一并回来
    func test删除纪念日_关联任务可同批次进回收站_恢复时一并回来() async throws {
        let item = makeAnniversary(title: "在一起")
        let open = TodoTask.create(in: context, title: "在一起 就是今天", isAllDay: true)
        open.sourceAnniversaryId = item.id
        let done = TodoTask.create(in: context, title: "去年纪念日的任务", isAllDay: true)
        done.completed = true
        done.sourceAnniversaryId = item.id
        let unrelated = TodoTask.create(in: context, title: "无关任务")
        try context.save()
        let repo = AnniversaryRepository(context: context)
        CoreDataTestSupport.retain(repo)

        // 仅删除纪念日：关联任务原样保留
        try await repo.softDeleteAnniversary(item)
        let firstBatchID = try XCTUnwrap(item.deletedBatchId)
        XCTAssertEqual(try recycleBatch(firstBatchID)?.moduleList, [RecycleBinModule.anniversary.rawValue])
        XCTAssertNil(open.deletedAt)
        XCTAssertNil(done.deletedAt)
        _ = try restore(firstBatchID, modules: [.anniversary])

        // 连同关联任务：同一次保存、同一批次
        try await repo.softDeleteAnniversary(item, deletingLinkedTasks: true)
        let batchID = try XCTUnwrap(item.deletedBatchId)
        XCTAssertEqual(try recycleBatch(batchID)?.moduleList, ["anniversary", "task"])
        for task in [open, done] {
            XCTAssertEqual(task.deletedAt, item.deletedAt, "纪念日与关联任务同一时刻进回收站")
            XCTAssertEqual(task.deletedBatchId, batchID, "且在同一批次")
            XCTAssertTrue(task.deletedFlag)
            XCTAssertEqual(task.sourceAnniversaryId, item.id, "来源关系保留")
        }
        XCTAssertNil(unrelated.deletedAt, "与纪念日无关的任务不动")

        let result = try restore(batchID, modules: [.anniversary, .task])

        XCTAssertEqual(result.restored, 3, "纪念日 + 2 条关联任务")
        XCTAssertEqual(Set(result.restoredTaskIDs), [open.id, done.id], "恢复的任务要重排提醒")
        XCTAssertNil(item.deletedAt)
        XCTAssertNil(open.deletedAt)
        XCTAssertNil(done.deletedAt)
        XCTAssertFalse(open.deletedFlag)
        XCTAssertFalse(done.deletedFlag)
        XCTAssertTrue(done.completed, "任务自身的完成状态不被恢复改动")
        XCTAssertEqual(open.sourceAnniversaryId, item.id)
    }

    /// 回收站物理清除（30 天到期 / 立即清除 / 清空最近删除）时，年轮随纪念日一起删；在用纪念日的年轮不动
    func test回收站物理清除_纪念日连同年轮一起清掉() async throws {
        let trashed = makeAnniversary(title: "已删除的纪念日")
        let alive = makeAnniversary(title: "在用的纪念日")
        try context.save()
        let rings = AnniversaryRingStore(context: context)
        try rings.upsertRing(anniversaryId: trashed.id, cycleIndex: 1, text: "随纪念日清除", photoData: nil)
        try rings.upsertRing(anniversaryId: alive.id, cycleIndex: 1, text: "保留", photoData: nil)
        let repo = AnniversaryRepository(context: context)
        CoreDataTestSupport.retain(repo, rings)
        try await repo.softDeleteAnniversary(trashed)
        let batchID = try XCTUnwrap(trashed.deletedBatchId)
        // 物理删除并保存后不能再碰这个对象的属性：行已不在库里，读非可选的 id 会直接崩
        //（与线上「ForEach 读已删托管对象的 .id」同一族），先把编号取出来
        let trashedID = trashed.id
        let aliveID = alive.id

        let plan = try RecycleBinService.purgeObjects(matching: .inBatch(batchID), in: context)

        XCTAssertEqual(plan.count, 1)
        XCTAssertEqual(try rowCount("Anniversary", matching: NSPredicate(format: "id == %@", trashedID as CVarArg)), 0)
        XCTAssertEqual(rings.rings(for: trashedID).count, 0, "年轮随纪念日物理清除，不留孤儿行")
        XCTAssertEqual(rings.rings(for: aliveID).map(\.text), ["保留"])
        XCTAssertNotNil(try recycleBatch(batchID), "空批次行由调用方回收，核心只删数据")
    }

    // MARK: 通用「带批次软删」入口

    /// 仓库层建批次用的模块码常量与服务层的回收站模块枚举一一对应（仓库层够不到服务层，只能各写一份）
    func test回收站模块码_仓库层常量与服务层枚举一致() {
        XCTAssertEqual(RecycleBinBatch.ModuleCode.habit, RecycleBinModule.habit.rawValue)
        XCTAssertEqual(RecycleBinBatch.ModuleCode.task, RecycleBinModule.task.rawValue)
        XCTAssertEqual(RecycleBinBatch.ModuleCode.anniversary, RecycleBinModule.anniversary.rawValue)
        XCTAssertEqual(RecycleBinBatch.ModuleCode.goal, RecycleBinModule.goal.rawValue)
    }

    /// 通用入口把一批对象挂到同一条 single 批次（模块码按字典序）；既有单条批次工厂行为不变
    func test带批次软删_对象同批次_既有单条批次工厂行为不变() throws {
        let task = TodoTask.create(in: context, title: "买牛奶")
        let log = GoalMetricLog(context: context)
        log.id = UUID()
        log.goalId = UUID()
        log.date = Date()
        log.value = 3
        log.createdAt = Date()
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let batch = RecycleBinService.softDeleteWithBatch(
            [task, log], modules: [.task, .goal], summary: "一次删除", in: context, now: now)

        XCTAssertEqual(batch.scope, "single")
        XCTAssertEqual(batch.moduleList, ["goal", "task"])
        XCTAssertEqual(batch.createdAt, now)
        XCTAssertEqual(batch.summary, "一次删除")
        let deleted: [SoftDeletable] = [task, log]
        for object in deleted {
            XCTAssertEqual(object.deletedBatchId, batch.id)
            XCTAssertEqual(object.deletedAt, now)
        }

        let single = RecycleBinService.makeSingleItemBatch(
            module: .task, summary: "删除任务 · 买牛奶", context: context, now: now)
        XCTAssertEqual(single.scope, "single")
        XCTAssertEqual(single.modules, RecycleBinModule.task.rawValue)
        XCTAssertEqual(single.createdAt, now)
    }
}
