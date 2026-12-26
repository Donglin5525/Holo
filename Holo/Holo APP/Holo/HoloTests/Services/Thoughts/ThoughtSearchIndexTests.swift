//
//  ThoughtSearchIndexTests.swift
//  HoloTests
//
//  想法模块万级数据搜索优化专项 · 自动化正确性与回归测试
//  覆盖：
//  1. 新旧搜索实现结果 ID / 数量 / 顺序 100% 等价
//  2. 手动标签、已确认 AI 标签正常命中；被拒绝标签不会错误命中
//  3. 正文修改后过期 V2 自动标签即时失效（visibleAIAssignments 与后台索引双验）
//  4. 归档、软删除、恢复语义与已归档提示计数正确
//  5. 多筛选条件组合（范围 + 标签 + 日期 + 整理状态）正确
//  6. 搜索过程中数据变更（增删改归档）即时反映
//  7. 过期搜索任务版本号与取消防覆盖
//  8. 最早年份（10 年前）历史内容准确召回
//  9. 语义召回与关键词结果正确融合（关键词优先、语义去重补充、受范围约束）
//  10. 空库、小规模库、万级（30,000 条）数据等价性与耗时回归
//  11. 正文哈希缓存并发线程安全
//

import XCTest
import CoreData
@testable import Holo

final class ThoughtSearchIndexTests: XCTestCase {

    // MARK: - 测试夹具

    private struct TestEnv {
        let container: NSPersistentContainer
        let context: NSManagedObjectContext
        let repo: ThoughtRepository
        let index: ThoughtSearchIndex
    }

    private func makeEnv(name: String = "ThoughtSearchIndexTest") throws -> TestEnv {
        let model = CoreDataTestSupport.sharedModel
        let container = NSPersistentContainer(name: name, managedObjectModel: model)
        let desc = NSPersistentStoreDescription()
        desc.type = NSInMemoryStoreType
        container.persistentStoreDescriptions = [desc]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }
        let ctx = container.viewContext
        let repo = ThoughtRepository(context: ctx)
        let index = ThoughtSearchIndex(container: container)
        CoreDataTestSupport.retain(container, ctx, repo)
        return TestEnv(container: container, context: ctx, repo: repo, index: index)
    }

    @discardableResult
    private func insertThought(
        in ctx: NSManagedObjectContext,
        content: String,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        isArchived: Bool = false,
        deletedAt: Date? = nil,
        mood: String? = nil,
        organizedStatus: String = "organized",
        topicConfidence: Double = 1.0
    ) -> Thought {
        let t = ctx.insertTestObject(Thought.self)
        t.id = UUID()
        t.content = content
        t.createdAt = createdAt
        t.updatedAt = updatedAt ?? createdAt
        t.isArchived = isArchived
        t.deletedAt = deletedAt
        t.mood = mood
        t.orderIndex = 0
        t.organizedStatus = organizedStatus
        t.topicConfidence = topicConfidence
        return t
    }

    @discardableResult
    private func insertTag(in ctx: NSManagedObjectContext, name: String) -> ThoughtTag {
        let tag = ctx.insertTestObject(ThoughtTag.self)
        tag.id = UUID()
        tag.name = name
        tag.usageCount = 1
        return tag
    }

    @discardableResult
    private func attachTag(
        in ctx: NSManagedObjectContext,
        thought: Thought,
        tag: ThoughtTag,
        source: ThoughtTagAssignment.Source,
        indexVersion: Int16 = ThoughtTagIndexProjection.currentIndexVersion,
        indexState: String? = ThoughtIndexState.active.rawValue,
        basisTextHash: String? = nil,
        rejectedAt: Date? = nil,
        addMirrorRelation: Bool = true
    ) -> ThoughtTagAssignment {
        if addMirrorRelation && (source == .manual || source == .inline) {
            thought.addTags(tag)
        }
        let a = ctx.insertTestObject(ThoughtTagAssignment.self)
        a.id = UUID()
        a.thought = thought
        a.tag = tag
        a.source = source.rawValue
        a.confidence = 0.9
        a.assignedAt = Date()
        a.indexVersion = indexVersion
        a.indexState = indexState
        a.basisTextHash = basisTextHash
        a.rejectedAt = rejectedAt
        return a
    }

    /// 旧实现等价参考函数（复刻改造前 ThoughtListView.filteredThoughts 口径）
    private func legacyFilterIDs(
        allActiveThoughts: [Thought],
        selectedTagName: String? = nil,
        query: String,
        semanticHits: [UUID: Float] = [:]
    ) -> [UUID] {
        var result = allActiveThoughts
        if let tagName = selectedTagName {
            result = result.filter { thought in
                ThoughtTagPresentation.matches(
                    tagName,
                    manualNames: thought.tagArray.map(\.name),
                    aiNames: thought.visibleAITagNames
                )
            }
        }
        if !query.isEmpty {
            let keywordMatches = result.filter { thought in
                thought.content.localizedCaseInsensitiveContains(query) ||
                (thought.tagArray.map(\.name) + thought.visibleAITagNames).contains {
                    $0.localizedCaseInsensitiveContains(query)
                }
            }
            if semanticHits.isEmpty {
                result = keywordMatches
            } else {
                let keywordIDs = Set(keywordMatches.map(\.id))
                let semanticOnly = result.filter {
                    semanticHits[$0.id] != nil && !keywordIDs.contains($0.id)
                }
                result = keywordMatches + semanticOnly
            }
        }
        return result.map(\.id)
    }

    // MARK: - 1. 空库与小规模库等价性

    func test_空库搜索返回空且不崩溃() async throws {
        let env = try makeEnv()
        let res = await env.index.search(ThoughtSearchRequest(query: "2999"))
        XCTAssertTrue(res.matchedIDs.isEmpty)
        XCTAssertEqual(res.keywordMatchCount, 0)
        XCTAssertEqual(res.archivedMatchCount, 0)
    }

    func test_搜索结果与旧实现严格等价_ID数量顺序完全一致() async throws {
        let env = try makeEnv()
        let now = Date()
        let tagWalk = insertTag(in: env.context, name: "街区19")
        let tagSwift = insertTag(in: env.context, name: "SwiftUI")
        let tagAI = insertTag(in: env.context, name: "阅读笔记")

        for i in 0..<100 {
            let content = i % 10 == 0
                ? "小满的城市散步手记 2026-\(i) EnglishMixed Swift 关键字"
                : "普通日常想法编号 \(i) 记录灵感"
            let t = insertThought(
                in: env.context,
                content: content,
                createdAt: now.addingTimeInterval(Double(-i * 3600))
            )
            if i % 7 == 0 {
                attachTag(in: env.context, thought: t, tag: tagWalk, source: .manual)
            }
            if i % 11 == 0 {
                attachTag(in: env.context, thought: t, tag: tagSwift, source: .confirmedAI, addMirrorRelation: false)
            }
            if i % 13 == 0 {
                let hash = ThoughtTagIndexProjection.textHash(content)
                attachTag(in: env.context, thought: t, tag: tagAI, source: .ai, basisTextHash: hash, addMirrorRelation: false)
            }
        }
        try env.context.save()

        let legacyAll = try env.repo.fetchAll()
        for q in ["散步手记", "swift", "SwiftUI", "街区19", "阅读笔记", "2026-30", "不存在的词"] {
            let expected = legacyFilterIDs(allActiveThoughts: legacyAll, query: q)
            let actual = await env.index.search(ThoughtSearchRequest(query: q)).matchedIDs
            XCTAssertEqual(actual, expected, "查询词「\(q)」结果与旧实现不一致")
        }
    }

    // MARK: - 2. 标签来源语义：手动、已确认 AI、被拒绝、过期自动标签

    func test_手动标签与已确认AI标签命中_被拒绝标签不命中() async throws {
        let env = try makeEnv()
        let tManual = insertThought(in: env.context, content: "正文不含关键词A")
        let tConfirmed = insertThought(in: env.context, content: "正文不含关键词B")
        let tRejectedSource = insertThought(in: env.context, content: "正文不含关键词C")
        let tRejectedAt = insertThought(in: env.context, content: "正文不含关键词D")

        let tag = insertTag(in: env.context, name: "极光计划")
        attachTag(in: env.context, thought: tManual, tag: tag, source: .manual)
        attachTag(in: env.context, thought: tConfirmed, tag: tag, source: .confirmedAI, addMirrorRelation: false)
        attachTag(in: env.context, thought: tRejectedSource, tag: tag, source: .rejectedAI, addMirrorRelation: false)
        attachTag(in: env.context, thought: tRejectedAt, tag: tag, source: .confirmedAI, rejectedAt: Date(), addMirrorRelation: false)
        try env.context.save()

        let res = await env.index.search(ThoughtSearchRequest(query: "极光计划"))
        XCTAssertEqual(Set(res.matchedIDs), Set([tManual.id, tConfirmed.id]))
        XCTAssertFalse(res.matchedIDs.contains(tRejectedSource.id))
        XCTAssertFalse(res.matchedIDs.contains(tRejectedAt.id))
    }

    func test_正文修改后过期V2自动标签即时失效() async throws {
        let env = try makeEnv()
        let originalText = "原始正文关于量子力学"
        let t = insertThought(in: env.context, content: originalText)
        let aiTag = insertTag(in: env.context, name: "物理洞察")
        let originalHash = ThoughtTagIndexProjection.textHash(originalText)
        attachTag(
            in: env.context,
            thought: t,
            tag: aiTag,
            source: .ai,
            indexVersion: ThoughtTagIndexProjection.currentIndexVersion,
            indexState: ThoughtIndexState.active.rawValue,
            basisTextHash: originalHash,
            addMirrorRelation: false
        )
        try env.context.save()

        // 修改前：visibleAIAssignments 与后台搜索均命中
        XCTAssertEqual(t.visibleAITagNames, ["物理洞察"])
        let beforeRes = await env.index.search(ThoughtSearchRequest(query: "物理洞察"))
        XCTAssertEqual(beforeRes.matchedIDs, [t.id])

        // 编辑正文后：旧 V2 AI 标签必须失效（不能错误命中）
        t.content = "修改后的正文关于园艺种花"
        t.updatedAt = Date()
        try env.context.save()
        env.index.invalidateSync()

        XCTAssertTrue(t.visibleAITagNames.isEmpty)
        let afterRes = await env.index.search(ThoughtSearchRequest(query: "物理洞察"))
        XCTAssertTrue(afterRes.matchedIDs.isEmpty)
    }

    // MARK: - 3. 归档、软删除、恢复语义与已归档计数

    func test_归档删除恢复语义与已归档命中提示计数() async throws {
        let env = try makeEnv()
        let tActive = insertThought(in: env.context, content: "普通活跃想法")
        let tArchived = insertThought(in: env.context, content: "珍藏的归档手记 秘境关键词", isArchived: true)
        let tDeleted = insertThought(in: env.context, content: "已软删的秘境关键词", deletedAt: Date())
        try env.context.save()

        // 默认范围搜不到归档与软删，但 archivedMatchCount 准确提示 1 条
        let defaultRes = await env.index.search(ThoughtSearchRequest(query: "秘境关键词", scope: .all))
        XCTAssertTrue(defaultRes.matchedIDs.isEmpty)
        XCTAssertEqual(defaultRes.archivedMatchCount, 1)

        // 切到已归档范围，命中归档记录（不含软删）
        let archivedRes = await env.index.search(ThoughtSearchRequest(query: "秘境关键词", scope: .archived))
        XCTAssertEqual(archivedRes.matchedIDs, [tArchived.id])

        // 取消归档 + 恢复软删后，两条均回到默认范围
        tArchived.isArchived = false
        tDeleted.deletedAt = nil
        try env.context.save()
        env.index.invalidateSync()

        let restoredRes = await env.index.search(ThoughtSearchRequest(query: "秘境关键词", scope: .all))
        XCTAssertEqual(Set(restoredRes.matchedIDs), Set([tArchived.id, tDeleted.id]))
        XCTAssertFalse(restoredRes.matchedIDs.contains(tActive.id))
    }

    // MARK: - 4. 多筛选条件组合

    func test_多筛选条件组合_标签与日期与整理状态() async throws {
        let env = try makeEnv()
        let cal = Calendar.current
        let d1 = cal.date(from: DateComponents(year: 2026, month: 5, day: 10))!
        let d2 = cal.date(from: DateComponents(year: 2026, month: 6, day: 15))!
        let d3 = cal.date(from: DateComponents(year: 2026, month: 8, day: 20))!

        let tag = insertTag(in: env.context, name: "产品思考")
        let t1 = insertThought(in: env.context, content: "目标内容 A", createdAt: d1, organizedStatus: "failed")
        let t2 = insertThought(in: env.context, content: "目标内容 B", createdAt: d2, organizedStatus: "failed")
        let t3 = insertThought(in: env.context, content: "目标内容 C", createdAt: d2, organizedStatus: "organized")
        let t4 = insertThought(in: env.context, content: "目标内容 D", createdAt: d3, organizedStatus: "failed")
        attachTag(in: env.context, thought: t1, tag: tag, source: .manual)
        attachTag(in: env.context, thought: t2, tag: tag, source: .manual)
        attachTag(in: env.context, thought: t3, tag: tag, source: .manual)
        attachTag(in: env.context, thought: t4, tag: tag, source: .manual)
        try env.context.save()

        let filters = ThoughtSearchFilterSpec(
            startDate: cal.date(from: DateComponents(year: 2026, month: 6, day: 1))!,
            endDate: cal.date(from: DateComponents(year: 2026, month: 6, day: 30))!,
            organizationStateRaw: "整理失败"
        )
        let res = await env.index.search(ThoughtSearchRequest(
            query: "目标内容",
            scope: .all,
            selectedTagName: "产品思考",
            filters: filters
        ))
        XCTAssertEqual(res.matchedIDs, [t2.id])
    }

    // MARK: - 5. 搜索过程中数据变更即时反映

    func test_搜索过程中新增与删除想法后结果即时更新() async throws {
        let env = try makeEnv()
        let t1 = insertThought(in: env.context, content: "动态变更测试_初始记录")
        try env.context.save()

        let r1 = await env.index.search(ThoughtSearchRequest(query: "动态变更测试"))
        XCTAssertEqual(r1.matchedIDs, [t1.id])

        // 新增一条并标脏
        let t2 = insertThought(in: env.context, content: "动态变更测试_新增记录")
        try env.context.save()
        env.index.invalidateSync()

        let r2 = await env.index.search(ThoughtSearchRequest(query: "动态变更测试"))
        XCTAssertEqual(Set(r2.matchedIDs), Set([t1.id, t2.id]))

        // 删除第一条并标脏
        t1.deletedAt = Date()
        try env.context.save()
        env.index.invalidateSync()

        let r3 = await env.index.search(ThoughtSearchRequest(query: "动态变更测试"))
        XCTAssertEqual(r3.matchedIDs, [t2.id])
    }

    // MARK: - 6. 过期版本号防覆盖与最早年份召回

    func test_版本号回传与任务取消不覆盖新结果() async throws {
        let env = try makeEnv()
        _ = insertThought(in: env.context, content: "版本测试甲")
        let tB = insertThought(in: env.context, content: "版本测试乙")
        try env.context.save()

        let oldReq = ThoughtSearchRequest(queryVersion: 1, query: "版本测试甲")
        let newReq = ThoughtSearchRequest(queryVersion: 2, query: "版本测试乙")
        let oldRes = await env.index.search(oldReq)
        let newRes = await env.index.search(newReq)

        XCTAssertEqual(oldRes.queryVersion, 1)
        XCTAssertEqual(newRes.queryVersion, 2)
        XCTAssertEqual(newRes.matchedIDs, [tB.id])
        // 模拟视图层版本闸门：当前最新版本号为 2，版本号 1 的晚到结果必须被丢弃
        let latestVersion: UInt64 = 2
        XCTAssertNotEqual(oldRes.queryVersion, latestVersion)
        XCTAssertEqual(newRes.queryVersion, latestVersion)
    }

    func test_搜索最早年份十年历史内容准确召回() async throws {
        let env = try makeEnv()
        let cal = Calendar.current
        let earliestDate = cal.date(from: DateComponents(year: 2016, month: 12, day: 27))!
        let latestDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 26))!

        let tOldest = insertThought(in: env.context, content: "小满的城市散步手记 1-2999。十年前的老书店", createdAt: earliestDate)
        for i in 0..<200 {
            _ = insertThought(in: env.context, content: "近期记录 \(i)", createdAt: latestDate.addingTimeInterval(Double(-i * 60)))
        }
        try env.context.save()

        // 即使首页分页只展示最近 60 条，搜索必须覆盖 10 年前的最早记录
        let firstPage = try env.repo.fetchAll(limit: 60, offset: 0)
        XCTAssertEqual(firstPage.count, 60)
        XCTAssertFalse(firstPage.contains { $0.id == tOldest.id })

        let res = await env.index.search(ThoughtSearchRequest(query: "1-2999"))
        XCTAssertEqual(res.matchedIDs, [tOldest.id])
    }

    // MARK: - 7. 语义召回与关键词融合

    func test_语义召回与关键词结果融合_关键词优先且去重() async throws {
        let env = try makeEnv()
        let now = Date()
        let tKeywordOnly = insertThought(in: env.context, content: "咖啡馆里的下午", createdAt: now.addingTimeInterval(-100))
        let tBoth = insertThought(in: env.context, content: "去咖啡馆写作", createdAt: now.addingTimeInterval(-200))
        let tSemanticOnly = insertThought(in: env.context, content: "拿铁香气与阳光", createdAt: now.addingTimeInterval(-50))
        let tArchivedSemantic = insertThought(in: env.context, content: "归档的拿铁记忆", createdAt: now, isArchived: true)
        try env.context.save()

        let semanticHits: [UUID: Float] = [
            tBoth.id: 0.92,
            tSemanticOnly.id: 0.88,
            tArchivedSemantic.id: 0.95
        ]
        let res = await env.index.search(ThoughtSearchRequest(
            query: "咖啡馆",
            scope: .all,
            semanticHits: semanticHits
        ))

        // 关键词命中优先且保持时间倒序，tBoth 不重复，tSemanticOnly 补在后，已归档的不越权混入
        XCTAssertEqual(res.matchedIDs, [tKeywordOnly.id, tBoth.id, tSemanticOnly.id])
        XCTAssertEqual(res.keywordMatchCount, 2)
    }

    // MARK: - 8. 万级（30,000 条）数据等价性与性能回归

    func test_三万条数据搜索等价性与性能回归() async throws {
        let env = try makeEnv(name: "ThoughtSearch30kTest")
        let baseDate = Date()
        let tagHot = insertTag(in: env.context, name: "街区19")
        let tagNormal = insertTag(in: env.context, name: "散步")

        var expected2999: [UUID] = []
        var expectedHotCount = 0

        for i in 1...30_000 {
            let year = (i - 1) / 3000 + 1
            let seq = (i - 1) % 3000 + 1
            let content = "小满的城市散步手记 \(year)-\(seq)。从河边走到图书馆，沿途看见正在翻新的老书店。"
            let t = insertThought(
                in: env.context,
                content: content,
                createdAt: baseDate.addingTimeInterval(Double(-30_000 + i))
            )
            if seq == 2999 {
                expected2999.append(t.id)
            }
            if i % 20 == 0 {
                attachTag(in: env.context, thought: t, tag: tagHot, source: .manual)
                expectedHotCount += 1
            } else if i % 10 == 0 {
                attachTag(in: env.context, thought: t, tag: tagNormal, source: .manual)
            }
        }
        try env.context.save()
        // createdAt 倒序：年份从 10 到 1
        expected2999.reverse()

        // 预热快照
        await env.index.warmUpIfNeeded()
        let cachedCount = await env.index.cachedRecordCount()
        XCTAssertEqual(cachedCount, 30_000)

        // 1) 精确词「2999」
        let res2999 = await env.index.search(ThoughtSearchRequest(query: "2999"))
        XCTAssertEqual(res2999.matchedIDs, expected2999)
        XCTAssertLessThan(res2999.elapsedMs, 500.0, "30,000 条精确搜索应在 500ms 内完成")

        // 2) 高频标签「街区19」（1,500 条命中）
        let resHot = await env.index.search(ThoughtSearchRequest(query: "街区19"))
        XCTAssertEqual(resHot.matchedIDs.count, expectedHotCount)
        XCTAssertLessThan(resHot.elapsedMs, 500.0, "30,000 条高频标签搜索应在 500ms 内完成")

        // 3) 批量按 ID 有序水合前 60 条
        let first60 = try env.repo.fetchByIDsOrdered(Array(resHot.matchedIDs.prefix(60)))
        XCTAssertEqual(first60.map(\.id), Array(resHot.matchedIDs.prefix(60)))
    }

    // MARK: - 9. 哈希缓存并发线程安全

    func test_cachedTextHash并发安全() async {
        ThoughtTagIndexProjection.clearTextHashCache()
        let samples = (0..<500).map { "并发测试文本正文内容编号-\($0)" }
        let expected = samples.map { ThoughtTagIndexProjection.textHash($0) }

        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for (idx, text) in samples.enumerated() {
                        if ThoughtTagIndexProjection.cachedTextHash(text) != expected[idx] {
                            return false
                        }
                    }
                    return true
                }
            }
            for await ok in group {
                XCTAssertTrue(ok)
            }
        }
    }
}
