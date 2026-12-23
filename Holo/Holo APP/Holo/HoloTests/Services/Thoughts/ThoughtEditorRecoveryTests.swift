//
//  ThoughtEditorRecoveryTests.swift
//  HoloTests
//
//  G1「保存可信」编辑器本机恢复日志（2026-10-04 体检整改）：
//  记录读写 / 孤儿草稿 / 按 thoughtId 检索 / staged 文件生命周期 / 损坏容错 / 孤儿对账。
//

import XCTest
import Combine
import CoreData
@testable import Holo

final class ThoughtEditorRecoveryTests: XCTestCase {

    private var rootURL: URL!

    override func setUpWithError() throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ThoughtEditorRecoveryTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let rootURL {
            try? FileManager.default.removeItem(at: rootURL)
        }
    }

    private func makeStore() -> ThoughtEditorRecoveryStore {
        ThoughtEditorRecoveryStore(rootDirectory: rootURL)
    }

    private func draftsDirectory() -> URL {
        rootURL.appendingPathComponent("drafts", isDirectory: true)
    }

    private func stagedDirectory() -> URL {
        rootURL.appendingPathComponent("staged", isDirectory: true)
    }

    private func makeDraft(
        thoughtId: UUID? = nil,
        content: String,
        stagedFiles: [String] = []
    ) -> ThoughtEditorRecoveryDraft {
        ThoughtEditorRecoveryDraft(
            sessionId: UUID(),
            thoughtId: thoughtId,
            content: content,
            richContentJSON: nil,
            stagedImageFiles: stagedFiles,
            updatedAt: Date()
        )
    }

    // MARK: - 读写回环

    func test_draftRoundTrip_orphanListing() async throws {
        let store = makeStore()
        let draft = makeDraft(content: "未保存的草稿")
        await store.save(draft)

        let orphans = await store.orphanDrafts()
        XCTAssertEqual(orphans.count, 1)
        XCTAssertEqual(orphans.first?.sessionId, draft.sessionId)
        XCTAssertEqual(orphans.first?.content, "未保存的草稿")
    }

    func test_draftsFilterByThoughtId() async throws {
        let store = makeStore()
        let thoughtId = UUID()
        let linked = makeDraft(thoughtId: thoughtId, content: "已有想法的未提交修改")
        let orphan = makeDraft(content: "孤儿草稿")
        await store.save(linked)
        await store.save(orphan)

        let linkedDrafts = await store.drafts(forThoughtId: thoughtId)
        XCTAssertEqual(linkedDrafts.count, 1)
        XCTAssertEqual(linkedDrafts.first?.content, "已有想法的未提交修改")

        let orphans = await store.orphanDrafts()
        XCTAssertEqual(orphans.count, 1)
        XCTAssertEqual(orphans.first?.content, "孤儿草稿")
    }

    func test_latestDraftSortsFirst() async throws {
        let store = makeStore()
        let thoughtId = UUID()
        var older = makeDraft(thoughtId: thoughtId, content: "旧")
        older.updatedAt = Date().addingTimeInterval(-60)
        let newer = makeDraft(thoughtId: thoughtId, content: "新")
        await store.save(older)
        await store.save(newer)

        let drafts = await store.drafts(forThoughtId: thoughtId)
        XCTAssertEqual(drafts.first?.content, "新")
    }

    // MARK: - 清理语义

    func test_clearRemovesRecordButKeepsStagedFile() async throws {
        let store = makeStore()
        await store.writeStagedImage(Data([1, 2, 3]), fileName: "img.jpg")
        let draft = makeDraft(content: "c", stagedFiles: ["img.jpg"])
        await store.save(draft)

        await store.clear(sessionId: draft.sessionId)

        let orphans = await store.orphanDrafts()
        XCTAssertTrue(orphans.isEmpty, "记录应被清除")
        let staged = await store.stagedImageData("img.jpg")
        XCTAssertNotNil(staged, "staged 文件应保留：恢复接管场景新记录还要引用它")
    }

    func test_stagedImageRoundTrip() async throws {
        let store = makeStore()
        let payload = Data("fake-image".utf8)
        await store.writeStagedImage(payload, fileName: "a.jpg")

        let loaded = await store.stagedImageData("a.jpg")
        XCTAssertEqual(loaded, payload)

        await store.removeStagedImage("a.jpg")
        let removed = await store.stagedImageData("a.jpg")
        XCTAssertNil(removed)
    }

    // MARK: - 损坏容错

    func test_corruptedRecord_toleratedAsMissing() async throws {
        let store = makeStore()
        let good = makeDraft(content: "好记录")
        await store.save(good)
        let badURL = draftsDirectory().appendingPathComponent(UUID().uuidString + ".json")
        try Data("这不是 JSON".utf8).write(to: badURL)

        let orphans = await store.orphanDrafts()
        XCTAssertEqual(orphans.count, 1, "损坏记录按不存在处理，不影响其他记录")
        XCTAssertEqual(orphans.first?.content, "好记录")
    }

    // MARK: - 孤儿 staged 文件对账（T12 兜底）

    func test_cleanupOrphans_removesOldUnreferencedFiles() async throws {
        let store = makeStore()
        await store.writeStagedImage(Data([1]), fileName: "referenced.jpg")
        await store.writeStagedImage(Data([2]), fileName: "orphan.jpg")

        // 把 orphan.jpg 的修改时间拨到 8 天前
        let orphanURL = stagedDirectory().appendingPathComponent("orphan.jpg")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-8 * 24 * 3600)],
            ofItemAtPath: orphanURL.path
        )

        let draft = makeDraft(content: "c", stagedFiles: ["referenced.jpg"])
        await store.save(draft)

        await store.cleanupOrphans()

        let kept = await store.stagedImageData("referenced.jpg")
        XCTAssertNotNil(kept, "被记录引用的 staged 文件必须保留")
        let gone = await store.stagedImageData("orphan.jpg")
        XCTAssertNil(gone, "超期且无引用的 staged 文件应被清理")
    }

    // MARK: - C1 / C2 保存状态机与放弃数据安全

    @MainActor
    func test_saveCoordinator_staleReceiptDoesNotOverwriteNewEdits() {
        let coordinator = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        XCTAssertEqual(coordinator.saveStatus, .idle)

        coordinator.markDirty(isComposing: false)
        let rev1 = coordinator.beginCommit()!
        XCTAssertEqual(coordinator.saveStatus, .saving)

        // 用户在 rev1 提交在途期间继续输入
        coordinator.markDirty(isComposing: false)
        XCTAssertEqual(coordinator.saveStatus, .pendingAutoSave)

        // 旧回执 rev1 晚到：不得将状态覆盖为「已保存到本机」
        let id = UUID()
        coordinator.finishCommitSuccess(revision: rev1, thoughtId: id, createdNewRecord: true)
        XCTAssertEqual(coordinator.saveStatus, .pendingAutoSave)
        XCTAssertEqual(coordinator.createdThoughtIdByThisSession, id)

        // 新回执 rev2 到达：才进入「已保存到本机」
        let rev2 = coordinator.beginCommit()!
        coordinator.finishCommitSuccess(revision: rev2, thoughtId: id, createdNewRecord: false)
        XCTAssertEqual(coordinator.saveStatus, .savedLocally)
        XCTAssertEqual(coordinator.saveStatus.displayText, "已保存到本机")
    }

    @MainActor
    func test_saveCoordinator_imageProcessingAndFailureBlockSavedLocally() {
        let coordinator = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        coordinator.markDirty(isComposing: false)
        let rev = coordinator.beginCommit()!

        // 图片加载中：即使正文成功也不能报「已保存到本机」
        coordinator.updateImageState(inFlightCount: 1, isUploading: false, failedCount: 0, pendingStagedCount: 0)
        coordinator.finishCommitSuccess(revision: rev, thoughtId: UUID(), createdNewRecord: true)
        XCTAssertEqual(coordinator.saveStatus, .processingImages)
        XCTAssertEqual(coordinator.saveStatus.displayText, "图片处理中…")

        // 图片失败：显示具体未保存张数
        coordinator.updateImageState(inFlightCount: 0, isUploading: false, failedCount: 2, pendingStagedCount: 2)
        XCTAssertEqual(coordinator.saveStatus, .imageFailed(count: 2))
        XCTAssertEqual(coordinator.saveStatus.displayText, "有 2 张图片未保存")

        // 移除失败图片后恢复为「已保存到本机」
        coordinator.updateImageState(inFlightCount: 0, isUploading: false, failedCount: 0, pendingStagedCount: 0)
        XCTAssertEqual(coordinator.saveStatus, .savedLocally)
    }

    @MainActor
    func test_saveCoordinator_commitFailureAllowsInPlaceRetry() {
        let coordinator = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        coordinator.markDirty(isComposing: false)
        let rev = coordinator.beginCommit()!
        coordinator.finishCommitFailure(revision: rev)
        XCTAssertEqual(coordinator.saveStatus, .saveFailed)
        XCTAssertEqual(coordinator.saveStatus.displayText, "未保存，请重试")

        let retryRev = coordinator.beginCommit()!
        coordinator.finishCommitSuccess(revision: retryRev, thoughtId: UUID(), createdNewRecord: true)
        XCTAssertEqual(coordinator.saveStatus, .savedLocally)
    }

    @MainActor
    func test_saveCoordinator_destructiveMenuOwnershipMatrix() {
        // 1. 空白新建 → 无放弃
        let fresh = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        XCTAssertEqual(fresh.destructiveMenuAction(currentThoughtId: nil, hasAnySessionArtifact: false), .none)

        // 2. 新建未落库有内容 → 放弃未保存
        XCTAssertEqual(
            fresh.destructiveMenuAction(currentThoughtId: nil, hasAnySessionArtifact: true),
            .discardNew(hasPersistedRecord: false)
        )
        XCTAssertTrue(fresh.discardConfirmMessage.contains("未保存的文字和图片将被丢弃"))

        // 3. 新建已自动保存落库 → 放弃并提示最近删除 30 天
        fresh.markDirty(isComposing: false)
        let rev = fresh.beginCommit()!
        let newId = UUID()
        fresh.finishCommitSuccess(revision: rev, thoughtId: newId, createdNewRecord: true)
        XCTAssertEqual(
            fresh.destructiveMenuAction(currentThoughtId: newId, hasAnySessionArtifact: true),
            .discardNew(hasPersistedRecord: true)
        )
        XCTAssertTrue(fresh.discardConfirmMessage.contains("最近删除"))

        // 4. 已有记录 → 仅删除想法
        let existingId = UUID()
        let existing = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: existingId)
        XCTAssertEqual(existing.destructiveMenuAction(currentThoughtId: existingId, hasAnySessionArtifact: true), .deleteExisting)

        // 5. 恢复草稿 → 按已有记录保护，禁止放弃
        let restored = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        restored.markRestoredFromRecoveryDraft()
        XCTAssertEqual(restored.destructiveMenuAction(currentThoughtId: nil, hasAnySessionArtifact: true), .none)
        XCTAssertEqual(restored.destructiveMenuAction(currentThoughtId: UUID(), hasAnySessionArtifact: true), .deleteExisting)

        // 6. 无法证明归属（currentThoughtId != createdThoughtIdByThisSession）→ 按已有记录保护
        let unknownOwner = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        XCTAssertEqual(unknownOwner.destructiveMenuAction(currentThoughtId: UUID(), hasAnySessionArtifact: true), .deleteExisting)
    }

    @MainActor
    func test_saveCoordinator_discardBeforeSave_cleansOnlyCurrentSession() async {
        let store = makeStore()
        let currentSessionId = UUID()
        let otherSessionId = UUID()
        await store.writeStagedImage(Data([1]), fileName: "mine.jpg")
        await store.writeStagedImage(Data([2]), fileName: "other.jpg")
        await store.save(ThoughtEditorRecoveryDraft(
            sessionId: currentSessionId, thoughtId: nil, content: "我的草稿",
            richContentJSON: nil, stagedImageFiles: ["mine.jpg"], updatedAt: Date()
        ))
        await store.save(ThoughtEditorRecoveryDraft(
            sessionId: otherSessionId, thoughtId: nil, content: "其他窗口草稿",
            richContentJSON: nil, stagedImageFiles: ["other.jpg"], updatedAt: Date()
        ))

        let coordinator = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil, sessionId: currentSessionId)
        coordinator.beginDiscardConfirmation()
        XCTAssertTrue(coordinator.shouldPauseAutoSave)
        XCTAssertNil(coordinator.beginCommit(), "确认框打开期间必须暂停新写入")

        // 取消确认后恢复编辑与保存
        coordinator.cancelDiscardConfirmation()
        XCTAssertFalse(coordinator.shouldPauseAutoSave)

        // 再次确认放弃
        coordinator.beginDiscardConfirmation()
        var deletedCalled = false
        let result = await coordinator.performDiscard(
            stagedFileNames: ["mine.jpg"],
            deleteThought: { _ in deletedCalled = true },
            clearRecovery: { await store.clear(sessionId: $0) },
            removeStagedImage: { await store.removeStagedImage($0) }
        )
        XCTAssertEqual(result, .succeeded(hadPersistedRecord: false))
        XCTAssertFalse(deletedCalled)
        XCTAssertTrue(coordinator.isTerminalOrDiscarding)
        XCTAssertNil(coordinator.beginCommit(), "放弃后迟到提交必须被拦截")

        // 本会话清理完毕，其他窗口草稿和图片完整无损
        let orphans = await store.orphanDrafts()
        XCTAssertEqual(orphans.map(\.sessionId), [otherSessionId])
        let mineImg = await store.stagedImageData("mine.jpg")
        let otherImg = await store.stagedImageData("other.jpg")
        XCTAssertNil(mineImg)
        XCTAssertNotNil(otherImg)
    }

    @MainActor
    func test_saveCoordinator_discardAfterSave_failureKeepsRecoveryAndRetrySucceeds() async {
        let store = makeStore()
        let sid = UUID()
        let ownedId = UUID()
        await store.writeStagedImage(Data([9]), fileName: "staged.jpg")
        await store.save(ThoughtEditorRecoveryDraft(
            sessionId: sid, thoughtId: ownedId, content: "已落库草稿",
            richContentJSON: nil, stagedImageFiles: ["staged.jpg"], updatedAt: Date()
        ))

        let coordinator = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil, sessionId: sid)
        coordinator.markDirty(isComposing: false)
        let rev = coordinator.beginCommit()!
        coordinator.finishCommitSuccess(revision: rev, thoughtId: ownedId, createdNewRecord: true)

        enum FakeError: Error { case deleteFailed }
        let failResult = await coordinator.performDiscard(
            stagedFileNames: ["staged.jpg"],
            deleteThought: { _ in throw FakeError.deleteFailed },
            clearRecovery: { await store.clear(sessionId: $0) },
            removeStagedImage: { await store.removeStagedImage($0) }
        )
        XCTAssertEqual(failResult, .failed)
        XCTAssertFalse(coordinator.isTerminalOrDiscarding, "软删失败后必须恢复编辑与保存能力")
        let keptDrafts = await store.drafts(forThoughtId: ownedId)
        XCTAssertEqual(keptDrafts.count, 1, "软删失败不得提前清理恢复记录")
        let keptImg = await store.stagedImageData("staged.jpg")
        XCTAssertNotNil(keptImg, "软删失败不得提前清理暂存图片")

        // 重试成功
        var deleteCount = 0
        let okResult = await coordinator.performDiscard(
            stagedFileNames: ["staged.jpg"],
            deleteThought: { id in
                XCTAssertEqual(id, ownedId)
                deleteCount += 1
            },
            clearRecovery: { await store.clear(sessionId: $0) },
            removeStagedImage: { await store.removeStagedImage($0) }
        )
        // 连点幂等：第二次直接忽略
        let duplicateResult = await coordinator.performDiscard(
            stagedFileNames: ["staged.jpg"],
            deleteThought: { _ in deleteCount += 1 },
            clearRecovery: { await store.clear(sessionId: $0) },
            removeStagedImage: { await store.removeStagedImage($0) }
        )
        XCTAssertEqual(okResult, .succeeded(hadPersistedRecord: true))
        XCTAssertEqual(duplicateResult, .ignored)
        XCTAssertEqual(deleteCount, 1)
        let clearedDrafts = await store.drafts(forThoughtId: ownedId)
        XCTAssertTrue(clearedDrafts.isEmpty)
        let clearedImg = await store.stagedImageData("staged.jpg")
        XCTAssertNil(clearedImg)
    }

    @MainActor
    func test_saveCoordinator_deleteExisting_keepsRecoveryOnFailure() async {
        let store = makeStore()
        let sid = UUID()
        let existingId = UUID()
        await store.save(ThoughtEditorRecoveryDraft(
            sessionId: sid, thoughtId: existingId, content: "已有记录草稿",
            richContentJSON: nil, stagedImageFiles: [], updatedAt: Date()
        ))

        let coordinator = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: existingId, sessionId: sid)
        enum FakeError: Error { case deleteFailed }
        let fail = await coordinator.performDeleteExisting(
            thoughtId: existingId,
            stagedFileNames: [],
            deleteThought: { _ in throw FakeError.deleteFailed },
            clearRecovery: { await store.clear(sessionId: $0) },
            removeStagedImage: { await store.removeStagedImage($0) }
        )
        XCTAssertEqual(fail, .failed)
        let kept = await store.drafts(forThoughtId: existingId)
        XCTAssertEqual(kept.count, 1, "已有记录删除失败不得先清恢复记录")

        let ok = await coordinator.performDeleteExisting(
            thoughtId: existingId,
            stagedFileNames: [],
            deleteThought: { _ in },
            clearRecovery: { await store.clear(sessionId: $0) },
            removeStagedImage: { await store.removeStagedImage($0) }
        )
        XCTAssertEqual(ok, .succeeded)
        let cleared = await store.drafts(forThoughtId: existingId)
        XCTAssertTrue(cleared.isEmpty)
    }

    @MainActor
    func test_saveCoordinator_imeCompositionDoesNotChurnStatusUntilEnded() {
        let coordinator = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        XCTAssertEqual(coordinator.saveStatus, .idle)

        coordinator.markDirty(isComposing: true)
        XCTAssertEqual(coordinator.saveStatus, .idle, "组字期间不得刷新导航栏保存状态")
        XCTAssertTrue(coordinator.hasUnsavedChanges)
        XCTAssertEqual(coordinator.editRevision, 1)

        coordinator.updateComposing(false)
        XCTAssertEqual(coordinator.saveStatus, .pendingAutoSave, "组字结束后才进入等待自动保存状态")
    }

    @MainActor
    func test_saveCoordinator_statusUpdatesAreIsolatedFromCoordinatorObjectWillChange() {
        let coordinator = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        var coordinatorChanges = 0
        var statusObserverChanges = 0
        let c1 = coordinator.objectWillChange.sink { _ in coordinatorChanges += 1 }
        let c2 = coordinator.statusObserver.objectWillChange.sink { _ in statusObserverChanges += 1 }
        defer { c1.cancel(); c2.cancel() }

        coordinator.markDirty(isComposing: false)
        let rev = coordinator.beginCommit()!
        coordinator.finishCommitSuccess(revision: rev, thoughtId: UUID(), createdNewRecord: false)

        XCTAssertGreaterThanOrEqual(statusObserverChanges, 3)
        XCTAssertEqual(coordinatorChanges, 0, "常规保存状态变化不得触发 ThoughtEditorView 主体发布重绘")

        // 仅在进入/离开 .saveFailed 时发布 isSaveFailed
        coordinator.markDirty(isComposing: false)
        let failRev = coordinator.beginCommit()!
        coordinator.finishCommitFailure(revision: failRev)
        XCTAssertTrue(coordinator.isSaveFailed)
        XCTAssertEqual(coordinatorChanges, 1)
    }

    @MainActor
    func test_saveCoordinator_fadeOutDefersDuringCompositionAndResetsOnClearToEmpty() async {
        let coordinator = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        coordinator.savedFadeOutNanoseconds = 20_000_000
        coordinator.markDirty(isComposing: false)
        let rev = coordinator.beginCommit()!
        coordinator.finishCommitSuccess(revision: rev, thoughtId: UUID(), createdNewRecord: true)
        XCTAssertEqual(coordinator.saveStatus, .savedLocally)

        // 进入组字期：淡出定时器到期后不得在组字中途改写状态
        coordinator.updateComposing(true)
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(coordinator.saveStatus, .savedLocally, "组字期间应推迟「已保存到本机」淡出")

        // 组字结束：补做淡出归位 idle
        coordinator.updateComposing(false)
        XCTAssertEqual(coordinator.saveStatus, .idle)

        // 输入后全删：清空脏标记并归位 idle
        coordinator.markDirty(isComposing: false)
        XCTAssertEqual(coordinator.saveStatus, .pendingAutoSave)
        coordinator.resetToIdleAfterClearingToEmpty()
        XCTAssertFalse(coordinator.hasUnsavedChanges)
        XCTAssertEqual(coordinator.saveStatus, .idle)
    }

    @MainActor
    func test_saveCoordinator_emptyDraftCleanupMatrixAndRepositoryNoResurrection() async throws {
        // 1. 全新空白未落库 → nil
        let fresh = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        XCTAssertNil(fresh.shouldCleanupEmptyDraftOnExit(currentThoughtId: nil, isCompletelyEmpty: true))

        // 2. 新建会话自动保存后删空 → 返回 ownedDraftId
        let model = CoreDataTestSupport.sharedModel
        let container = NSPersistentContainer(name: "EmptyDraftCleanupTest", managedObjectModel: model)
        let desc = NSPersistentStoreDescription()
        desc.type = NSInMemoryStoreType
        container.persistentStoreDescriptions = [desc]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }
        let context = container.viewContext
        let repo = ThoughtRepository(context: context)
        CoreDataTestSupport.retain(container, context, repo)

        let draftId = UUID()
        let receipt = try repo.commitEditorContent(thoughtId: draftId, content: "临时草稿", createIfMissing: true)
        fresh.markDirty(isComposing: false)
        let rev = fresh.beginCommit()!
        fresh.finishCommitSuccess(revision: rev, thoughtId: receipt.thoughtId, createdNewRecord: receipt.createdNewRecord)

        XCTAssertEqual(fresh.shouldCleanupEmptyDraftOnExit(currentThoughtId: draftId, isCompletelyEmpty: true), draftId)
        XCTAssertNil(fresh.shouldCleanupEmptyDraftOnExit(currentThoughtId: draftId, isCompletelyEmpty: false))

        let store = makeStore()
        let result = await fresh.performDiscard(
            stagedFileNames: [],
            deleteThought: { try repo.delete($0) },
            clearRecovery: { await store.clear(sessionId: $0) },
            removeStagedImage: { await store.removeStagedImage($0) }
        )
        XCTAssertEqual(result, .succeeded(hadPersistedRecord: true))
        XCTAssertTrue(try repo.fetchAll().isEmpty, "清理空草稿后全部想法页不得留有空笔记")
        XCTAssertThrowsError(try repo.commitEditorContent(thoughtId: draftId, content: "", createIfMissing: true))

        // 3. 已有记录删空 → nil（保留既有 G1 保护）
        let existingId = UUID()
        let existing = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: existingId)
        XCTAssertNil(existing.shouldCleanupEmptyDraftOnExit(currentThoughtId: existingId, isCompletelyEmpty: true))

        // 4. 恢复草稿 → nil（按已有记录保护）
        let restored = ThoughtEditorSaveCoordinator(openedWithExistingThoughtId: nil)
        restored.markRestoredFromRecoveryDraft()
        XCTAssertNil(restored.shouldCleanupEmptyDraftOnExit(currentThoughtId: UUID(), isCompletelyEmpty: true))
    }
}
