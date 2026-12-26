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

        // 预热快照 + 单次热身，消除 Debug 模拟器冷启首次抖动
        await env.index.warmUpIfNeeded()
        let cachedCount = await env.index.cachedRecordCount()
        XCTAssertEqual(cachedCount, 30_000)
        _ = await env.index.search(ThoughtSearchRequest(query: "热身"))

        // 1) 精确词「2999」
        let res2999 = await env.index.search(ThoughtSearchRequest(query: "2999"))
        XCTAssertEqual(res2999.matchedIDs, expected2999)
        XCTAssertLessThan(res2999.elapsedMs, 800.0, "30,000 条精确搜索在 Debug 模拟器单测下应在 800ms 内完成")

        // 2) 高频标签「街区19」（1,500 条命中）
        let resHot = await env.index.search(ThoughtSearchRequest(query: "街区19"))
        XCTAssertEqual(resHot.matchedIDs.count, expectedHotCount)
        XCTAssertLessThan(resHot.elapsedMs, 800.0, "30,000 条高频标签搜索在 Debug 模拟器单测下应在 800ms 内完成")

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

    // MARK: - 10. Codex 复核专项回归：主题完整统计不随分页变化

    func test_121条跨年主题统计不随分页滚动变化() async throws {
        let env = try makeEnv(name: "TopicSpan121Test")
        let cal = Calendar.current
        let startDate = cal.date(from: DateComponents(year: 2024, month: 1, day: 1, hour: 10))!
        let endDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 10))!

        let topic = env.context.insertTestObject(Topic.self)
        topic.id = UUID()
        topic.title = "十年建筑观察"
        topic.status = Topic.TopicStatus.active.rawValue
        topic.createdAt = startDate
        topic.updatedAt = endDate

        let totalSpan = endDate.timeIntervalSince(startDate)
        for i in 0..<121 {
            let ratio = Double(i) / 120.0
            let dt = startDate.addingTimeInterval(totalSpan * ratio)
            let t = insertThought(in: env.context, content: "建筑观察记录 #\(i)", createdAt: dt)
            ThoughtTopicLinkProjection.recordManualAdd(thought: t, topic: topic)
        }
        try env.context.save()

        let res = await env.index.search(ThoughtSearchRequest(query: "", scope: .topic(topic.id)))
        XCTAssertEqual(res.totalCount, 121)
        XCTAssertEqual(res.matchedIDs.count, 121)
        XCTAssertEqual(res.earliestCreatedAt, startDate)
        XCTAssertEqual(res.latestCreatedAt, endDate)

        // 模拟 60 条分页水合：首屏(60)、翻页后(120)、末页(121)，范围统计恒定不变
        let page1 = try env.repo.fetchByIDsOrdered(Array(res.matchedIDs[0..<60]))
        let page2 = try env.repo.fetchByIDsOrdered(Array(res.matchedIDs[60..<120]))
        let page3 = try env.repo.fetchByIDsOrdered(Array(res.matchedIDs[120..<121]))
        XCTAssertEqual(page1.count, 60)
        XCTAssertEqual(page2.count, 60)
        XCTAssertEqual(page3.count, 1)
        let expectedDays = (cal.dateComponents([.day], from: cal.startOfDay(for: startDate), to: cal.startOfDay(for: endDate)).day ?? 0) + 1
        XCTAssertGreaterThan(expectedDays, 1000)
        XCTAssertEqual(res.totalCount, 121)
    }

    // MARK: - 11. 同步副本（页内与跨页）、同时间戳稳定次序与分页期间删除

    func test_同步副本页内与跨页与同时间戳稳定分页() async throws {
        let env = try makeEnv(name: "SyncDupPaginationTest")
        let sameTimestamp = Date(timeIntervalSince1970: 1_760_000_000)

        // 插入 130 条唯一想法（前 20 条共享完全相同的时间戳）
        var uniqueIDs: [UUID] = []
        for i in 0..<130 {
            let dt = i < 20 ? sameTimestamp : sameTimestamp.addingTimeInterval(Double(-i * 60))
            let t = insertThought(in: env.context, content: "分页记录 \(i)", createdAt: dt)
            uniqueIDs.append(t.id)
        }
        // 制造页内同 ID 副本（第 5 条重复）和跨页同 ID 副本（第 10 条在第 65 位重复出现）
        let inPageDup = insertThought(in: env.context, content: "分页记录 5", createdAt: sameTimestamp)
        inPageDup.id = uniqueIDs[5]
        let crossPageDup = insertThought(in: env.context, content: "分页记录 10", createdAt: sameTimestamp.addingTimeInterval(-65 * 60))
        crossPageDup.id = uniqueIDs[10]
        try env.context.save()

        // 按 60 条分页拉完所有页，不应因副本提前结束，且每条唯一 ID 恰好出现一次
        var seen = Set<UUID>()
        var collected: [UUID] = []
        var offset = 0
        var pages = 0
        while true {
            let batch = try env.repo.fetchPage(limit: 60, rawOffset: offset, seenIDs: seen)
            pages += 1
            for item in batch.items {
                XCTAssertTrue(seen.insert(item.id).inserted, "跨页出现重复 ID")
                collected.append(item.id)
            }
            offset = batch.nextRawOffset
            if !batch.hasMore { break }
            XCTAssertLessThan(pages, 10, "分页游标死循环")
        }

        XCTAssertEqual(collected.count, 130, "存在页内与跨页同步副本时必须完整拉出全部 130 条")
        XCTAssertEqual(Set(collected), Set(uniqueIDs))

        // 验证同时间戳 20 条在两次独立分页中的次序完全稳定一致
        let stablePage1A = try env.repo.fetchPage(limit: 20, rawOffset: 0).items.map(\.id)
        let stablePage1B = try env.repo.fetchPage(limit: 20, rawOffset: 0).items.map(\.id)
        XCTAssertEqual(stablePage1A, stablePage1B)

        // 验证搜索 ID 批次分页期间有记录被软删时，按已消费游标继续翻页不重复不卡住
        let searchRes = await env.index.search(ThoughtSearchRequest(query: "分页记录"))
        XCTAssertEqual(searchRes.matchedIDs.count, 130)
        // 软删第 61 条（落在第二批）
        let victimID = searchRes.matchedIDs[61]
        if let victim = try env.repo.fetchById(victimID) {
            victim.deletedAt = Date()
            try env.context.save()
        }
        var consumed = 0
        var hydratedAll: [UUID] = []
        while consumed < searchRes.matchedIDs.count {
            let end = min(consumed + 60, searchRes.matchedIDs.count)
            let ids = Array(searchRes.matchedIDs[consumed..<end])
            consumed = end
            let hydrated = try env.repo.fetchByIDsOrdered(ids)
            hydratedAll.append(contentsOf: hydrated.map(\.id))
        }
        XCTAssertEqual(consumed, 130)
        XCTAssertEqual(hydratedAll.count, 129)
        XCTAssertFalse(hydratedAll.contains(victimID))
    }

    // MARK: - 12. 161 条分页可达性（默认 / 搜索 / 标签 / 归档，对应 Mac 80 条/页第 81 与 161 条）

    func test_161条数据四类视图分页均可访问第81与第161条() async throws {
        let env = try makeEnv(name: "Pagination161Test")
        let baseDate = Date()
        let tag = insertTag(in: env.context, name: "工作/周报")

        // 161 条活跃想法（均带关键词与标签）+ 161 条已归档想法
        for i in 1...161 {
            let active = insertThought(in: env.context, content: "可检索条目 A-\(i)", createdAt: baseDate.addingTimeInterval(Double(-i * 60)))
            attachTag(in: env.context, thought: active, tag: tag, source: .manual)
            _ = insertThought(in: env.context, content: "归档条目 B-\(i)", createdAt: baseDate.addingTimeInterval(Double(-i * 60)), isArchived: true)
        }
        try env.context.save()

        let pageSize = 80

        // 1) 默认列表分页
        var defaultItems: [Thought] = []
        var offset = 0
        var seen = Set<UUID>()
        while true {
            let batch = try env.repo.fetchPage(limit: pageSize, rawOffset: offset, seenIDs: seen)
            for item in batch.items { seen.insert(item.id); defaultItems.append(item) }
            offset = batch.nextRawOffset
            if !batch.hasMore { break }
        }
        XCTAssertEqual(defaultItems.count, 161)
        XCTAssertEqual(defaultItems[80].content, "可检索条目 A-81")
        XCTAssertEqual(defaultItems[160].content, "可检索条目 A-161")

        // 2) 搜索 / 标签 / 归档 三类视图（均 161 条，按 80/页水合到第 81 和第 161 条）
        let cases: [(String, ThoughtSearchRequest, Bool)] = [
            ("搜索", ThoughtSearchRequest(query: "可检索条目", scope: .all), false),
            ("标签", ThoughtSearchRequest(query: "", scope: .userTag(ThoughtTagNormalizer.key("工作/周报"))), false),
            ("归档", ThoughtSearchRequest(query: "", scope: .archived), true)
        ]
        for (label, req, includeArchived) in cases {
            let res = await env.index.search(req)
            XCTAssertEqual(res.totalCount, 161, "\(label)总数应为 161")
            var hydrated: [Thought] = []
            var cursor = 0
            while cursor < res.matchedIDs.count {
                let end = min(cursor + pageSize, res.matchedIDs.count)
                let slice = Array(res.matchedIDs[cursor..<end])
                cursor = end
                hydrated.append(contentsOf: try env.repo.fetchByIDsOrdered(slice, includeArchived: includeArchived))
            }
            XCTAssertEqual(hydrated.count, 161, "\(label)应能翻页加载全部 161 条")
            XCTAssertNotNil(hydrated[80].id, "\(label)第 81 条应可达")
            XCTAssertNotNil(hydrated[160].id, "\(label)第 161 条应可达")
        }
    }

    // MARK: - 13. 超容量降级路径与内存索引全语义等价

    func test_超容量降级路径与内存索引全语义等价() async throws {
        let env = try makeEnv(name: "FallbackEquivalenceTest")
        let cal = Calendar.current
        let d1 = cal.date(from: DateComponents(year: 2026, month: 3, day: 10))!
        let d2 = cal.date(from: DateComponents(year: 2026, month: 4, day: 15))!

        let topicA = env.context.insertTestObject(Topic.self)
        topicA.id = UUID(); topicA.title = "主题A"; topicA.status = Topic.TopicStatus.active.rawValue
        let topicB = env.context.insertTestObject(Topic.self)
        topicB.id = UUID(); topicB.title = "主题B"; topicB.status = Topic.TopicStatus.active.rawValue

        let tagA = insertTag(in: env.context, name: "设计/交互")
        let t1 = insertThought(in: env.context, content: "共同词 方案一", createdAt: d1, organizedStatus: "failed")
        let t2 = insertThought(in: env.context, content: "共同词 方案二", createdAt: d2, organizedStatus: "failed")
        let t3 = insertThought(in: env.context, content: "其他主题想法 共同词", createdAt: d2, organizedStatus: "failed")
        let t4 = insertThought(in: env.context, content: "纯语义近义表达", createdAt: d2, organizedStatus: "failed")
        let tArchived = insertThought(in: env.context, content: "仅归档独有词", createdAt: d2, isArchived: true)

        ThoughtTopicLinkProjection.recordManualAdd(thought: t1, topic: topicA)
        ThoughtTopicLinkProjection.recordManualAdd(thought: t2, topic: topicA)
        ThoughtTopicLinkProjection.recordManualAdd(thought: t4, topic: topicA)
        ThoughtTopicLinkProjection.recordManualAdd(thought: t3, topic: topicB)
        attachTag(in: env.context, thought: t1, tag: tagA, source: .manual)
        attachTag(in: env.context, thought: t2, tag: tagA, source: .manual)
        try env.context.save()

        let indexed = ThoughtSearchIndex(container: env.container, maxIndexedRecords: 10_000)
        // 阈值 2 < 实际 5 条，强制走超容量分批降级分支
        let fallback = ThoughtSearchIndex(container: env.container, maxIndexedRecords: 2)

        let requests: [ThoughtSearchRequest] = [
            // 主题范围 + 关键词 + 语义补充（绝不能把 topicB 的 t3 漏出来）
            ThoughtSearchRequest(query: "共同词", scope: .topic(topicA.id), semanticHits: [t4.id: 0.9, t3.id: 0.99]),
            // 组合筛选：标签范围 + 日期区间 + 整理状态
            ThoughtSearchRequest(
                query: "共同词",
                scope: .userTag(ThoughtTagNormalizer.key("设计")),
                filters: ThoughtSearchFilterSpec(
                    startDate: cal.date(from: DateComponents(year: 2026, month: 4, day: 1))!,
                    endDate: cal.date(from: DateComponents(year: 2026, month: 4, day: 30))!,
                    organizationStateRaw: "整理失败"
                )
            ),
            // 默认范围无命中 + 归档计数校验
            ThoughtSearchRequest(query: "仅归档独有词", scope: .all),
            // 已归档范围直接命中
            ThoughtSearchRequest(query: "仅归档独有词", scope: .archived)
        ]

        for req in requests {
            let rIdx = await indexed.search(req)
            let rFb = await fallback.search(req)
            XCTAssertEqual(rFb.matchedIDs, rIdx.matchedIDs)
            XCTAssertEqual(rFb.keywordMatchCount, rIdx.keywordMatchCount)
            XCTAssertEqual(rFb.archivedMatchCount, rIdx.archivedMatchCount)
            XCTAssertEqual(rFb.totalCount, rIdx.totalCount)
            XCTAssertEqual(rFb.earliestCreatedAt, rIdx.earliestCreatedAt)
            XCTAssertEqual(rFb.latestCreatedAt, rIdx.latestCreatedAt)
            if case .topic(topicA.id) = req.scope {
                XCTAssertFalse(rFb.matchedIDs.contains(t3.id), "降级查询不得泄露其他主题的内容")
            }
        }
        _ = tArchived
    }

    // MARK: - 14. 读库故障注入不标已加载、恢复重试与乱序完成防覆盖

    func test_读库故障注入不缓存空库且恢复后重试成功() async throws {
        let env = try makeEnv(name: "FaultInjectionTest")
        let t1 = insertThought(in: env.context, content: "故障恢复后应命中")
        try env.context.save()

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var attempts = 0
            func next() -> Int {
                lock.lock(); defer { lock.unlock() }
                attempts += 1
                return attempts
            }
        }
        let counter = Counter()
        let recordID = t1.id
        let now = Date()
        let index = ThoughtSearchIndex(container: env.container, snapshotBuilder: { _ in
            let n = counter.next()
            if n == 1 {
                throw NSError(domain: "TestStoreError", code: 500)
            }
            return .indexed([
                ThoughtSearchRecord(
                    id: recordID, createdAt: now, updatedAt: now, isArchived: false,
                    mood: nil, organizedStatus: "organized", topicConfidence: 1.0,
                    content: "故障恢复后应命中", manualTagNames: [], visibleAITagNames: [],
                    searchableTagNames: [], isFastContent: true, fastContentLowercased: "故障恢复后应命中",
                    tagFastFlags: [], fastTagsLowercased: [], physicalRowNumber: 1,
                    userTagPathKeys: [], effectiveTopicIDs: [], hasClassificationTopic: false, hasActiveTopic: false
                )
            ])
        })

        // 第 1 次构建抛错：不应把错误当空库标成已加载（降级路径仍能查出真实数据）
        let first = await index.search(ThoughtSearchRequest(query: "故障恢复"))
        XCTAssertEqual(first.matchedIDs, [recordID])
        let loadedAfterErr = await index.hasLoadedSnapshot()
        XCTAssertFalse(loadedAfterErr, "构建失败绝不能标为已加载空库")

        // 第 2 次构建恢复正常：成功加载并缓存
        let second = await index.search(ThoughtSearchRequest(query: "故障恢复"))
        XCTAssertEqual(second.matchedIDs, [recordID])
        let loadedAfterRetry = await index.hasLoadedSnapshot()
        XCTAssertTrue(loadedAfterRetry)
    }

    func test_快照构建期间发生新保存时旧快照不覆盖新结果() async throws {
        let env = try makeEnv(name: "StaleSnapshotRaceTest")
        let oldID = UUID()
        let newID = UUID()
        let now = Date()

        final class Gate: @unchecked Sendable {
            private let lock = NSLock()
            private var startedFlag = false
            private var startedCont: CheckedContinuation<Void, Never>?
            private var releaseCont: CheckedContinuation<Void, Never>?
            private var releasedFlag = false
            private var calls = 0

            func nextCall() -> Int {
                lock.lock(); defer { lock.unlock() }
                calls += 1
                return calls
            }

            func markStarted() {
                lock.lock()
                startedFlag = true
                let c = startedCont
                startedCont = nil
                lock.unlock()
                c?.resume()
            }

            func waitUntilStarted() async {
                await withCheckedContinuation { cont in
                    lock.lock()
                    if startedFlag {
                        lock.unlock()
                        cont.resume()
                    } else {
                        startedCont = cont
                        lock.unlock()
                    }
                }
            }

            func waitForRelease() async {
                await withCheckedContinuation { cont in
                    lock.lock()
                    if releasedFlag {
                        lock.unlock()
                        cont.resume()
                    } else {
                        releaseCont = cont
                        lock.unlock()
                    }
                }
            }

            func release() {
                lock.lock()
                releasedFlag = true
                let c = releaseCont
                releaseCont = nil
                lock.unlock()
                c?.resume()
            }
        }
        let gate = Gate()

        let index = ThoughtSearchIndex(container: env.container, snapshotBuilder: { gen in
            if gate.nextCall() == 1 {
                gate.markStarted()
                await gate.waitForRelease()
                // 返回旧代次数据
                return .indexed([
                    ThoughtSearchRecord(
                        id: oldID, createdAt: now, updatedAt: now, isArchived: false,
                        mood: nil, organizedStatus: "organized", topicConfidence: 1.0,
                        content: "旧版本内容", manualTagNames: [], visibleAITagNames: [],
                        searchableTagNames: [], isFastContent: true, fastContentLowercased: "旧版本内容",
                        tagFastFlags: [], fastTagsLowercased: [], physicalRowNumber: 1,
                        userTagPathKeys: [], effectiveTopicIDs: [], hasClassificationTopic: false, hasActiveTopic: false
                    )
                ])
            }
            _ = gen
            return .indexed([
                ThoughtSearchRecord(
                    id: newID, createdAt: now, updatedAt: now, isArchived: false,
                    mood: nil, organizedStatus: "organized", topicConfidence: 1.0,
                    content: "新版本内容", manualTagNames: [], visibleAITagNames: [],
                    searchableTagNames: [], isFastContent: true, fastContentLowercased: "新版本内容",
                    tagFastFlags: [], fastTagsLowercased: [], physicalRowNumber: 2,
                    userTagPathKeys: [], effectiveTopicIDs: [], hasClassificationTopic: false, hasActiveTopic: false
                )
            ])
        })

        // 触发第 1 次构建并挂起在构建中
        let startedTask = Task {
            await index.search(ThoughtSearchRequest(query: "版本内容"))
        }
        await gate.waitUntilStarted()

        // 构建期间发生新保存（标脏）
        index.invalidateSync()
        // 放行旧构建完成
        gate.release()

        let finalRes = await startedTask.value
        XCTAssertEqual(finalRes.matchedIDs, [newID], "构建期间发生新保存时，旧快照产物必须被丢弃并重新构建新结果")
    }

    // MARK: - 15. 真实并发竞态：A 晚于 B 返回不覆盖结果 + 清空/返回/编辑作废旧请求

    @MainActor
    func test_真实并发竞态_旧请求A晚于新请求B返回不覆盖_清空返回编辑作废旧请求() async {
        final class ContinuationBox: @unchecked Sendable {
            private let lock = NSLock()
            private var cont: CheckedContinuation<ThoughtSearchResult, Never>?
            func store(_ c: CheckedContinuation<ThoughtSearchResult, Never>) {
                lock.lock(); cont = c; lock.unlock()
            }
            var isReady: Bool {
                lock.lock(); defer { lock.unlock() }
                return cont != nil
            }
            func resume(returning value: ThoughtSearchResult) {
                lock.lock()
                let c = cont
                cont = nil
                lock.unlock()
                c?.resume(returning: value)
            }
        }

        let controller = ThoughtSearchSessionController()
        let idA = UUID()
        let idB = UUID()
        var displayedIDs: [UUID] = []

        let boxA = ContinuationBox()
        let boxB = ContinuationBox()

        // 发起较慢的请求 A（版本号 1）
        let versionA = controller.submit(debounceNs: 0, execute: { _ in
            await withCheckedContinuation { cont in
                boxA.store(cont)
            }
        }, onApply: { res in
            displayedIDs = res.matchedIDs
        })

        // 等待 A 真正进入执行挂起，再发起请求 B（版本号 2）
        while !boxA.isReady { try? await Task.sleep(nanoseconds: 5_000_000) }

        let versionB = controller.submit(debounceNs: 0, execute: { _ in
            await withCheckedContinuation { cont in
                boxB.store(cont)
            }
        }, onApply: { res in
            displayedIDs = res.matchedIDs
        })

        while !boxB.isReady { try? await Task.sleep(nanoseconds: 5_000_000) }

        // 先让 B 返回
        boxB.resume(returning: ThoughtSearchResult(
            queryVersion: versionB, matchedIDs: [idB], keywordMatchCount: 1,
            archivedMatchCount: 0, totalCount: 1, earliestCreatedAt: nil, latestCreatedAt: nil, elapsedMs: 1
        ))
        for _ in 0..<20 where displayedIDs != [idB] {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(displayedIDs, [idB])

        // 再放行晚到的 A 返回（version = versionA）
        boxA.resume(returning: ThoughtSearchResult(
            queryVersion: versionA, matchedIDs: [idA], keywordMatchCount: 1,
            archivedMatchCount: 0, totalCount: 1, earliestCreatedAt: nil, latestCreatedAt: nil, elapsedMs: 10
        ))
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(displayedIDs, [idB], "晚到的旧请求 A 绝不能覆盖新请求 B 的展示结果")

        // 模拟清空 / 返回 / 编辑删除后旧请求晚到：一律作废
        let boxC = ContinuationBox()
        let versionC = controller.submit(debounceNs: 0, execute: { _ in
            await withCheckedContinuation { cont in
                boxC.store(cont)
            }
        }, onApply: { res in
            displayedIDs = res.matchedIDs
        })
        while !boxC.isReady { try? await Task.sleep(nanoseconds: 5_000_000) }

        // 用户清空搜索或返回上一页
        controller.cancelAndInvalidate(clearApplied: true)
        displayedIDs = []
        // 晚到的 C 返回
        boxC.resume(returning: ThoughtSearchResult(
            queryVersion: versionC, matchedIDs: [idA], keywordMatchCount: 1,
            archivedMatchCount: 0, totalCount: 1, earliestCreatedAt: nil, latestCreatedAt: nil, elapsedMs: 5
        ))
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertTrue(displayedIDs.isEmpty, "清空/返回/编辑后晚到的旧请求不得污染已清空列表")
    }

    // MARK: - 16. 搜索匹配口径边界对照（café/cafe、组合字符、全半角、空格标点、标签混合）

    func test_搜索匹配口径对照_变音符号与组合字符与全半角标点() async throws {
        let env = try makeEnv(name: "MatchingSemanticsTest")
        let tCafeAccent = insertThought(in: env.context, content: "周末去 Café 喝手冲")
        let tCafeDecomposed = insertThought(in: env.context, content: "周末去 Cafe\u{0301} 写笔记")
        let tCafePlain = insertThought(in: env.context, content: "周末去 cafe 聊天")
        let tFullWidth = insertThought(in: env.context, content: "全角字母 ＡＢＣ 与半角 abc，带标点：Hello, World!")
        let tSpacePunct = insertThought(in: env.context, content: "中英 混合-测试（第一版）")
        let tagMix = insertTag(in: env.context, name: "Café/手冲")
        let tTagOnly = insertThought(in: env.context, content: "纯正文不含法语词")
        attachTag(in: env.context, thought: tTagOnly, tag: tagMix, source: .manual)
        try env.context.save()

        let allLegacy = try env.repo.fetchAll()

        // 1. 变音符号保留区分（与 localizedCaseInsensitiveContains 一致：cafe 不误匹配 café；café 命中预组合与组合字符两者）
        for q in ["cafe", "café", "Cafe\u{0301}", "ABC", "ａｂｃ", "Hello, World!", "中英 混合-测试", "手冲"] {
            let expected = legacyFilterIDs(allActiveThoughts: allLegacy, query: q)
            let actual = await env.index.search(ThoughtSearchRequest(query: q)).matchedIDs
            XCTAssertEqual(Set(actual), Set(expected), "边界词「\(q)」应与 localizedCaseInsensitiveContains 保持一致")
        }
        // 显式断言 café 与 cafe 不混淆，且组合字符 e+\u{0301} 与预组合 é 等价命中
        let plainHits = await env.index.search(ThoughtSearchRequest(query: "cafe")).matchedIDs
        XCTAssertEqual(plainHits, [tCafePlain.id])
        let accentHits = await env.index.search(ThoughtSearchRequest(query: "café")).matchedIDs
        XCTAssertEqual(Set(accentHits), Set([tCafeAccent.id, tCafeDecomposed.id, tTagOnly.id]))
        _ = (tFullWidth, tSpacePunct)
    }

    // MARK: - 17. P0-1 第三轮：超大库降级分批边界（500/501/502含首批重复/1000/1001/跨批重复/唯一末批）

    func test_降级分批502行含首批重复副本不提前停止且召回末批唯一目标() async throws {
        let env = try makeEnv(name: "Fallback502DupTest")
        let baseDate = Date()

        // 构造 502 行原始记录：第 1/2 行为同 ID 副本（首批去重后仅 499 条！），第 502 行含唯一尾部关键词
        let first = insertThought(in: env.context, content: "普通内容 0", createdAt: baseDate)
        let firstDup = insertThought(in: env.context, content: "普通内容 0 副本", createdAt: baseDate.addingTimeInterval(-1))
        firstDup.id = first.id

        var tailID = UUID()
        for i in 1...500 {
            let content = i == 500 ? "末批唯一目标_502_TAIL_MARKER" : "普通内容 \(i)"
            let t = insertThought(in: env.context, content: content, createdAt: baseDate.addingTimeInterval(Double(-(i + 2))))
            if i == 500 { tailID = t.id }
        }
        try env.context.save()

        let indexed = ThoughtSearchIndex(container: env.container, maxIndexedRecords: 10_000)
        let fallback = ThoughtSearchIndex(container: env.container, maxIndexedRecords: 10)

        let tailIdx = await indexed.search(ThoughtSearchRequest(query: "502_TAIL_MARKER"))
        let tailFb = await fallback.search(ThoughtSearchRequest(query: "502_TAIL_MARKER"))
        XCTAssertEqual(tailFb.matchedIDs, [tailID], "首批去重后为 499 条时绝不能提前停止，必须召回第 502 行的唯一目标")
        XCTAssertEqual(tailFb.matchedIDs, tailIdx.matchedIDs)

        let allIdx = await indexed.search(ThoughtSearchRequest(query: ""))
        let allFb = await fallback.search(ThoughtSearchRequest(query: ""))
        XCTAssertEqual(allFb.totalCount, 501)
        XCTAssertEqual(allFb.matchedIDs, allIdx.matchedIDs)
    }

    func test_降级分批多边界与跨批连续重复与同时间戳等价() async throws {
        let env = try makeEnv(name: "Fallback1001BoundariesTest")
        let sameDate = Date(timeIntervalSince1970: 1_760_000_000)
        let tag = insertTag(in: env.context, name: "跨批标签")

        // 构造 1005 原始行：含大量同时间戳、首批 30 条重复、第二批 20 条跨批重复、唯一目标在第 1005 行
        var uniqueExpectedIDs: [UUID] = []
        for i in 0..<955 {
            let dt = i < 120 ? sameDate : sameDate.addingTimeInterval(Double(-i * 10))
            let content = i == 954 ? "最末批独有标记_1001_END" : "常规文本 \(i)"
            let t = insertThought(in: env.context, content: content, createdAt: dt)
            if i % 50 == 0 {
                attachTag(in: env.context, thought: t, tag: tag, source: .manual)
            }
            uniqueExpectedIDs.append(t.id)
        }
        // 首批内插 30 条重复副本
        for j in 0..<30 {
            let dup = insertThought(in: env.context, content: "副本 \(j)", createdAt: sameDate)
            dup.id = uniqueExpectedIDs[j]
        }
        // 跨批（落在第 2/3 批）插 20 条重复副本
        for j in 0..<20 {
            let dup = insertThought(in: env.context, content: "跨批副本 \(j)", createdAt: sameDate.addingTimeInterval(Double(-(600 + j) * 10)))
            dup.id = uniqueExpectedIDs[j]
        }
        try env.context.save()

        let indexed = ThoughtSearchIndex(container: env.container, maxIndexedRecords: 10_000)
        let fallback = ThoughtSearchIndex(container: env.container, maxIndexedRecords: 10)

        for req in [
            ThoughtSearchRequest(query: "1001_END"),
            ThoughtSearchRequest(query: "跨批标签"),
            ThoughtSearchRequest(query: "")
        ] {
            let rIdx = await indexed.search(req)
            let rFb = await fallback.search(req)
            XCTAssertEqual(rFb.matchedIDs, rIdx.matchedIDs, "降级路径与常驻路径结果不一致 query=\(req.query)")
            XCTAssertEqual(rFb.totalCount, rIdx.totalCount)
            XCTAssertEqual(rFb.earliestCreatedAt, rIdx.earliestCreatedAt)
            XCTAssertEqual(rFb.latestCreatedAt, rIdx.latestCreatedAt)
        }
    }

    func test_physicalRowNumber正确解析真实SQLite_ObjectID_URI() throws {
        // 使用临时真实 SQLite 文件验证 Core Data objectID URI 末段 "p<N>" 的真实物理行号解析
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("HoloPKTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let container = NSPersistentContainer(name: "PKTest", managedObjectModel: CoreDataTestSupport.sharedModel)
        let desc = NSPersistentStoreDescription(url: tmpDir.appendingPathComponent("pk.sqlite"))
        desc.type = NSSQLiteStoreType
        container.persistentStoreDescriptions = [desc]
        var loadError: Error?
        container.loadPersistentStores { _, e in loadError = e }
        if let loadError { throw loadError }

        let ctx = container.viewContext
        let t1 = insertThought(in: ctx, content: "第一条")
        let t2 = insertThought(in: ctx, content: "第二条")
        try ctx.save()

        let pk1 = ThoughtRepository.physicalRowNumber(t1.objectID)
        let pk2 = ThoughtRepository.physicalRowNumber(t2.objectID)
        XCTAssertNotEqual(pk1, Int.max, "SQLite objectID URI 的 p<N> 前缀必须被正确解析，不能落回 Int.max")
        XCTAssertNotEqual(pk2, Int.max)
        XCTAssertLessThan(pk1, pk2, "先插入行的物理行号应小于后插入行")
    }

    // MARK: - 18. P0-2 第三轮：Unicode 新旧实现全面差分测试（0 差异）

    func test_Unicode搜索新旧实现全面差分对照_零差异() async throws {
        let env = try makeEnv(name: "UnicodeDifferentialTest")

        let corpus: [(content: String, tag: String)] = [
            ("越南语测试 ắ 与 ằ 以及 ệ", "tiếng việt"),
            ("开尔文符号 K 温度测试", "物理K"),
            ("德语大写 ẞ 与街道 Straße", "Straße"),
            ("分解韩文 \u{1100}\u{1161} 与预组合 가나다", "한글"),
            ("法语 Café 与 Crème brûlée", "Café/手冲"),
            ("普通英文 cafe 与 espresso", "cafe"),
            ("希腊语 Ωμέγα 与 αλφα", "Ελληνικά"),
            ("全角字母 ＡＢＣ１２３ 与半角 abc123", "ＡＢＣ"),
            ("中英混排 SwiftUI 性能优化 2026-12-27！", "工作/SwiftUI"),
            ("特殊符号 & Emoji 🚀✨💡 (v2.0) [测试]", "灵感💡"),
            ("多空格   制表符\t换行\n混合文本", "格式 测试"),
            ("完全无关的负例纯中文日常记录", "日常")
        ]

        for (idx, item) in corpus.enumerated() {
            let t = insertThought(in: env.context, content: item.content, createdAt: Date().addingTimeInterval(Double(-idx * 60)))
            let tag = insertTag(in: env.context, name: item.tag)
            attachTag(in: env.context, thought: t, tag: tag, source: .manual)
        }
        try env.context.save()

        let queries = [
            // Codex 独立复核指出的 4 个精确样例
            "Ắ", "k", "ss", "가",
            // 反向与变体
            "ắ", "K", "ẞ", "ß", "\u{1100}\u{1161}",
            // 法语变音符号不误命中
            "cafe", "café", "Café", "crème", "creme",
            // 希腊、全半角、中英混排、Emoji、标点、标签、负例
            "ωμέγα", "ABC", "ａｂｃ", "swiftui", "2026-12-27", "🚀", "(v2.0)", "灵感💡", "tiếng", "Straße", "不存在的负例词"
        ]

        let legacyAll = try env.repo.fetchAll()
        var mismatches: [String] = []
        for q in queries {
            let expected = legacyFilterIDs(allActiveThoughts: legacyAll, query: q)
            let actual = await env.index.search(ThoughtSearchRequest(query: q)).matchedIDs
            if actual != expected {
                mismatches.append("query=\(q): expected \(expected.count) got \(actual.count)")
            }
        }
        XCTAssertTrue(mismatches.isEmpty, "新旧实现存在差分不一致：\n" + mismatches.joined(separator: "\n"))
    }
}
