//
//  ThoughtEditorSaveCoordinator.swift
//  Holo
//
//  想法编辑器保存状态机与会话归属/放弃安全协调器（2026-12-21 P0 体验改造 C）。
//  纯 Foundation/Combine，不依赖 SwiftUI/UIKit 视图层，支持独立单元测试可控回执与失败注入。
//

import Foundation
import Combine

/// 编辑器轻状态展示模型（C1）。
enum ThoughtEditorSaveStatus: Equatable {
    /// 空白新建未输入 / 打开已有未修改 / 「已保存到本机」短暂显示淡出后
    case idle
    /// 有未写入变更，等待自动保存
    case pendingAutoSave
    /// 正文正在写入本机
    case saving
    /// 图片正在加载或转正
    case processingImages
    /// 最新正文与全部附件均已在本机保存（绝不声称已完成 iCloud 同步）
    case savedLocally
    /// 正文保存失败（保留内容并提供原地重试）
    case saveFailed
    /// 仍有图片加载或转正失败（明确显示未保存张数，不报全部成功）
    case imageFailed(count: Int)

    var displayText: String? {
        switch self {
        case .idle:
            return nil
        case .pendingAutoSave:
            return String(localized: "自动保存")
        case .saving:
            return String(localized: "保存中…")
        case .processingImages:
            return String(localized: "图片处理中…")
        case .savedLocally:
            return String(localized: "已保存到本机")
        case .saveFailed:
            return String(localized: "未保存，请重试")
        case .imageFailed(let count):
            return String(localized: "有 \(count) 张图片未保存")
        }
    }

    var isFailure: Bool {
        switch self {
        case .saveFailed, .imageFailed:
            return true
        default:
            return false
        }
    }
}

/// 编辑器右上「…」菜单中唯一的破坏性动作决策（C2）。
enum ThoughtEditorDestructiveAction: Equatable {
    /// 全新空白且无会话记录，或恢复草稿尚未落库且无明确归属
    case none
    /// 本次新建会话放弃（hasPersistedRecord 决定确认文案与是否先软删）
    case discardNew(hasPersistedRecord: Bool)
    /// 打开已有记录 / 恢复草稿 / 无法证明属于本次新建，均按已有记录保护
    case deleteExisting
}

/// 放弃操作的结果
enum ThoughtEditorDiscardResult: Equatable {
    case succeeded(hadPersistedRecord: Bool)
    case ignored
    case failed
}

/// 删除已有记录操作的结果
enum ThoughtEditorDeleteResult: Equatable {
    case succeeded
    case ignored
    case failed
}

/// 独立保存状态观测器：仅由导航栏状态位与失败提示条订阅，
/// 避免 saveStatus 每次变化都触发 ThoughtEditorView 主体与 UITextView 重绘。
/// 所有写入均由 @MainActor 的 ThoughtEditorSaveCoordinator 驱动；不标 @MainActor
/// 以规避 Swift 运行时在嵌套 deinit 中的 swift_task_deinitOnExecutorMainActorBackDeploy 崩溃。
final class ThoughtEditorSaveStatusObserver: ObservableObject {
    @Published fileprivate(set) var saveStatus: ThoughtEditorSaveStatus = .idle

    nonisolated deinit {}
}

@MainActor
final class ThoughtEditorSaveCoordinator: ObservableObject {

    // MARK: - 会话归属不可变/单调事实

    /// 打开编辑器时传入的已有想法 ID（nil 表示新建入口打开）
    let openedWithExistingThoughtId: UUID?

    /// 本会话稳定恢复日志 ID
    let sessionId: UUID

    /// 是否曾经通过恢复横幅载入过历史草稿（一旦为 true，禁止推测归属、不提供放弃）
    @Published private(set) var didRestoreRecoveryDraft: Bool = false

    /// 仅当纯新建会话且未恢复草稿时，由本会话首次新建回执写入的记录 ID。
    @Published private(set) var createdThoughtIdByThisSession: UUID? = nil

    // MARK: - C1 保存状态机

    /// 细粒度状态发布对象（导航栏副标题与失败提示条直接观察它，不打扰编辑器输入区）
    let statusObserver = ThoughtEditorSaveStatusObserver()

    /// 兼容既有读写入口；实际发布隔离在 statusObserver 上
    private(set) var saveStatus: ThoughtEditorSaveStatus {
        get { statusObserver.saveStatus }
        set {
            guard statusObserver.saveStatus != newValue else { return }
            statusObserver.saveStatus = newValue
            let failed = (newValue == .saveFailed)
            if isSaveFailed != failed {
                isSaveFailed = failed
            }
        }
    }

    /// 仅在进入/离开正文保存失败态时发布（供主视图控制 interactiveDismissDisabled）
    @Published private(set) var isSaveFailed: Bool = false

    /// 每次本地变更（文字、样式、附件状态变化）递增，防止旧回执覆盖新状态
    private(set) var editRevision: UInt64 = 0

    /// 已确认成功落库并无在途图片的最高 revision
    private(set) var lastSavedRevision: UInt64 = 0

    /// 是否有未提交的本地修改
    private(set) var hasUnsavedChanges: Bool = false

    /// 是否正在进行中文拼音组字（非 @Published，变更不触发 SwiftUI 重绘）
    private(set) var isComposingIME: Bool = false

    /// 组字期间被推迟的自动保存（非 @Published）
    var autoSaveDeferredByComposition: Bool = false

    /// 组字期间到期的「已保存到本机」淡出，延后至组字结束后执行
    private var pendingFadeOutOnCompositionEnd: Bool = false

    /// 编辑器当前节点模型缓存（非 @Published，变更不触发 SwiftUI 重绘）
    var editorNodes: [HoloContentNode] = []

    /// 是否已收到过编辑器节点回调（区分「未编辑」与「删空」）
    var editorNodesLoaded: Bool = false

    /// 是否有图片加载中 / 转正在途
    private(set) var hasProcessingImages: Bool = false

    /// 当前失败的图片张数（加载失败 + 转正失败）
    private(set) var failedImageCount: Int = 0

    /// 是否有未转正的暂存图片
    private(set) var hasPendingStagedImages: Bool = false

    /// 短暂显示「已保存到本机」后的淡出任务（仅用于淡出 UI，绝不推断保存成功）
    nonisolated(unsafe) private var fadeOutTask: Task<Void, Never>? = nil

    /// 淡出延时（纳秒），测试可调短
    var savedFadeOutNanoseconds: UInt64 = 2_500_000_000

    // MARK: - C2 放弃 / 删除状态

    @Published private(set) var isDiscardConfirmPresented: Bool = false
    @Published private(set) var isDiscarding: Bool = false
    @Published private(set) var didDiscard: Bool = false
    @Published private(set) var isDeleting: Bool = false
    @Published private(set) var didDelete: Bool = false

    /// 放弃或删除已开始/已完成时，任何迟到自动保存、退出兜底、图片回调均须拦截
    var isTerminalOrDiscarding: Bool {
        isDiscarding || didDiscard || isDeleting || didDelete
    }

    /// 确认框打开期间暂停新的自动保存与新建落库
    var shouldPauseAutoSave: Bool {
        isDiscardConfirmPresented || isTerminalOrDiscarding
    }

    /// 确认正文文案必须与实际落库状态一致（标题已为「放弃这次记录？」）
    var discardConfirmMessage: String {
        if createdThoughtIdByThisSession != nil {
            return String(localized: "已保存的内容会移到最近删除，保留 30 天。未保存的修改和图片将丢失。")
        }
        return String(localized: "未保存的文字和图片将被丢弃。")
    }

    // MARK: - Init

    init(openedWithExistingThoughtId: UUID?, sessionId: UUID = UUID()) {
        self.openedWithExistingThoughtId = openedWithExistingThoughtId
        self.sessionId = sessionId
    }

    nonisolated deinit {
        fadeOutTask?.cancel()
    }

    // MARK: - C1 输入与图片状态

    /// 标记本地正文/样式发生变更：立即清除上次「已保存」提示并递增版本号。
    /// 组字中仅记录脏状态和递增版本，不改写 @Published saveStatus，避免 iOS 26 拼音组字中途触发导航栏重渲染。
    func markDirty(isComposing: Bool) {
        guard !isTerminalOrDiscarding else { return }
        editRevision &+= 1
        hasUnsavedChanges = true
        isComposingIME = isComposing
        cancelFadeOut()
        guard !isComposing else { return }
        // 新输入使旧「已保存到本机」或在途 saving 提示立即失效，改为等待新一轮自动保存
        if saveStatus == .savedLocally || saveStatus == .idle || saveStatus == .saveFailed || saveStatus == .saving {
            saveStatus = .pendingAutoSave
        }
    }

    /// 更新组字状态；组字结束且仍有未保存修改时再刷新状态位，或补做被推迟的状态淡出
    func updateComposing(_ composing: Bool) {
        isComposingIME = composing
        guard !isTerminalOrDiscarding, !composing else { return }
        if pendingFadeOutOnCompositionEnd {
            pendingFadeOutOnCompositionEnd = false
            if saveStatus == .savedLocally && !hasUnsavedChanges && !hasProcessingImages && failedImageCount == 0 {
                saveStatus = .idle
                return
            }
        }
        guard hasUnsavedChanges, !hasProcessingImages, failedImageCount == 0 else { return }
        if saveStatus == .savedLocally || saveStatus == .idle || saveStatus == .saveFailed || saveStatus == .saving {
            saveStatus = .pendingAutoSave
        }
    }

    /// 同步图片管线状态（加载中/上传中、失败张数、暂存未转正）
    func updateImageState(
        inFlightCount: Int,
        isUploading: Bool,
        failedCount: Int,
        pendingStagedCount: Int
    ) {
        guard !isTerminalOrDiscarding else { return }
        let wasProcessing = hasProcessingImages
        let oldFailed = failedImageCount
        hasProcessingImages = (inFlightCount > 0) || isUploading
        failedImageCount = failedCount
        hasPendingStagedImages = pendingStagedCount > 0

        if hasProcessingImages {
            cancelFadeOut()
            saveStatus = .processingImages
        } else if failedImageCount > 0 {
            cancelFadeOut()
            saveStatus = .imageFailed(count: failedImageCount)
        } else if oldFailed > 0 || wasProcessing {
            // 失败图已移除或图片处理完成：重新评估当前正文保存状态
            if hasUnsavedChanges {
                saveStatus = .pendingAutoSave
            } else if lastSavedRevision == editRevision && lastSavedRevision > 0 && !hasPendingStagedImages {
                transitionToSavedLocally()
            } else if case .processingImages = saveStatus {
                saveStatus = .idle
            } else if case .imageFailed = saveStatus {
                saveStatus = .idle
            }
        }
    }

    /// 发起一次正文落库前调用，返回本次提交捕获的版本令牌。
    /// 若当前处于暂停/放弃/删除中，返回 nil 阻止启动新写入。
    func beginCommit() -> UInt64? {
        guard !shouldPauseAutoSave else { return nil }
        let rev = editRevision
        cancelFadeOut()
        saveStatus = .saving
        return rev
    }

    /// 正文提交回执到达（严格比对 revision，防止旧回执晚到覆盖新状态）。
    func finishCommitSuccess(
        revision: UInt64,
        thoughtId: UUID,
        createdNewRecord: Bool
    ) {
        // 仅当纯新建会话且未恢复草稿、并且仓储确认是新建落库时，才认领该记录归属
        if createdNewRecord,
           openedWithExistingThoughtId == nil,
           !didRestoreRecoveryDraft,
           !didDelete {
            createdThoughtIdByThisSession = thoughtId
        }

        guard !isTerminalOrDiscarding else { return }

        // 过时回执：用户在本笔提交在途期间又做了新修改，绝不能把状态刷回「已保存」
        guard revision == editRevision else {
            if !hasProcessingImages && failedImageCount == 0 {
                saveStatus = .pendingAutoSave
            }
            return
        }

        lastSavedRevision = revision
        hasUnsavedChanges = false

        // 图片尚未处理完或仍有失败/暂存未转正时，绝不能报全部「已保存到本机」
        if hasProcessingImages {
            saveStatus = .processingImages
        } else if failedImageCount > 0 {
            saveStatus = .imageFailed(count: failedImageCount)
        } else if hasPendingStagedImages {
            saveStatus = .processingImages
        } else {
            transitionToSavedLocally()
        }
    }

    /// 正文提交失败回执到达（过时失败不覆盖已更新的成功态）。
    func finishCommitFailure(revision: UInt64) {
        guard !isTerminalOrDiscarding else { return }
        guard revision == editRevision else { return }
        cancelFadeOut()
        saveStatus = .saveFailed
    }

    /// 当用户无实质修改（如空白新建返回或撤回原文）时复位为 idle
    func resetToIdleIfClean() {
        guard !isTerminalOrDiscarding else { return }
        guard !hasUnsavedChanges && !hasProcessingImages && failedImageCount == 0 else { return }
        cancelFadeOut()
        saveStatus = .idle
    }

    /// 当新建会话被完全清空或内容撤回原文（且无图片/失败在途）时，清除脏标记并复位为 idle
    func resetToIdleAfterClearingToEmpty() {
        guard !isTerminalOrDiscarding else { return }
        guard !hasProcessingImages && failedImageCount == 0 && !hasPendingStagedImages else { return }
        hasUnsavedChanges = false
        cancelFadeOut()
        saveStatus = .idle
    }

    /// 判断退出时是否需要清理本会话自动保存产生的空草稿。
    /// 仅当纯新建会话（未恢复历史草稿、未进入放弃/删除终态）、记录确实由本会话新建且此刻完全为空时返回记录 ID。
    func shouldCleanupEmptyDraftOnExit(currentThoughtId: UUID?, isCompletelyEmpty: Bool) -> UUID? {
        guard isCompletelyEmpty,
              openedWithExistingThoughtId == nil,
              !didRestoreRecoveryDraft,
              !isTerminalOrDiscarding,
              let ownedId = createdThoughtIdByThisSession,
              ownedId == currentThoughtId else {
            return nil
        }
        return ownedId
    }

    private func transitionToSavedLocally() {
        saveStatus = .savedLocally
        cancelFadeOut()
        let delay = savedFadeOutNanoseconds
        fadeOutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.saveStatus == .savedLocally else { return }
                if self.isComposingIME {
                    self.pendingFadeOutOnCompositionEnd = true
                    return
                }
                self.saveStatus = .idle
            }
        }
    }

    private func cancelFadeOut() {
        fadeOutTask?.cancel()
        fadeOutTask = nil
        pendingFadeOutOnCompositionEnd = false
    }

    // MARK: - C2 归属判断

    /// 恢复横幅载入草稿后调用：按已有记录保护，禁止推测归属并提供放弃入口。
    func markRestoredFromRecoveryDraft() {
        didRestoreRecoveryDraft = true
    }

    /// 计算「…」菜单中唯一的破坏性动作。
    func destructiveMenuAction(
        currentThoughtId: UUID?,
        hasAnySessionArtifact: Bool
    ) -> ThoughtEditorDestructiveAction {
        // 1. 打开已有记录 → 只显示「删除想法」
        if openedWithExistingThoughtId != nil {
            return .deleteExisting
        }

        // 2. 恢复草稿或无法证明当前记录属于本会话新建 → 按已有记录保护
        if didRestoreRecoveryDraft {
            return currentThoughtId != nil ? .deleteExisting : .none
        }
        if let currentThoughtId, createdThoughtIdByThisSession != currentThoughtId {
            return .deleteExisting
        }

        // 3. 纯新建且已在本会话自动保存落库 → 放弃并提示移入最近删除
        if createdThoughtIdByThisSession != nil {
            return .discardNew(hasPersistedRecord: true)
        }

        // 4. 纯新建尚未落库，但已有文字/图片/头图 → 放弃未保存内容
        if hasAnySessionArtifact {
            return .discardNew(hasPersistedRecord: false)
        }

        // 5. 全新空白 → 不显示放弃
        return .none
    }

    // MARK: - C2 放弃确认与安全执行

    func beginDiscardConfirmation() {
        guard !isTerminalOrDiscarding else { return }
        isDiscardConfirmPresented = true
    }

    func cancelDiscardConfirmation() {
        guard !isDiscarding && !didDiscard && !didDelete else { return }
        isDiscardConfirmPresented = false
    }

    /// 数据安全顺序（C2）：
    /// 1. 立即锁死防连点、自动保存、退出补写与迟到图片回调；
    /// 2. 若本会话已落库，先执行软删；失败则解锁并保留恢复记录/暂存图，绝不提前清理；
    /// 3. 确认无记录或软删成功后，再清理本会话的恢复日志与本会话 staged 文件。
    func performDiscard(
        stagedFileNames: [String],
        deleteThought: (UUID) throws -> Void,
        clearRecovery: (UUID) async -> Void,
        removeStagedImage: (String) async -> Void
    ) async -> ThoughtEditorDiscardResult {
        guard !isDiscarding && !didDiscard && !didDelete else { return .ignored }
        isDiscarding = true
        isDiscardConfirmPresented = false
        cancelFadeOut()

        let ownedId = createdThoughtIdByThisSession
        if let ownedId {
            do {
                try deleteThought(ownedId)
            } catch {
                // 软删失败：完整保留编辑器、正文、暂存图与恢复记录，恢复保存能力
                isDiscarding = false
                return .failed
            }
        }

        didDiscard = true
        await clearRecovery(sessionId)
        for fileName in stagedFileNames {
            await removeStagedImage(fileName)
        }
        return .succeeded(hadPersistedRecord: ownedId != nil)
    }

    /// 修正既有删除顺序：先软删成功，再清理本会话恢复记录与本会话 staged 文件。
    func performDeleteExisting(
        thoughtId: UUID,
        stagedFileNames: [String],
        deleteThought: (UUID) throws -> Void,
        clearRecovery: (UUID) async -> Void,
        removeStagedImage: (String) async -> Void
    ) async -> ThoughtEditorDeleteResult {
        guard !isDeleting && !didDelete && !isDiscarding && !didDiscard else { return .ignored }
        isDeleting = true
        cancelFadeOut()

        do {
            try deleteThought(thoughtId)
        } catch {
            // 删除失败：保留编辑器与恢复记录，允许重试
            isDeleting = false
            return .failed
        }

        didDelete = true
        await clearRecovery(sessionId)
        for fileName in stagedFileNames {
            await removeStagedImage(fileName)
        }
        return .succeeded
    }
}
