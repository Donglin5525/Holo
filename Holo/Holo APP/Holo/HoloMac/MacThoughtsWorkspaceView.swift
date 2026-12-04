//
//  MacThoughtsWorkspaceView.swift
//  HoloMac
//
//  想法模块三栏浏览工作台（Phase B：只读浏览/搜索/查看，编辑器 Phase C 交付）
//
//  - 侧栏：macOS 原生 List(.sidebar) 承载浏览范围树；数据层全量复用 iOS 侧栏
//    （ThoughtBrowseScope 范围唯一事实源、ThoughtSidebarTagTreeBuilder 标签树、
//    ThoughtSidebarPreference 置顶/展开本机导航偏好），不用 iOS 的抽屉拖拽形态
//  - 中栏：MacThoughtListColumnView（纸底紧凑行 + Repository 谓词）
//  - 右栏：阅读 / 就地编辑。点「编辑」或 ⌘N，编辑器直接占满右栏（2026-12-05 起不再
//    弹窗）；完成 / Esc 回到阅读态。保存走 +EditorCommit 管线，列表经
//    .thoughtDataDidChange 通知自动刷新。
//  AI 整理（Phase E）：工具栏齿轮开想法设置；中栏列表头「发现新主题」触发跨想法
//  归并确认（ConvergenceConfirmView）；归并任务与建议缓存复用 iOS 同一单例/存储。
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
    /// P0 卡片分级判定输入：用户认可标签集合（与 reloadByDrawer 同源）
    @Published private(set) var recognizedTagKeys: Set<String> = []
    /// 主题 id → 标题缓存（中栏范围标题显示用）
    @Published var topicTitleCache: [UUID: String] = [:]

    private let thoughtRepository = ThoughtRepository()
    private let topicRepository = TopicRepository()
    /// 刷新节流任务（AI 整理/iCloud 同步会成串广播，与 iOS 列表同理由合并处理）
    private var reloadTask: Task<Void, Never>?

    /// 搜索输入与通知刷新的统一节流入口（300ms 内合并）
    func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            reload()
        }
    }

    func reload() {
        guard CoreDataStack.shared.isReady else { return }
        recognizedTagKeys = Set(thoughtRepository.fetchUserRecognizedTagNames()
            .map { ThoughtTagNormalizer.key($0) })

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [Thought]
        do {
            switch scope {
            case .all:
                result = query.isEmpty
                    ? try thoughtRepository.fetchAll()
                    : try thoughtRepository.search(query: query)
            case .topic(let topicId):
                result = try topicRepository.fetchThoughts(byTopic: topicId)
                if let topic = try? topicRepository.fetchTopicById(topicId) {
                    topicTitleCache[topicId] = topic.title
                }
            case .userTag(let pathKey):
                result = try thoughtRepository.fetchThoughtsByUserTag(pathKey: pathKey)
            case .archived:
                result = try thoughtRepository.fetchArchived()
            }
            if !query.isEmpty, scope != .all {
                result = Self.keywordMatches(result, query: query)
            }
        } catch {
            Self.logger.error("加载想法失败：\(error)")
            result = []
        }
        thoughts = Self.sorted(result, by: sortOption)
        hasLoadedOnce = true
    }

    /// 与 ThoughtRepository.search 谓词同语义的内存过滤（正文 / 标签名 CONTAINS[cd]）。
    /// search 谓词不带范围条件，主题/标签/归档范围内必须保持结果仍落在该范围内。
    private static func keywordMatches(_ thoughts: [Thought], query: String) -> [Thought] {
        thoughts.filter { thought in
            thought.content.localizedCaseInsensitiveContains(query)
                || thought.tagArray.map(\.name).contains { $0.localizedCaseInsensitiveContains(query) }
                || thought.visibleAITagNames.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private static func sorted(_ thoughts: [Thought], by option: ThoughtSortOption) -> [Thought] {
        switch option {
        case .createdAtDescending: return thoughts.sorted { $0.createdAt > $1.createdAt }
        case .createdAtAscending: return thoughts.sorted { $0.createdAt < $1.createdAt }
        case .updatedAtDescending: return thoughts.sorted { $0.updatedAt > $1.updatedAt }
        case .mood: return thoughts.sorted { ($0.mood ?? "") < ($1.mood ?? "") }
        }
    }
}

// MARK: - 工作台根视图

struct MacThoughtsWorkspaceView: View {

    private static let logger = Logger(subsystem: "com.holo.app", category: "MacThoughtsWorkspace")

    @StateObject private var model = MacThoughtsBrowserModel()
    /// 中栏点选 → 右栏阅读联动（跨栏唯一选中态）
    @State private var selectedThoughtId: UUID?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// 右栏是否处于编辑态（就地编辑：编辑器直接占右栏，不再弹窗）
    @State private var isEditing = false
    /// 编辑态下正在编辑的想法（nil = 新建）。与 selectedThoughtId 分开记：
    /// 新建首次落库后列表选中要跟到新想法上，但编辑器不能因此重建
    @State private var editingTargetId: UUID?

    // MARK: - AI 整理（Phase E，与 iOS ThoughtsView 同一组宿主状态）

    /// 跨想法标签归并确认任务（复用 iOS 单例：持久化待确认建议冷启动即恢复）
    @ObservedObject private var convergenceJob = ThoughtTagConvergenceJob.shared
    @State private var showConvergence = false

    // MARK: - 本地库加载终态失败（指纹预检拒绝/装载失败）的恢复引导

    /// 非nil = 库加载失败已定，工作台盖恢复引导层（拒绝态此前是「静默空列表」，
    /// 用户会以为数据丢了——实际数据原样保留，恢复通道是从 iCloud 重新拉取）
    @State private var storeRecoveryMessage: String?
    /// 恢复引导层「从 iCloud 重新拉取全部数据」→ 确认弹层（入口闸与设置页同款）
    @State private var confirmRepullFromRecovery = false
    /// 确认后承载 CloudRepullView（弹层即启动）
    @State private var showRepullFromRecovery = false

    private let topicRepository = TopicRepository()
    /// 归档/删除写库（与 iOS 列表左滑、编辑器「…」菜单同一 Repository 管线）
    private let thoughtRepository = ThoughtRepository()


    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            MacThoughtsSidebar(model: model)
                .navigationSplitViewColumnWidth(min: 176, ideal: 216, max: 300)
        } content: {
            MacThoughtListColumnView(
                model: model,
                selectedThoughtId: $selectedThoughtId,
                onSelectThought: selectThought,
                onEditThought: { thoughtId in
                    selectedThoughtId = thoughtId
                    beginEditing(thoughtId)
                },
                onArchiveThought: toggleArchiveThought,
                onDeleteThought: deleteThought,
                onDiscoverTopics: {
                    startTopicConvergence()
                })
                .navigationSplitViewColumnWidth(min: 300, ideal: 380, max: 560)
        } detail: {
            detailColumn
        }
        // 工具栏不再放「新建想法 / 设置」：新建走侧边栏底部按钮与 ⌘N，设置走侧边栏与 ⌘,，
        // 同一件事不在一个窗口里摆三个入口。窗口最小尺寸由 MacModuleRootView 统一声明。
        // 跨想法标签归并确认（Phase E：ConvergenceConfirmView 跨平台，直接宿主）
        .sheet(isPresented: $showConvergence) {
            ConvergenceConfirmView(
                job: convergenceJob,
                topicRepository: topicRepository,
                rejectionRepository: ConvergenceRejectionRepository())
                .frame(minWidth: 460, minHeight: 560)
        }
        // 恢复引导层的重拉流程页（确认弹层是唯一入口闸，弹层即启动）
        .sheet(isPresented: $showRepullFromRecovery, onDismiss: {
            // 重拉完成/中断回到工作台：库已重建则收掉引导层并重载，仍失败则保持引导
            refreshStoreRecoveryState()
        }) {
            CloudRepullView()
                .frame(minWidth: 520, minHeight: 640)
                .task {
                    await CloudRepullService.shared.start()
                }
        }
        // 本地库加载终态失败：恢复引导层盖住全工作台（防误判数据丢失/误操作）
        .overlay {
            if let storeRecoveryMessage {
                MacStoreRecoveryOverlay(
                    failureText: storeRecoveryMessage,
                    cloudRepullAvailable: CloudKitRuntimeAvailability.isAvailable,
                    onRepull: { confirmRepullFromRecovery = true })
            }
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
            // 与 MacSyncVerifyView/HoloApp 相同的启动序：先触发容器懒加载再等就绪
            CoreDataStack.shared.prepareIfNeeded()
            // 云端数据到达中继：Mac 启动链没有任何 Repository init 挂接它，
            // 不显式启动则 .holoCloudDataDidSync 永不广播（重拉完成后列表/侧栏
            // 不会自动刷新）。幂等，与 iOS 侧各 Repository addObserver 同一入口。
            CloudImportRelay.shared.start()
            if CloudKitRuntimeAvailability.isAvailable {
                // 与 iOS HoloApp 启动序对齐：静默拉一次账号状态，
                // 空态的「首次恢复未完成」判断与设置页账号行依赖它
                Task { await ICloudSyncStatusService.shared.warmUpAccountStatus() }
            }
            await CoreDataStack.shared.waitUntilReady()
            refreshStoreRecoveryState()
            model.reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .thoughtDataDidChange)) { _ in
            model.scheduleReload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .holoCloudDataDidSync)) { _ in
            // iCloud 云端数据到达：新设备后台导入晚于首载，收到广播即刷新
            model.scheduleReload()
            refreshStoreRecoveryState()
        }
        .onReceive(HoloShortcutBus.shared.$lastEvent.dropFirst()) { event in
            // ⌘N 或侧边栏「写一条想法」：右栏进入新建编辑态
            guard event?.action == .newItemAtCurrentModule else { return }
            beginCreating()
        }
        .onChange(of: model.scope) { _, _ in
            // 切浏览范围 = 换一组内容：右栏退回引导位（选中想法多半不在新范围内）
            // 并结束编辑（编辑中的内容由编辑器退出时自动保存）
            selectedThoughtId = nil
            isEditing = false
            // 立即按新范围重查（与 iOS onChange(drawerSelection) → reloadByDrawer
            // 同语义）。此前缺这一步：点侧栏标签/主题只换标题、列表不过滤。
            model.reload()
        }
    }

    // MARK: - 右栏（阅读 / 就地编辑）

    /// 右栏：编辑态占满整栏（Obsidian 式点开即写），否则是阅读态
    @ViewBuilder
    private var detailColumn: some View {
        if isEditing {
            MacThoughtEditorView(
                editingThoughtId: editingTargetId,
                // 新建首次落库：列表选中跟到新想法（编辑器身份不变，不会重建）
                onCreated: { thoughtId in
                    if editingTargetId == nil { selectedThoughtId = thoughtId }
                },
                onBrowseTag: { path in
                    model.scope = .userTag(
                        pathKey: ThoughtTagNormalizer.key(ThoughtTagNormalizer.displayPath(path)))
                    isEditing = false
                },
                onDeleteThought: { thoughtId in
                    // 编辑器删除的正是列表选中项时收掉选中态（列表经通知自动刷新）
                    if selectedThoughtId == thoughtId { selectedThoughtId = nil }
                    editingTargetId = nil
                },
                onFinish: {
                    isEditing = false
                })
                // 身份随编辑目标走：换一条即重建并载入新目标；新建态固定为 "new"
                .id(editingTargetId?.uuidString ?? "new")
        } else {
            MacThoughtDetailView(
                thoughtId: selectedThoughtId,
                listThoughts: model.thoughts,
                onOpenThought: { thoughtId in
                    selectedThoughtId = thoughtId
                },
                onEditThought: { thoughtId in
                    selectedThoughtId = thoughtId
                    beginEditing(thoughtId)
                },
                onArchiveThought: toggleArchiveThought,
                onDeleteThought: deleteThought,
                onTagTap: { tagName in
                    model.scope = .userTag(
                        pathKey: ThoughtTagNormalizer.key(ThoughtTagNormalizer.displayPath(tagName)))
                },
                onOpenTopic: { topic in
                    model.scope = .topic(topic.id)
                })
        }
    }

    /// 点列表一行：选中并联动右栏；正处于编辑态时换一条继续编辑（原编辑器退出即保存）
    private func selectThought(_ thoughtId: UUID) {
        selectedThoughtId = thoughtId
        if isEditing {
            editingTargetId = thoughtId
        }
    }

    /// ⌘N / 侧边栏「写一条想法」：右栏进入新建编辑态
    private func beginCreating() {
        // 已经在一条空的新建里就不重复开（否则会把正在输入的编辑器重建一遍）
        if isEditing, editingTargetId == nil { return }
        selectedThoughtId = nil
        beginEditing(nil)
    }

    private func beginEditing(_ thoughtId: UUID?) {
        editingTargetId = thoughtId
        isEditing = true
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

    /// 统一的主题归纳入口（与 iOS ThoughtsView.startTopicConvergence 同逻辑）：
    /// 已有可确认建议时直接展示，否则触发一次归并生成（绝不自动应用）。
    private func startTopicConvergence() {
        showConvergence = true
        if case .ready = convergenceJob.state { return }
        Task { await convergenceJob.run(autoApply: false, persist: false) }
    }

    // MARK: - 归档 / 删除（卡片右键、右栏头部、编辑器「…」菜单共用）

    /// 归档/移出归档（ThoughtRepository.archive/unarchive，与 iOS 列表左滑同通道；
    /// 文案按 thought.isArchived 切换）。归档态变化后卡片会离开当前浏览范围：
    /// 若正是右栏选中项，右栏回空态。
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
        if selectedThoughtId == thought.id {
            selectedThoughtId = nil
        }
        NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
    }

    /// 删除想法（ThoughtRepository.delete 软删进 30 天回收站，与 iOS 同口径）。
    /// 各入口先经二次确认再调到这里。
    private func deleteThought(_ thought: Thought) {
        do {
            try thoughtRepository.delete(thought.id)
        } catch {
            Self.logger.error("删除想法失败：\(error.localizedDescription)")
            return
        }
        if selectedThoughtId == thought.id {
            selectedThoughtId = nil
        }
        NotificationCenter.default.post(name: .thoughtDataDidChange, object: nil)
    }
}

// MARK: - 侧栏（浏览范围树）

/// 侧栏 UI 壳为 macOS 原生 List(.sidebar)；数据与持久化逻辑复用
/// ThoughtSidebarView 的数据层（主题/标签树/置顶/展开），主题候选建议簇
/// （含建立/忽略写入）不带入 Phase B。
struct MacThoughtsSidebar: View {

    @ObservedObject var model: MacThoughtsBrowserModel

    private let thoughtRepository = ThoughtRepository()
    private let topicRepository = TopicRepository()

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

    private var scopeSelection: Binding<ThoughtBrowseScope?> {
        Binding(
            get: { model.scope },
            set: { model.scope = $0 ?? .all })
    }

    var body: some View {
        List(selection: scopeSelection) {
            Section {
                Label(String(localized: "全部想法"), systemImage: "tray.full")
                    .tag(ThoughtBrowseScope.all)
            }

            if !pins.isEmpty {
                Section(String(localized: "置顶")) {
                    ForEach(pins) { pin in
                        if let pinScope = pin.scope {
                            sidebarPinRow(pin, scope: pinScope)
                        }
                    }
                }
            }

            Section(String(localized: "主题")) {
                ForEach(topics.renderable, id: \.id) { topic in
                    topicRow(topic)
                }
            }

            Section(String(localized: "我的 #标签")) {
                // macOS 的 List(selection:) 只认「行级」tag：标签树必须打平成
                // 独立列表行（嵌套 VStack 内的子视图 tag 在 macOS 点击不触发选中，
                // 2026-10-27 东林三次报告「点标签无效」的结构性根因）。
                ForEach(flatTagRows) { row in
                    flatTagRowView(row)
                }
            }

            Section {
                Label(String(localized: "已归档"), systemImage: "archivebox")
                    .tag(ThoughtBrowseScope.archived)
            }
        }
        .listStyle(.sidebar)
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

    // MARK: - 标签树平铺行（macOS List 行级 tag 要求）

    /// 打平后的标签行：每个可见标签 = 一个独立 List 行（行级 tag 可选中）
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
        return HStack(spacing: 2) {
            if row.depth > 0 {
                Color.clear.frame(width: CGFloat(row.depth) * 14, height: 1)
            }
            if row.hasChildren {
                Button {
                    setTagExpanded(row.node.fullPathKey, !row.isExpanded)
                } label: {
                    Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.isExpanded
                    ? String(localized: "收起 \(row.node.displayName)")
                    : String(localized: "展开 \(row.node.displayName)"))
            } else {
                Color.clear.frame(width: 18, height: 1)
            }

            tagLabel(node: row.node)
        }
        .tag(row.scope)
        .contextMenu {
            pinMenuButton(pin)
        }
    }

    /// 标签展示（emoji 图标优先，与 iOS 标签树一致）
    private func tagLabel(node: ThoughtSidebarTagNode) -> some View {
        HStack(spacing: 6) {
            if let emoji = ThoughtTagEmojiStore.emoji(forKey: node.fullPathKey) {
                Text(emoji)
                    .font(.system(size: 12))
            } else {
                Image(systemName: "number")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.secondary)
            }
            Text(node.displayName)
                .lineLimit(1)
        }
    }

    private func topicRow(_ topic: Topic) -> some View {
        sidebarCountedRow(title: topic.title, count: topicCounts[topic.id])
            .tag(ThoughtBrowseScope.topic(topic.id))
            .contextMenu {
                pinMenuButton(ThoughtSidebarPin(kind: .topic, topicID: topic.id, tagPathKey: nil))
            }
    }

    private func sidebarPinRow(_ pin: ThoughtSidebarPin, scope: ThoughtBrowseScope) -> some View {
        sidebarCountedRow(
            title: pinDisplayTitle(pin),
            count: pin.kind == .topic ? pin.topicID.flatMap { topicCounts[$0] } : nil)
            .tag(scope)
            .contextMenu {
                Button {
                    togglePin(pin)
                } label: {
                    Label("取消置顶", systemImage: "pin.slash")
                }
            }
    }

    /// 侧栏单行：名称在左、条数靠右（等宽数字、弱化色），与 Finder / Mail 边栏的计数同位
    private func sidebarCountedRow(title: String, count: Int?) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let count {
                Text("\(count)")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
    }

    /// 置顶行显示名（与 ThoughtSidebarView.pinDisplayTitle 同逻辑：主题查标题、
    /// 标签查展示名缓存，有 emoji 图标时以图标开头）
    private func pinDisplayTitle(_ pin: ThoughtSidebarPin) -> String {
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
