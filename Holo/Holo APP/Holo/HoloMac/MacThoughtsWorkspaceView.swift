//
//  MacThoughtsWorkspaceView.swift
//  HoloMac
//
//  想法模块三栏浏览工作台（Scheme B 纸本三栏：主题/#标签纸本栏 + 列表栏 + 阅读/编辑栏）
//
//  - 侧栏：同色系暖纸/炭墨纸本范围树（不再使用 macOS 蓝灰毛玻璃 List(.sidebar)）；
//    数据层全量复用 iOS 侧栏（ThoughtBrowseScope 范围唯一事实源、
//    ThoughtSidebarTagTreeBuilder 标签树、ThoughtSidebarPreference 置顶/展开本机导航偏好）
//  - 中栏：MacThoughtListColumnView（纸底紧凑行 + Repository 谓词）
//  - 右栏：阅读 / 就地编辑。点「编辑」或 ⌘N，编辑器直接占满右栏；
//    完成 / Esc 回到阅读态。保存走 +EditorCommit 管线，列表经
//    .thoughtDataDidChange 通知自动刷新。
//  AI 整理（Phase E）：中栏列表头「⋯ → 发现新主题」触发跨想法归并确认。
//

import SwiftUI
import Combine
import CoreData
import OSLog

// MARK: - 浏览模型

/// 中栏列表数据源。范围 → 查询与 ThoughtListView.reloadByDrawer 同一套
/// Repository 谓词（fetchAll / fetchThoughts(byTopic:) / fetchThoughtsByUserTag /
/// fetchArchived）；「全部想法」下搜索直接走 ThoughtRepository.search 的既有
/// 谓词，其余范围内沿同一 CONTAINS 语义做内存过滤（范围与搜索叠加不退回全库）。
/// 不显式标 @MainActor：工程默认 MainActor 隔离 + InferIsolatedConformances 下，
/// 显式标注会把 ObservableObject conformance 变成隔离 conformance 而无法满足。
final class MacThoughtsBrowserModel: ObservableObject {

    private static let logger = Logger(subsystem: "com.holo.app", category: "MacThoughtsWorkspace")

    @Published var scope: ThoughtBrowseScope = .all
    @Published var searchText: String = ""
    @Published var sortOption: ThoughtSortOption = .createdAtDescending
    @Published private(set) var thoughts: [Thought] = []
    /// 首次加载完成标志（避免入场时空态先闪现，同 ThoughtListView 口径）
    @Published private(set) var hasLoadedOnce = false
    /// 是否正在后台搜索
    @Published private(set) var isSearching = false
    /// 是否还有更多分页
    @Published private(set) var hasMore = false
    /// 当前命中总条数（列表头展示用，分页水合时仍显示完整条数）
    @Published private(set) var totalCount: Int = 0
    /// P0 卡片分级判定输入：用户认可标签集合（与 reloadByDrawer 同源）
    @Published private(set) var recognizedTagKeys: Set<String> = []
    /// 主题 id → 标题缓存（中栏范围标题显示用）
    @Published var topicTitleCache: [UUID: String] = [:]

    private let thoughtRepository = ThoughtRepository()
    private let topicRepository = TopicRepository()
    private let pageSize = 80
    private var rawPageOffset: Int = 0
    private var pagedMatchedIDs: [UUID]? = nil
    private var pagedConsumedIDCount: Int = 0
    private var isLoadingMore: Bool = false
    private var queryVersion: UInt64 = 0
    /// 刷新节流任务（AI 整理/iCloud 同步与输入防抖）
    private var reloadTask: Task<Void, Never>?

    /// 搜索输入与通知刷新的统一节流入口（90ms 内合并，后台索引检索不阻塞主线程）
    func scheduleReload() {
        reloadTask?.cancel()
        queryVersion &+= 1
        let capturedVersion = queryVersion
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            isSearching = true
        }
        reloadTask = Task {
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !Task.isCancelled else { return }
            await reloadAsync(version: capturedVersion)
        }
    }

    func reload() {
        reloadTask?.cancel()
        queryVersion &+= 1
        let capturedVersion = queryVersion
        reloadTask = Task {
            await reloadAsync(version: capturedVersion)
        }
    }

    func loadNextPageIfNeeded() {
        guard hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        if let ids = pagedMatchedIDs {
            var cursor = pagedConsumedIDCount
            var existing = Set(thoughts.map(\.id))
            var appended: [Thought] = []

            while cursor < ids.count && appended.count < pageSize {
                let remaining = pageSize - appended.count
                let end = min(cursor + remaining, ids.count)
                let nextIDs = Array(ids[cursor..<end])
                cursor = end
                let batch = (try? thoughtRepository.fetchByIDsOrdered(
                    nextIDs,
                    includeArchived: scope == .archived
                )) ?? []
                for item in batch where existing.insert(item.id).inserted {
                    appended.append(item)
                }
            }
            if !appended.isEmpty {
                thoughts.append(contentsOf: appended)
            }
            pagedConsumedIDCount = cursor
            hasMore = cursor < ids.count
        } else if scope == .all, searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let existing = Set(thoughts.map(\.id))
            if let page = try? thoughtRepository.fetchPage(
                limit: pageSize,
                rawOffset: rawPageOffset,
                sortBy: sortOption,
                seenIDs: existing
            ) {
                thoughts.append(contentsOf: page.items)
                rawPageOffset = page.nextRawOffset
                hasMore = page.hasMore
            } else {
                hasMore = false
            }
        } else {
            hasMore = false
        }
    }

    private func reloadAsync(version: UInt64) async {
        guard CoreDataStack.shared.isReady else { return }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .topic(let topicId) = scope,
           topicTitleCache[topicId] == nil,
           let topic = try? topicRepository.fetchTopicById(topicId) {
            topicTitleCache[topicId] = topic.title
        }

        // 默认「全部想法」无搜索：首批稳定游标分页快路径（免疫同步副本）
        if scope == .all && query.isEmpty {
            let page = (try? thoughtRepository.fetchPage(limit: pageSize, rawOffset: 0, sortBy: sortOption))
                ?? ThoughtRepository.ThoughtPageBatch(items: [], nextRawOffset: 0, hasMore: false)
            guard version == queryVersion else { return }
            thoughts = page.items
            rawPageOffset = page.nextRawOffset
            pagedMatchedIDs = nil
            pagedConsumedIDCount = 0
            hasMore = page.hasMore
            totalCount = (try? thoughtRepository.countAllActive()) ?? page.items.count
            isSearching = false
            hasLoadedOnce = true
            Task.detached(priority: .utility) { [weak self] in
                await ThoughtSearchIndex.shared.warmUpIfNeeded()
                let names = await ThoughtSearchIndex.shared.fetchUserRecognizedTagNamesAsync()
                let keys = Set(names.map { ThoughtTagNormalizer.key($0) })
                await MainActor.run {
                    self?.recognizedTagKeys = keys
                }
            }
            return
        }

        // 搜索或范围筛选：后台 ThoughtSearchIndex 异步检索 + 游标分页水合
        let searchScope: ThoughtSearchScope
        switch scope {
        case .all: searchScope = .all
        case .topic(let id): searchScope = .topic(id)
        case .userTag(let key): searchScope = .userTag(key)
        case .archived: searchScope = .archived
        }
        let sortOrder: ThoughtSearchSortOrder
        switch sortOption {
        case .createdAtDescending: sortOrder = .createdAtDescending
        case .createdAtAscending: sortOrder = .createdAtAscending
        case .updatedAtDescending: sortOrder = .updatedAtDescending
        case .mood: sortOrder = .mood
        }

        let req = ThoughtSearchRequest(
            queryVersion: version,
            query: query,
            scope: searchScope,
            sortOrder: sortOrder,
            recognizedTagKeys: recognizedTagKeys,
            topicConfirmationThreshold: ThoughtRepository.topicConfirmationThreshold
        )
        let res = await ThoughtSearchIndex.shared.search(req)
        guard !Task.isCancelled, res.queryVersion == queryVersion else { return }

        let firstBatchIDs = Array(res.matchedIDs.prefix(pageSize))
        let hydrated = (try? thoughtRepository.fetchByIDsOrdered(firstBatchIDs, includeArchived: scope == .archived)) ?? []
        thoughts = hydrated
        pagedMatchedIDs = res.matchedIDs
        pagedConsumedIDCount = firstBatchIDs.count
        totalCount = res.totalCount
        hasMore = firstBatchIDs.count < res.matchedIDs.count
        isSearching = false
        hasLoadedOnce = true
    }
}

// MARK: - 工作台根视图

struct MacThoughtsWorkspaceView: View {

    private static let logger = Logger(subsystem: "com.holo.app", category: "MacThoughtsWorkspace")

    @ObservedObject var model: MacThoughtsBrowserModel
    /// 主内容区可用宽度（窗口过窄时自动收起左侧范围栏）
    @Environment(\.holoContentWidth) private var workspaceContentWidth
    /// 用户主动展开/收起左侧范围栏偏好
    @AppStorage("mac.thoughtsScopeVisible") private var isScopeTreeVisible = true
    /// 信息流内当前正在就地编辑的想法 ID（nil = 无卡片处于编辑态）
    @State private var inlineEditingThoughtId: UUID?
    /// 顶部快记框发布后重置 token（清空输入框准备写下一条）
    @State private var composerResetToken = UUID()
    /// ⌘N 时自动把光标落入顶部快记框
    @State private var composerAutoFocus = false
    /// 搜索框焦点（⌘F 聚焦）
    @FocusState private var searchFieldFocused: Bool

    // MARK: - AI 整理 & 弹窗

    @ObservedObject private var convergenceJob = ThoughtTagConvergenceJob.shared
    @State private var showConvergence = false
    @State private var pendingConfirmationCount: Int = 0
    @State private var showConfirmationQueue = false
    @State private var deleteConfirmThought: Thought?
    @State private var shareCardThought: Thought?
    @State private var galleryRequest: MacThoughtGalleryRequest?

    // MARK: - 本地库加载终态失败恢复引导

    @State private var storeRecoveryMessage: String?
    @State private var confirmRepullFromRecovery = false
    @State private var showRepullFromRecovery = false
    @State private var showNarrowScopePopover = false
    @State private var referencedThoughtRequest: MacThoughtEditorRequest?
    @State private var referencedTaskId: UUID?

    private let topicRepository = TopicRepository()
    private let thoughtRepository = ThoughtRepository()

    private var effectiveContentWidth: CGFloat {
        workspaceContentWidth ?? 1000
    }

    private var shouldShowScopeTree: Bool {
        isScopeTreeVisible && effectiveContentWidth >= 760
    }

    private var scopeTitle: String {
        switch model.scope {
        case .all: return String(localized: "全部想法")
        case .topic(let topicId): return model.topicTitleCache[topicId] ?? String(localized: "主题")
        case .userTag(let pathKey):
            return "#" + pathKey.split(separator: "/").map(String.init).joined(separator: "/")
        case .archived: return String(localized: "已归档")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            streamHeader

            HStack(spacing: 0) {
                if shouldShowScopeTree {
                    MacThoughtsSidebar(model: model)
                        .frame(width: 220)
                        .frame(maxHeight: .infinity)

                    Rectangle()
                        .fill(Color.holoToolBorder.opacity(0.6))
                        .frame(width: 0.5)
                        .ignoresSafeArea()
                }

                streamColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.holoToolBackground)
        .sheet(item: unifiedSheetBinding, onDismiss: handleUnifiedSheetDismiss) { sheet in
            unifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        .overlay {
            if let storeRecoveryMessage {
                MacStoreRecoveryOverlay(
                    failureText: storeRecoveryMessage,
                    cloudRepullAvailable: CloudKitRuntimeAvailability.isAvailable,
                    onRepull: { confirmRepullFromRecovery = true })
            }
        }
        .confirmationDialog(
            "删除这条想法？",
            isPresented: Binding(
                get: { deleteConfirmThought != nil },
                set: { if !$0 { deleteConfirmThought = nil } }),
            titleVisibility: .visible,
            presenting: deleteConfirmThought
        ) { thought in
            Button("删除", role: .destructive) {
                deleteThought(thought)
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text(String(localized: "删除后将进入回收站并保留 30 天，可在「设置 → 数据管理 → 最近删除」中恢复。"))
        }
        .confirmationDialog(
            "从 iCloud 重新拉取全部数据",
            isPresented: $confirmRepullFromRecovery,
            titleVisibility: .visible
        ) {
            Button("开始拉取", role: .destructive) {
                showRepullFromRecovery = true
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机当前数据将被删除，并用 iCloud 云端数据完整替换。开始前会自动备份本机数据，完成后可一键恢复。此过程需要保持网络连接，可能需要几分钟，期间不建议使用其他功能。")
        }
        .task {
            CoreDataStack.shared.prepareIfNeeded()
            CloudImportRelay.shared.start()
            if CloudKitRuntimeAvailability.isAvailable {
                Task { await ICloudSyncStatusService.shared.warmUpAccountStatus() }
            }
            await CoreDataStack.shared.waitUntilReady()
            refreshStoreRecoveryState()
            model.reload()
            loadPendingConfirmationCount()
        }
        .onChange(of: model.searchText) { _, _ in
            model.scheduleReload()
        }
        .onChange(of: model.sortOption) { _, _ in
            model.reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .thoughtDataDidChange)) { _ in
            model.scheduleReload()
            loadPendingConfirmationCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: .holoCloudDataDidSync)) { _ in
            model.scheduleReload()
            refreshStoreRecoveryState()
        }
        .onReceive(HoloShortcutBus.shared.$lastEvent.dropFirst()) { event in
            guard let action = event?.action else { return }
            switch action {
            case .newItemAtCurrentModule:
                if model.scope == .archived {
                    model.scope = .all
                }
                inlineEditingThoughtId = nil
                composerAutoFocus = true
                composerResetToken = UUID()
            case .searchInCurrentModule:
                searchFieldFocused = true
            default:
                break
            }
        }
        .onChange(of: model.scope) { _, _ in
            inlineEditingThoughtId = nil
            showNarrowScopePopover = false
            model.reload()
        }
    }

    private enum MacThoughtsSheet: Identifiable {
        case convergence
        case confirmationQueue
        case shareCard(Thought)
        case gallery(MacThoughtGalleryRequest)
        case referencedThought(MacThoughtEditorRequest)
        case referencedTask(UUID)
        case repullFromRecovery

        var id: String {
            switch self {
            case .convergence: return "convergence"
            case .confirmationQueue: return "confirmationQueue"
            case .shareCard(let t): return "share-\(t.id.uuidString)"
            case .gallery(let req): return "gallery-\(req.id)"
            case .referencedThought(let req): return "refThought-\(req.id)"
            case .referencedTask(let id): return "refTask-\(id.uuidString)"
            case .repullFromRecovery: return "repull"
            }
        }
    }

    private var unifiedSheetBinding: Binding<MacThoughtsSheet?> {
        Binding(
            get: {
                if showConvergence { return .convergence }
                if showConfirmationQueue { return .confirmationQueue }
                if let t = shareCardThought { return .shareCard(t) }
                if let req = galleryRequest { return .gallery(req) }
                if let req = referencedThoughtRequest { return .referencedThought(req) }
                if let id = referencedTaskId { return .referencedTask(id) }
                if showRepullFromRecovery { return .repullFromRecovery }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if showConvergence { showConvergence = false; return }
                if showConfirmationQueue { showConfirmationQueue = false; return }
                if shareCardThought != nil { shareCardThought = nil; return }
                if galleryRequest != nil { galleryRequest = nil; return }
                if referencedThoughtRequest != nil { referencedThoughtRequest = nil; return }
                if referencedTaskId != nil { referencedTaskId = nil; return }
                if showRepullFromRecovery { showRepullFromRecovery = false; return }
            }
        )
    }

    private func handleUnifiedSheetDismiss() {
        loadPendingConfirmationCount()
        refreshStoreRecoveryState()
    }

    @ViewBuilder
    private func unifiedSheetContent(_ sheet: MacThoughtsSheet) -> some View {
        switch sheet {
        case .convergence:
            ConvergenceConfirmView(
                job: convergenceJob,
                topicRepository: topicRepository,
                rejectionRepository: ConvergenceRejectionRepository())
                .frame(minWidth: 460, minHeight: 560)
        case .confirmationQueue:
            TopicConfirmationQueueView(
                thoughtRepository: thoughtRepository,
                topicRepository: topicRepository,
                onQueueDrained: { loadPendingConfirmationCount() })
                .frame(minWidth: 460, minHeight: 520)
        case .shareCard(let thought):
            ThoughtShareSheet(thought: thought)
                .frame(minWidth: 480, minHeight: 640)
        case .gallery(let req):
            ThoughtGalleryView(
                attachments: req.thought.sortedAttachments,
                startIndex: req.startIndex)
                .frame(minWidth: 640, minHeight: 520)
        case .referencedThought(let req):
            MacThoughtEditorView(
                editingThoughtId: req.thoughtId,
                onSave: { model.reload() }
            )
            .frame(minWidth: 520, minHeight: 460)
        case .referencedTask(let taskId):
            if let task = TodoRepository.shared.findTask(by: taskId) {
                TaskDetailView(task: task, repository: TodoRepository.shared)
                    .holoMacSheetContainer(minWidth: 520, idealWidth: 580, minHeight: 540, idealHeight: 640)
            } else {
                VStack(spacing: 12) {
                    Text(String(localized: "关联任务已删除或不可用"))
                        .font(.holoEditorialSerif(size: 15))
                        .foregroundColor(.holoToolTextSecondary)
                    Button(String(localized: "关闭")) {
                        referencedTaskId = nil
                    }
                    .buttonStyle(.holoSecondary)
                }
                .padding(32)
                .frame(minWidth: 320, minHeight: 160)
                .background(Color.holoToolBackground)
            }
        case .repullFromRecovery:
            CloudRepullView()
                .frame(minWidth: 520, minHeight: 640)
                .task {
                    await CloudRepullService.shared.start()
                }
        }
    }

    // MARK: - 主信息流（flomo 风格：顶部快记盒 + 完整可读卡片流 + 点击就地编辑）

    private var streamColumn: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if pendingConfirmationCount > 0 {
                            pendingConfirmationBanner
                        }

                        // 顶部常驻快记输入框（归档视图下隐藏）
                        if model.scope != .archived {
                            MacThoughtEditorView(
                                editingThoughtId: nil,
                                autoFocusOnAppear: composerAutoFocus,
                                isInlineWorkspace: true,
                                isCompactCard: true,
                                onSubmitted: { _ in
                                    composerAutoFocus = false
                                    composerResetToken = UUID()
                                    model.reload()
                                },
                                onBrowseTag: { path in
                                    model.scope = .userTag(
                                        pathKey: ThoughtTagNormalizer.key(ThoughtTagNormalizer.displayPath(path)))
                                })
                                .id("composer-\(composerResetToken.uuidString)")
                        }

                        if model.thoughts.isEmpty, model.hasLoadedOnce {
                            emptyStreamState
                        } else {
                            LazyVStack(spacing: 12) {
                                ForEach(model.thoughts.renderable, id: \.id) { thought in
                                    if inlineEditingThoughtId == thought.id {
                                        MacThoughtEditorView(
                                            editingThoughtId: thought.id,
                                            autoFocusOnAppear: true,
                                            isInlineWorkspace: true,
                                            isCompactCard: true,
                                            onCancel: {
                                                inlineEditingThoughtId = nil
                                            },
                                            onBrowseTag: { path in
                                                inlineEditingThoughtId = nil
                                                model.scope = .userTag(
                                                    pathKey: ThoughtTagNormalizer.key(ThoughtTagNormalizer.displayPath(path)))
                                            },
                                            onArchiveThought: { item in
                                                inlineEditingThoughtId = nil
                                                toggleArchiveThought(item)
                                            },
                                            onDeleteThought: { deletedId in
                                                if inlineEditingThoughtId == deletedId {
                                                    inlineEditingThoughtId = nil
                                                }
                                            },
                                            onFinish: {
                                                inlineEditingThoughtId = nil
                                                model.reload()
                                            })
                                            .id("edit-\(thought.id.uuidString)")
                                    } else {
                                        MacThoughtFeedCard(
                                            thought: thought,
                                            onBeginEdit: {
                                                inlineEditingThoughtId = thought.id
                                            },
                                            onTagTap: { tagName in
                                                model.scope = .userTag(
                                                    pathKey: ThoughtTagNormalizer.key(ThoughtTagNormalizer.displayPath(tagName)))
                                            },
                                            onOpenReference: { noteId in
                                                referencedThoughtRequest = MacThoughtEditorRequest(thoughtId: noteId)
                                            },
                                            onOpenTaskMark: { taskId in
                                                referencedTaskId = taskId
                                            },
                                            onOpenTopic: { topic in
                                                model.scope = .topic(topic.id)
                                            },
                                            onArchive: { toggleArchiveThought(thought) },
                                            onShareCard: { shareCardThought = thought },
                                            onDelete: { deleteConfirmThought = thought },
                                            onOpenGallery: { index in
                                                galleryRequest = MacThoughtGalleryRequest(thought: thought, startIndex: index)
                                            })
                                            .id(thought.id)
                                            .onAppear {
                                                if model.hasMore, thought.id == model.thoughts.last?.id {
                                                    model.loadNextPageIfNeeded()
                                                }
                                            }
                                    }
                                }

                                if model.hasMore {
                                    Color.clear
                                        .frame(height: 1)
                                        .onAppear {
                                            model.loadNextPageIfNeeded()
                                        }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 740, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.top, 16)
                    .padding(.bottom, 40)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .onChange(of: composerResetToken) { _, _ in
                    if composerAutoFocus {
                        withAnimation(HoloAnimation.quick) {
                            scrollProxy.scrollTo("composer-\(composerResetToken.uuidString)", anchor: .top)
                        }
                    }
                }
            }
        }
        .background(Color.holoToolBackground)
    }

    private var streamHeader: some View {
        HoloMacWorkspaceHeader {
            HStack(spacing: 10) {
                if effectiveContentWidth >= 760 {
                    HoloMacHeaderGhostButton(
                        title: String(localized: "目录"),
                        systemName: "list.bullet.indent",
                        foregroundColor: shouldShowScopeTree ? .holoToolText : .holoToolTextSecondary
                    ) {
                        withAnimation(HoloAnimation.snappy) {
                            isScopeTreeVisible.toggle()
                        }
                    }
                    .help(shouldShowScopeTree ? String(localized: "隐藏想法目录") : String(localized: "显示想法目录"))
                } else {
                    HoloMacHeaderGhostButton(
                        title: String(localized: "目录"),
                        systemName: "list.bullet.indent",
                        foregroundColor: showNarrowScopePopover ? .holoToolText : .holoToolTextSecondary
                    ) {
                        showNarrowScopePopover.toggle()
                    }
                    .help(String(localized: "切换想法目录"))
                    .popover(isPresented: $showNarrowScopePopover, arrowEdge: .bottom) {
                        MacThoughtsSidebar(model: model)
                            .frame(width: 240, height: 420)
                            .background(Color.holoToolBackground)
                    }
                }

                Rectangle()
                    .fill(Color.holoToolBorder)
                    .frame(width: 0.5, height: 14)

                HoloMacHeaderTitle(
                    title: scopeTitle,
                    subtitle: String(localized: "\(model.totalCount) 条")
                )
            }
        } trailing: {
            HStack(spacing: 8) {
                // 搜索框
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundColor(.holoTextPlaceholder)

                    TextField(String(localized: "搜索想法 ⌘F"), text: $model.searchText)
                        .focused($searchFieldFocused)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .foregroundColor(.holoToolText)
                        .accessibilityIdentifier("mac.thought.searchField")

                    if !model.searchText.isEmpty {
                        Button {
                            model.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(.holoTextPlaceholder)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.holoToolInset)
                )
                .frame(width: 200)

                // 排序
                Menu {
                    ForEach([ThoughtSortOption.createdAtDescending, .createdAtAscending, .updatedAtDescending], id: \.self) { option in
                        Button {
                            model.sortOption = option
                        } label: {
                            if model.sortOption == option {
                                Label(Self.sortTitle(option), systemImage: "checkmark")
                            } else {
                                Text(Self.sortTitle(option))
                            }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .holoHover()
                .help(String(localized: "排序方式"))

                // AI 整理
                Menu {
                    Button(action: startTopicConvergence) {
                        Label(String(localized: "发现新主题"), systemImage: "smallcircle.filled.circle")
                    }
                    .accessibilityIdentifier("mac.thought.discoverTopicsButton")

                    if pendingConfirmationCount > 0 {
                        Button {
                            showConfirmationQueue = true
                        } label: {
                            Label(String(localized: "查看待确认的主题归属"), systemImage: "checklist")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(width: 28, height: 28)
                        .overlay(alignment: .topTrailing) {
                            if pendingConfirmationCount > 0 {
                                Circle()
                                    .fill(Color.holoToolAction)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 1, y: 1)
                            }
                        }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .holoHover()
                .help(String(localized: "AI 整理"))
            }
        }
    }

    private var pendingConfirmationBanner: some View {
        Button {
            showConfirmationQueue = true
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.holoToolAction)
                    .frame(width: 6, height: 6)
                Text(String(localized: "AI 有 \(pendingConfirmationCount) 条主题归属想跟你确认"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.holoToolText)
                Spacer()
                Text(String(localized: "去看看"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.holoToolAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.holoToolSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .holoHover()
    }

    private var emptyStreamState: some View {
        let isSearching = !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty
        let emptyMessage: String = {
            if isSearching {
                return String(localized: "没有找到相关想法")
            }
            if model.scope == .archived {
                return String(localized: "还没有已归档的想法")
            }
            return String(localized: "这里还没有想法，直接在上方输入框写下第一条吧")
        }()
        return VStack(spacing: 10) {
            Text(emptyMessage)
                .font(.holoEditorialSerif(size: 15))
                .foregroundColor(.holoToolTextSecondary)
            if ICloudSyncStatusService.shared.isInitialSyncPending {
                Text(String(localized: "正在从 iCloud 恢复数据，稍等片刻就会显示"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoTextPlaceholder)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
    }

    private static func sortTitle(_ option: ThoughtSortOption) -> String {
        switch option {
        case .createdAtDescending: return String(localized: "最新创建")
        case .createdAtAscending: return String(localized: "最早创建")
        case .updatedAtDescending: return String(localized: "最近更新")
        case .mood: return String(localized: "心情")
        }
    }

    private func loadPendingConfirmationCount() {
        guard CoreDataStack.shared.isReady else { return }
        pendingConfirmationCount =
            (try? thoughtRepository.fetchThoughtsPendingTopicConfirmation().count) ?? 0
    }

    /// 库加载终态复查：失败已定 → 盖恢复引导层；恢复成功（重拉重建）→ 收掉引导层并重载
    private func refreshStoreRecoveryState() {
        if CoreDataStack.shared.isReady {
            guard storeRecoveryMessage != nil else { return }
            storeRecoveryMessage = nil
            model.reload()
        } else if let error = CoreDataStack.shared.storeLoadError() {
            storeRecoveryMessage = error.localizedDescription
        }
    }

    private func startTopicConvergence() {
        showConvergence = true
        if case .ready = convergenceJob.state { return }
        Task { await convergenceJob.run(autoApply: false, persist: false) }
    }

    // MARK: - 归档 / 删除

    private func toggleArchiveThought(_ thought: Thought) {
        do {
            if thought.isArchived {
                try thoughtRepository.unarchive(thought.id)
            } else {
                try thoughtRepository.archive(thought.id)
            }
        } catch {
            Self.logger.error("归档/移出归档失败：\(error.localizedDescription)")
            return
        }
        if inlineEditingThoughtId == thought.id {
            inlineEditingThoughtId = nil
        }
        NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
    }

    private func deleteThought(_ thought: Thought) {
        do {
            try thoughtRepository.delete(thought.id)
        } catch {
            Self.logger.error("删除想法失败：\(error.localizedDescription)")
            return
        }
        if inlineEditingThoughtId == thought.id {
            inlineEditingThoughtId = nil
        }
        NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
    }
}

// MARK: - 侧栏（同色系纸本浏览范围树）

/// 侧栏 UI 壳改为同色系纸本 ScrollView（Scheme B：告别 macOS 蓝灰毛玻璃 List(.sidebar)）；
/// 数据与持久化逻辑全量复用 iOS 侧栏（主题/标签树/置顶/展开）。
struct MacThoughtsSidebar: View {

    @ObservedObject var model: MacThoughtsBrowserModel

    private let thoughtRepository = ThoughtRepository()
    private let topicRepository = TopicRepository()

    @State private var allThoughtCount: Int = 0
    @State private var totalTagCount: Int = 0
    @State private var activeDaysCount: Int = 0
    @State private var dailyCounts: [Date: Int] = [:]
    @State private var archivedCount: Int = 0
    @State private var topics: [Topic] = []
    /// 主题 id → 想法条数（loadData 时算一次；行渲染与排序都只读这张表）
    @State private var topicCounts: [UUID: Int] = [:]
    @State private var tagTree: [ThoughtSidebarTagNode] = []
    @State private var pins: [ThoughtSidebarPin] = []
    @State private var expandedPaths: Set<String> = []
    /// 标签名 → 展示名缓存（置顶行显示用，与 iOS 侧栏同构）
    @State private var tagDisplayByKey: [String: String] = [:]
    /// emoji 图标变更只刷显示层（行内读 Store 内存字典，tick 驱动重算）
    @State private var emojiTick = 0
    /// 通知刷新节流任务（与 iOS 侧栏同样合并 400ms 内的重复通知）
    @State private var refreshTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    // 顶部三项累计统计（flomo 式克制读数）
                    HStack(spacing: 0) {
                        statItem(value: allThoughtCount, label: String(localized: "想法"))
                        statItem(value: totalTagCount, label: String(localized: "标签"))
                        statItem(value: activeDaysCount, label: String(localized: "天"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .padding(.bottom, 10)

                    // 12 周记录热力图
                    MacThoughtActivityHeatmap(dailyCounts: dailyCounts)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 12)

                    HoloHairlineDivider()
                        .padding(.bottom, 10)
                        .padding(.horizontal, 6)

                    // 全部想法
                    paperScopeRow(isSelected: model.scope == .all) {
                        model.scope = .all
                    } content: {
                        HStack(spacing: 8) {
                            Image(systemName: "tray.full")
                                .font(.system(size: 12.5, weight: model.scope == .all ? .semibold : .regular))
                                .foregroundColor(model.scope == .all ? .holoToolText : .holoToolTextSecondary)
                                .frame(width: 16)
                            Text(String(localized: "全部想法"))
                                .font(.system(size: 13, weight: model.scope == .all ? .semibold : .regular))
                                .foregroundColor(model.scope == .all ? .holoToolText : .holoToolTextSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            if allThoughtCount > 0 {
                                countText(allThoughtCount)
                            }
                        }
                    }

                    // 置顶
                    if !pins.isEmpty {
                        sectionHeader(String(localized: "置顶"))
                        ForEach(pins) { pin in
                            if let pinScope = pin.scope {
                                sidebarPinRow(pin, scope: pinScope)
                            }
                        }
                    }

                    // 主题
                    if !topics.isEmpty {
                        sectionHeader(String(localized: "主题"))
                        ForEach(topics.renderable, id: \.id) { topic in
                            topicRow(topic)
                        }
                    }

                    // 我的 #标签
                    if !flatTagRows.isEmpty {
                        sectionHeader(String(localized: "我的 #标签"))
                        ForEach(flatTagRows) { row in
                            flatTagRowView(row)
                        }
                    }

                    HoloHairlineDivider()
                        .padding(.vertical, 10)
                        .padding(.horizontal, 6)

                    // 已归档
                    paperScopeRow(isSelected: model.scope == .archived) {
                        model.scope = .archived
                    } content: {
                        HStack(spacing: 8) {
                            Image(systemName: "archivebox")
                                .font(.system(size: 12.5, weight: model.scope == .archived ? .semibold : .regular))
                                .foregroundColor(model.scope == .archived ? .holoToolText : .holoToolTextSecondary)
                                .frame(width: 16)
                            Text(String(localized: "已归档"))
                                .font(.system(size: 13, weight: model.scope == .archived ? .semibold : .regular))
                                .foregroundColor(model.scope == .archived ? .holoToolText : .holoToolTextSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            if archivedCount > 0 {
                                countText(archivedCount)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.holoToolBackground)
        .task {
            await CoreDataStack.shared.waitUntilReady()
            loadData()
        }
        .onReceive(NotificationCenter.default.publisher(for: .thoughtDataDidChange)) { _ in
            scheduleRefresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .holoCloudDataDidSync)) { _ in
            scheduleRefresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: ThoughtTagEmojiStore.didChangeNotification)) { _ in
            emojiTick &+= 1
        }
    }

    private func statItem(value: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(.holoToolText)
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(.holoTextPlaceholder)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.8)
            .foregroundColor(.holoToolTextSecondary)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    private func countText(_ count: Int) -> some View {
        Text("\(count)")
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundColor(.holoTextPlaceholder)
    }

    private func paperScopeRow<Content: View>(
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button(action: action) {
            content()
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if isSelected {
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                                .fill(Color.holoToolText.opacity(0.08))
                            Capsule()
                                .fill(Color.holoToolAction)
                                .frame(width: 2.5, height: 15)
                                .padding(.leading, 1)
                        }
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .holoHover()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 数据（与 ThoughtSidebarView.loadData 同源，去掉语义建议簇）

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            loadData()
        }
    }

    private func loadData() {
        guard CoreDataStack.shared.isReady else { return }
        let allActive = (try? thoughtRepository.fetchAll()) ?? []
        allThoughtCount = allActive.count
        archivedCount = (try? thoughtRepository.fetchArchived().count) ?? 0
        let calendar = Calendar.current
        var countsByDay: [Date: Int] = [:]
        for item in allActive {
            let day = calendar.startOfDay(for: item.createdAt)
            countsByDay[day, default: 0] += 1
        }
        dailyCounts = countsByDay
        activeDaysCount = countsByDay.count
        // 侧栏是回看入口：空的预设主题留在管理页，不占据找回内容的空间
        topics = ((try? topicRepository.fetchVisibleTopics()) ?? [])
            .filter { topicRepository.thoughtCount(of: $0) > 0 }
        // 与 iOS 侧栏同口径的投影计数。逐个写入而不是 Dictionary(uniqueKeysWithValues:)：
        // 后者在 iCloud 副本出现重复主键时会抛 ObjC 异常（全库禁用，Banned API R1）
        var counts: [UUID: Int] = [:]
        for topic in topics {
            counts[topic.id] = ThoughtTopicLinkProjection.effectiveActiveThoughtCount(of: topic)
        }
        topicCounts = counts
        let names = thoughtRepository.fetchUserRecognizedTagNames(limit: 400)
        totalTagCount = names.count
        tagTree = ThoughtSidebarTagTreeBuilder.build(from: names)
        var displayByKey: [String: String] = [:]
        for name in names {
            displayByKey[ThoughtTagNormalizer.key(ThoughtTagNormalizer.displayPath(name))] =
                ThoughtTagNormalizer.displayPath(name)
        }
        tagDisplayByKey = displayByKey
        pins = ThoughtSidebarPreference.loadPins().filter { pin in
            // 置顶指向的节点不存在时静默清理（主题已删/标签已改名）
            switch pin.kind {
            case .topic: return topics.contains { $0.id == pin.topicID }
            case .userTag:
                guard let key = pin.tagPathKey else { return false }
                return displayByKey[key] != nil
            }
        }
        expandedPaths = ThoughtSidebarPreference.loadExpandedTagPaths()
    }

    // MARK: - 标签树平铺行

    /// 打平后的标签行：每个可见标签 = 一个独立行
    private struct FlatTagRow: Identifiable {
        let node: ThoughtSidebarTagNode
        let depth: Int
        let hasChildren: Bool
        let isExpanded: Bool
        var id: String { node.fullPathKey }
        var scope: ThoughtBrowseScope { .userTag(pathKey: node.fullPathKey) }
    }

    /// 树 → 可见平铺行序列（展开的父级才带出子行；缩进 = 层级）
    private var flatTagRows: [FlatTagRow] {
        var rows: [FlatTagRow] = []
        func walk(_ nodes: [ThoughtSidebarTagNode], depth: Int) {
            for node in nodes {
                let hasChildren = !node.children.isEmpty
                let expanded = expandedPaths.contains(node.fullPathKey)
                rows.append(FlatTagRow(node: node, depth: depth,
                                       hasChildren: hasChildren, isExpanded: expanded))
                if hasChildren && expanded {
                    walk(node.children, depth: depth + 1)
                }
            }
        }
        walk(tagTree, depth: 0)
        return rows
    }

    private func setTagExpanded(_ key: String, _ expanded: Bool) {
        if expanded {
            expandedPaths.insert(key)
        } else {
            expandedPaths.remove(key)
        }
        ThoughtSidebarPreference.saveExpandedTagPaths(expandedPaths)
    }

    private func flatTagRowView(_ row: FlatTagRow) -> some View {
        let pin = ThoughtSidebarPin(kind: .userTag, topicID: nil, tagPathKey: row.node.fullPathKey)
        let isSelected = model.scope == row.scope
        return paperScopeRow(isSelected: isSelected) {
            model.scope = row.scope
        } content: {
            HStack(spacing: 4) {
                if row.depth > 0 {
                    Color.clear.frame(width: CGFloat(row.depth) * 12, height: 1)
                }
                if row.hasChildren {
                    Button {
                        setTagExpanded(row.node.fullPathKey, !row.isExpanded)
                    } label: {
                        Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.holoToolTextSecondary)
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.isExpanded
                        ? String(localized: "收起 \(row.node.displayName)")
                        : String(localized: "展开 \(row.node.displayName)"))
                } else {
                    Color.clear.frame(width: 16, height: 1)
                }

                tagLabel(node: row.node, isSelected: isSelected)
            }
        }
        .contextMenu {
            pinMenuButton(pin)
        }
    }

    /// 标签展示（emoji 图标优先，与 iOS 标签树一致）
    private func tagLabel(node: ThoughtSidebarTagNode, isSelected: Bool) -> some View {
        let _ = emojiTick
        return HStack(spacing: 6) {
            if let emoji = ThoughtTagEmojiStore.emoji(forKey: node.fullPathKey) {
                Text(emoji)
                    .font(.system(size: 12))
            } else {
                Text("#")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isSelected ? .holoToolAction : .holoTextPlaceholder)
            }
            Text(node.displayName)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private func topicRow(_ topic: Topic) -> some View {
        let scope = ThoughtBrowseScope.topic(topic.id)
        let isSelected = model.scope == scope
        return paperScopeRow(isSelected: isSelected) {
            model.scope = scope
        } content: {
            sidebarCountedRow(title: topic.title, count: topicCounts[topic.id], isSelected: isSelected)
        }
        .contextMenu {
            pinMenuButton(ThoughtSidebarPin(kind: .topic, topicID: topic.id, tagPathKey: nil))
        }
    }

    private func sidebarPinRow(_ pin: ThoughtSidebarPin, scope: ThoughtBrowseScope) -> some View {
        let isSelected = model.scope == scope
        return paperScopeRow(isSelected: isSelected) {
            model.scope = scope
        } content: {
            sidebarCountedRow(
                title: pinDisplayTitle(pin),
                count: pin.kind == .topic ? pin.topicID.flatMap { topicCounts[$0] } : nil,
                isSelected: isSelected)
        }
        .contextMenu {
            Button {
                togglePin(pin)
            } label: {
                Label("取消置顶", systemImage: "pin.slash")
            }
        }
    }

    /// 侧栏单行：名称在左、条数靠右（等宽数字、弱化色）
    private func sidebarCountedRow(title: String, count: Int?, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            if let count {
                countText(count)
            }
        }
    }

    /// 置顶行显示名（与 ThoughtSidebarView.pinDisplayTitle 同逻辑：主题查标题、
    /// 标签查展示名缓存，有 emoji 图标时以图标开头）
    private func pinDisplayTitle(_ pin: ThoughtSidebarPin) -> String {
        let _ = emojiTick
        switch pin.kind {
        case .topic:
            return topics.first { $0.id == pin.topicID }?.title ?? ""
        case .userTag:
            guard let key = pin.tagPathKey else { return "" }
            let display = tagDisplayByKey[key] ?? key
            if let emoji = ThoughtTagEmojiStore.emoji(forKey: key) {
                return "\(emoji) \(display)"
            }
            return display
        }
    }

    // MARK: - 置顶（导航偏好，本机持久化，复用 iOS 同一套存储）

    private func isPinned(_ pin: ThoughtSidebarPin) -> Bool {
        pins.contains { $0.id == pin.id }
    }

    private func togglePin(_ pin: ThoughtSidebarPin) {
        if isPinned(pin) {
            pins.removeAll { $0.id == pin.id }
        } else {
            pins.append(pin)
        }
        ThoughtSidebarPreference.savePins(pins)
    }

    @ViewBuilder
    private func pinMenuButton(_ pin: ThoughtSidebarPin) -> some View {
        Button {
            togglePin(pin)
        } label: {
            if isPinned(pin) {
                Label("取消置顶", systemImage: "pin.slash")
            } else {
                Label("置顶", systemImage: "pin")
            }
        }
    }
}

// MARK: - 本地库恢复引导层（指纹预检拒绝/装载失败终态）

/// 库加载失败终态的全屏引导：如实说明发生了什么、数据在哪、怎么恢复。
/// 拒绝态此前是「静默空列表」，用户会误以为数据丢了。
struct MacStoreRecoveryOverlay: View {

    /// 失败原因原文（StoreFingerprintRejection 的 errorDescription 已含
    /// 「原样保留、如何恢复」的完整说明）
    let failureText: String
    /// 重拉依赖 CloudKit 可用（不可用的构建给出替代指引而不是死按钮）
    let cloudRepullAvailable: Bool
    let onRepull: () -> Void

    var body: some View {
        ZStack {
            Color.holoBackground.opacity(0.96)

            VStack(spacing: HoloSpacing.lg) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 44, weight: .light))
                    .foregroundColor(.holoPrimary)

                Text("无法打开本地数据库")
                    .holoText(.sectionTitle)
                    .foregroundColor(.holoToolText)

                VStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    Text("本地数据库由另一版本的 Holo 创建，已拒绝自动迁移以保护数据；数据文件原样保留，未做任何修改。")
                    Text("你的数据在 iCloud 与 iPhone 上完好。")
                    Text("点击下方开始恢复。")
                }
                .holoText(.supporting)
                .foregroundColor(.holoToolTextSecondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)

                // 底层失败原文（含指纹差异细节，供排查；不占主文案）
                Text(failureText)
                    .font(.system(size: 11))
                    .foregroundColor(.holoToolTextSecondary.opacity(0.75))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 460)
                    .padding(HoloSpacing.sm)
                    .background(
                        RoundedRectangle(cornerRadius: HoloRadius.sm)
                            .fill(Color.holoToolInset))

                if cloudRepullAvailable {
                    // AppKit NSButton：SwiftUI Button 在库失败终态的恢复页上点击
                    // 会触发 ButtonGesture MainActor 空指针崩溃（2026-10-27 .ips 实锤），
                    // 恢复链所有按钮必须走 AppKit（见 MacRecoveryButton 注释）。
                    MacRecoveryButton(
                        title: String(localized: "从 iCloud 重新拉取全部数据"),
                        bezelColor: NSColor(red: 244/255, green: 109/255, blue: 56/255, alpha: 1)) {
                        onRepull()
                    }
                    .frame(height: 42)
                    .padding(.top, HoloSpacing.sm)
                    .accessibilityIdentifier("mac.storeRecovery.repullButton")
                } else {
                    Text("此构建未启用 iCloud 同步，请在 iPhone 版 Holo 中操作恢复后再打开 Mac 版。")
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(maxWidth: 460)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(HoloSpacing.xl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 图片灯箱请求

private struct MacThoughtGalleryRequest: Identifiable {
    let id = UUID()
    let thought: Thought
    let startIndex: Int
}

// MARK: - 12 周记录热力图（flomo 式克制暖朱砂渐变）

private struct MacThoughtActivityHeatmap: View {
    let dailyCounts: [Date: Int]

    private let weeks = 12
    private let daysPerWeek = 7

    private var gridDates: [[Date]] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let weekday = calendar.component(.weekday, from: today) // 1=Sun...7=Sat
        let daysFromMonday = (weekday + 5) % 7
        guard let currentWeekMonday = calendar.date(byAdding: .day, value: -daysFromMonday, to: today),
              let firstMonday = calendar.date(byAdding: .weekOfYear, value: -(weeks - 1), to: currentWeekMonday) else {
            return []
        }
        return (0..<weeks).map { weekOffset in
            (0..<daysPerWeek).compactMap { dayOffset in
                calendar.date(byAdding: .day, value: weekOffset * 7 + dayOffset, to: firstMonday)
            }
        }
    }

    var body: some View {
        let today = Calendar.current.startOfDay(for: Date())
        HStack(spacing: 3) {
            ForEach(Array(gridDates.enumerated()), id: \.offset) { _, week in
                VStack(spacing: 3) {
                    ForEach(week, id: \.self) { day in
                        let isFuture = day > today
                        let count = isFuture ? 0 : (dailyCounts[day] ?? 0)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(cellColor(count: count, isFuture: isFuture))
                            .frame(width: 12, height: 12)
                    }
                }
            }
        }
    }

    private func cellColor(count: Int, isFuture: Bool) -> Color {
        if isFuture { return Color.holoToolText.opacity(0.025) }
        switch count {
        case 0: return Color.holoToolText.opacity(0.06)
        case 1: return Color.holoToolAction.opacity(0.32)
        case 2...3: return Color.holoToolAction.opacity(0.60)
        default: return Color.holoToolAction.opacity(0.90)
        }
    }
}

// MARK: - 信息流想法卡片（flomo 风格：完整可读正文 + 点击卡片就地编辑 + 无删除叉号）

private struct MacThoughtFeedCard: View {
    @ObservedObject var thought: Thought
    let onBeginEdit: () -> Void
    let onTagTap: (String) -> Void
    let onOpenReference: (UUID) -> Void
    let onOpenTaskMark: (UUID) -> Void
    let onOpenTopic: (Topic) -> Void
    let onArchive: () -> Void
    let onShareCard: () -> Void
    let onDelete: () -> Void
    let onOpenGallery: (Int) -> Void

    @State private var isHovering = false
    @State private var isExpanded = false

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private var isLongContent: Bool {
        thought.content.count > 360 || thought.content.components(separatedBy: "\n").count > 10
    }

    var body: some View {
        if thought.isRenderable {
            VStack(alignment: .leading, spacing: 10) {
                cardHeader
                tagAndTopicRow
                bodyContent
                photoGrid
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if thought.appearanceStyle == .plain {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.holoToolSurface)
                } else {
                    ThoughtStationeryBackground(style: thought.appearanceStyle)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isHovering ? Color.holoToolText.opacity(0.18) : Color.holoToolBorder,
                        lineWidth: 0.5
                    )
            )
            .contentShape(Rectangle())
            .onTapGesture {
                onBeginEdit()
            }
            .onHover { hovering in
                isHovering = hovering
            }
            .contextMenu {
                cardMenuItems
            }
        }
    }

    private var cardHeader: some View {
        HStack(spacing: 8) {
            Text(Self.timestampFormatter.string(from: thought.createdAt))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundColor(.holoTextPlaceholder)

            if let mood = thought.moodType {
                Text("\(mood.emoji) \(mood.displayName)")
                    .font(.system(size: 11.5))
                    .foregroundColor(.holoToolTextSecondary)
            }

            if thought.isArchived {
                Text(String(localized: "已归档"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.holoTextPlaceholder)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.holoToolText.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }

            Spacer(minLength: 8)

            Menu {
                cardMenuItems
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(width: 26, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(isHovering ? 1 : 0.45)
            .help(String(localized: "更多操作"))
        }
    }

    @ViewBuilder
    private var tagAndTopicRow: some View {
        let recognizedTags = thought.recognizedTagNames
        let effectiveTopics = ThoughtTopicLinkProjection.effectiveTopics(for: thought)
            .filter { $0.statusEnum == .active || $0.statusEnum == .classification }
        if !recognizedTags.isEmpty || !effectiveTopics.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(recognizedTags, id: \.self) { name in
                    Button {
                        onTagTap(name)
                    } label: {
                        HStack(spacing: 3) {
                            if let emoji = ThoughtTagEmojiStore.emoji(forKey: name) {
                                Text(emoji).font(.system(size: 11))
                            }
                            Text("#\(ThoughtTagNormalizer.displayPath(name))")
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.holoToolAction)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.holoToolAction.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .holoHover()
                }

                ForEach(effectiveTopics.renderable, id: \.id) { topic in
                    Button {
                        onOpenTopic(topic)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "leaf.fill")
                                .font(.system(size: 9, weight: .semibold))
                            Text(topic.title)
                                .lineLimit(1)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.holoToolText.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .holoHover()
                }
            }
        }
    }

    @ViewBuilder
    private var bodyContent: some View {
        let hasBody = !thought.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasBody {
            ReadOnlyRichTextView(
                nodes: RichContentSerializer.nodes(
                    richJSON: thought.richContentJSON,
                    fallbackPlainText: thought.content),
                onTokenTap: { node in
                    switch node {
                    case .tag(_, let displayPath):
                        onTagTap(displayPath)
                    case .reference(let noteId, _, _):
                        onOpenReference(noteId)
                    case .taskMark(_, let taskId, _, _):
                        onOpenTaskMark(taskId)
                    case .text:
                        break
                    }
                },
                lineLimit: (isLongContent && !isExpanded) ? 10 : nil,
                presentationStyle: thought.appearanceStyle)
                .contentShape(Rectangle())
                .onTapGesture {
                    onBeginEdit()
                }

            if isLongContent {
                Button {
                    withAnimation(HoloAnimation.quick) {
                        isExpanded.toggle()
                    }
                } label: {
                    Text(isExpanded ? String(localized: "收起") : String(localized: "展开全文"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.holoToolAction)
                }
                .buttonStyle(.plain)
                .holoHover()
            }
        }
    }

    @ViewBuilder
    private var photoGrid: some View {
        let attachments = thought.sortedAttachments
        if !attachments.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 132), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(Array(attachments.renderable.enumerated()), id: \.element.id) { index, attachment in
                    Button {
                        onOpenGallery(index)
                    } label: {
                        ThoughtAttachmentThumbnailView(
                            thumbnailData: attachment.thumbnailData,
                            fileName: attachment.thumbnailFileName,
                            thoughtId: thought.id)
                    }
                    .buttonStyle(.plain)
                    .holoHover()
                }
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var cardMenuItems: some View {
        Button {
            onBeginEdit()
        } label: {
            Label(String(localized: "编辑"), systemImage: "pencil")
        }
        Button {
            onArchive()
        } label: {
            Label(
                thought.isArchived ? String(localized: "移出归档") : String(localized: "归档"),
                systemImage: "archivebox"
            )
        }
        Divider()
        Button {
            let text = thought.content
            guard !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } label: {
            Label(String(localized: "复制文字"), systemImage: "doc.on.doc")
        }
        Button {
            onShareCard()
        } label: {
            Label(String(localized: "生成分享卡"), systemImage: "square.and.arrow.up")
        }
        Divider()
        Button(role: .destructive) {
            onDelete()
        } label: {
            Label(String(localized: "删除想法"), systemImage: "trash")
        }
    }
}
