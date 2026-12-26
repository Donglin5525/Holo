//
//  MacThoughtListColumnView.swift
//  HoloMac
//
//  三栏工作台 · 中栏：想法列表
//
//  桌面版是「直接落在纸底上的紧凑行」，不再是 iPhone 的卡片（2026-12-05 桌面整治）：
//  每行 = 正文预览（至多 3 行）+ 一行元信息（时间 · 图片数 · 标签），行间 0.5pt 细线；
//  选中 = 暖墨底 + 左侧朱砂竖条，与侧边栏同一种选中语言。数据查询复用
//  MacThoughtsBrowserModel（ThoughtRepository/TopicRepository 谓词）。
//  - 单击选中并联动右栏；右键 / 悬停出的「⋯」承载编辑、归档、复制、分享卡、删除；
//  - 删除走软删进 30 天回收站，二次确认后由工作台统一写库，列表经 .thoughtDataDidChange 刷新；
//  - AI 整理：「AI 有 N 条主题归属想跟你确认」只在有待确认项时占一行；「发现新主题」收进「⋯」。
//

import SwiftUI
import Combine

struct MacThoughtListColumnView: View {

    @ObservedObject var model: MacThoughtsBrowserModel
    /// 点选联动右栏（由工作台持有，跨栏唯一选中态）
    @Binding var selectedThoughtId: UUID?
    /// 左栏主题/标签树当前是否展开（供头部切换按钮状态与文案使用）
    var isScopeTreeVisible: Bool = true
    /// 切换左栏主题/标签树（宽窗下允许用户按需收起/展开）
    var onToggleScopeTree: (() -> Void)? = nil
    /// 点选一行（由工作台接：联动右栏，并处理编辑态下的切换）
    var onSelectThought: (UUID) -> Void = { _ in }
    /// 「编辑」/ 双击：右栏进入这条的编辑态（由工作台接）
    var onEditThought: (UUID) -> Void = { _ in }
    /// 「归档/移出归档」：写库与选中态联动由工作台统一承担
    var onArchiveThought: (Thought) -> Void = { _ in }
    /// 「删除想法」：二次确认后由工作台软删（与 iOS 同口径）
    var onDeleteThought: (Thought) -> Void = { _ in }
    /// 「发现新主题」：触发跨想法归并确认（由工作台持有 ConvergenceConfirmView sheet）
    var onDiscoverTopics: () -> Void = {}

    @FocusState private var searchFieldFocused: Bool
    @FocusState private var isListFocused: Bool

    // MARK: - AI 整理（与 iOS ThoughtListView 同一组入口状态）

    private let thoughtRepository = ThoughtRepository()
    private let topicRepository = TopicRepository()
    /// 待确认池计数（AI 低置信主题归属）
    @State private var pendingConfirmationCount: Int = 0
    @State private var showConfirmationQueue = false
    /// 删除待确认的想法（非 nil 即弹确认）
    @State private var deleteConfirmThought: Thought?
    /// 「生成分享卡」面板
    @State private var shareCardThought: Thought?

    var body: some View {
        VStack(spacing: 0) {
            headerView
            confirmationBanner
            HoloHairlineDivider()
            if model.thoughts.isEmpty, model.hasLoadedOnce {
                emptyStateView
            } else {
                thoughtListView
            }
        }
        .background(Color.holoToolBackground)
        .onChange(of: model.searchText) { _, _ in
            // 输入节流合并进 model（300ms），避免逐字全量查询
            model.scheduleReload()
        }
        .onChange(of: model.sortOption) { _, _ in
            model.reload()
        }
        // ⌘F：聚焦搜索框（沿用全 App 快捷键总线）
        .onReceive(HoloShortcutBus.shared.$lastEvent.dropFirst()) { event in
            guard event?.action == .searchInCurrentModule else { return }
            searchFieldFocused = true
        }
        // AI 归类/主题归属结果落库后刷新待确认计数
        .onReceive(NotificationCenter.default.publisher(for: .thoughtDataDidChange)) { _ in
            loadPendingConfirmationCount()
        }
        .task {
            await CoreDataStack.shared.waitUntilReady()
            loadPendingConfirmationCount()
        }
        .sheet(isPresented: $showConfirmationQueue, onDismiss: {
            loadPendingConfirmationCount()
        }) {
            TopicConfirmationQueueView(
                thoughtRepository: thoughtRepository,
                topicRepository: topicRepository,
                onQueueDrained: { loadPendingConfirmationCount() })
                .frame(minWidth: 460, minHeight: 520)
        }
        // 删除二次确认（macOS 原生确认表单；文案与 iOS 删除确认一致）
        .confirmationDialog(
            "删除这条想法？",
            isPresented: Binding(
                get: { deleteConfirmThought != nil },
                set: { if !$0 { deleteConfirmThought = nil } }),
            titleVisibility: .visible,
            presenting: deleteConfirmThought
        ) { thought in
            Button("删除", role: .destructive) {
                onDeleteThought(thought)
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            // 单条删除进回收站（2026-09-06 拍板），30 天内可在「最近删除」自助恢复
            Text(String(localized: "删除后将进入回收站并保留 30 天，可在「设置 → 数据管理 → 最近删除」中恢复。"))
        }
        // 「生成分享卡」：跨平台分享卡面板
        .sheet(item: $shareCardThought) { thought in
            ThoughtShareSheet(thought: thought)
                .frame(minWidth: 480, minHeight: 640)
        }
    }

    // MARK: - 顶部一行：范围与条数 · 搜索 · 整理 · 排序

    private var headerView: some View {
        HStack(spacing: 10) {
            if let onToggleScopeTree {
                Button(action: onToggleScopeTree) {
                    Image(systemName: "sidebar.leading")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(isScopeTreeVisible ? .holoToolText : .holoToolTextSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .holoHover()
                .help(isScopeTreeVisible ? String(localized: "隐藏主题与标签") : String(localized: "显示主题与标签"))
                .accessibilityLabel(isScopeTreeVisible ? String(localized: "隐藏主题与标签") : String(localized: "显示主题与标签"))
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(scopeTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)
                Text(String(localized: "\(model.totalCount) 条"))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundColor(.holoTextPlaceholder)
            }

            Spacer(minLength: 8)

            searchBarView

            organizeMenu
            sortMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// AI 整理入口：「发现新主题」+ 待确认队列（有计数才出现）。低频动作不常驻在列表头
    private var organizeMenu: some View {
        Menu {
            Button(action: onDiscoverTopics) {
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
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 26, height: 26)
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
        .accessibilityLabel(String(localized: "AI 整理"))
    }

    private var sortMenu: some View {
        Menu {
            ForEach(Array(Self.sortOptions.enumerated()), id: \.offset) { _, option in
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
            sortMenuLabel
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(String(localized: "排序"))
    }

    private static let sortOptions: [ThoughtSortOption] = [.createdAtDescending, .createdAtAscending, .updatedAtDescending]

    private static func sortTitle(_ option: ThoughtSortOption) -> String {
        switch option {
        case .createdAtDescending: return String(localized: "最新创建")
        case .createdAtAscending: return String(localized: "最早创建")
        case .updatedAtDescending: return String(localized: "最近更新")
        case .mood: return String(localized: "心情")
        }
    }

    /// 宽时显示当前排序名；中栏收窄时只留图标，不与搜索框抢位置
    private var sortMenuLabel: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 11, weight: .medium))
                Text(Self.sortTitle(model.sortOption))
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundColor(.holoToolTextSecondary)
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 26, height: 26)
        }
    }

    /// 待确认池入口：有需要用户确认的主题归属时占一行，处理完自动消失
    @ViewBuilder
    private var confirmationBanner: some View {
        if pendingConfirmationCount > 0 {
            Button {
                showConfirmationQueue = true
            } label: {
                HStack(spacing: 6) {
                    HoloAIBadge(title: "AI 有 \(pendingConfirmationCount) 条主题归属想跟你确认")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.holoTextPlaceholder)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("mac.thought.confirmationQueueButton")
            HoloHairlineDivider()
        }
    }

    private func loadPendingConfirmationCount() {
        pendingConfirmationCount =
            (try? thoughtRepository.fetchThoughtsPendingTopicConfirmation().count) ?? 0
    }

    /// 当前范围标题（与 iOS 列表 sidebarScopeTitle 同口径）
    private var scopeTitle: String {
        switch model.scope {
        case .all:
            return String(localized: "全部想法")
        case .topic(let topicId):
            return model.topicTitleCache[topicId] ?? String(localized: "主题")
        case .userTag(let pathKey):
            return "#" + pathKey.split(separator: "/").map(String.init).joined(separator: "/")
        case .archived:
            return String(localized: "已归档")
        }
    }

    private var searchBarView: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundColor(.holoTextPlaceholder)

            TextField(String(localized: "搜索"), text: $model.searchText)
                .focused($searchFieldFocused)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(.holoToolText)
                .onSubmit {
                    if let first = model.thoughts.first {
                        onSelectThought(first.id)
                        isListFocused = true
                    }
                }
                .onKeyPress(.downArrow) {
                    if let first = model.thoughts.first {
                        onSelectThought(first.id)
                        isListFocused = true
                        return .handled
                    }
                    return .ignored
                }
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
                .accessibilityLabel(String(localized: "清空搜索"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.holoToolInset))
        .frame(minWidth: 110, maxWidth: 200)
    }

    // MARK: - 列表

    private var thoughtListView: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.thoughts.renderable) { thought in
                        MacThoughtListRow(
                            thought: thought,
                            isSelected: selectedThoughtId == thought.id,
                            onSelect: {
                                isListFocused = true
                                onSelectThought(thought.id)
                            },
                            onOpen: { onEditThought(thought.id) }) {
                            rowContextMenu(thought)
                        }
                        .id(thought.id)
                        .onAppear {
                            if model.hasMore, thought.id == model.thoughts.last?.id {
                                model.loadNextPageIfNeeded()
                            }
                        }
                        HoloHairlineDivider(leadingInset: 16)
                    }

                    if model.hasMore {
                        Color.clear
                            .frame(height: 1)
                            .onAppear {
                                model.loadNextPageIfNeeded()
                            }
                    }
                }
                .padding(.bottom, HoloSpacing.xl)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($isListFocused)
            .onKeyPress(.upArrow) {
                stepThoughtSelection(by: -1, proxy: scrollProxy)
            }
            .onKeyPress(.downArrow) {
                stepThoughtSelection(by: 1, proxy: scrollProxy)
            }
            .onKeyPress(.return) {
                guard !searchFieldFocused, let selectedThoughtId else { return .ignored }
                onEditThought(selectedThoughtId)
                return .handled
            }
        }
    }

    private func stepThoughtSelection(by delta: Int, proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !searchFieldFocused, !model.thoughts.isEmpty else { return .ignored }
        let items = model.thoughts
        let currentIndex = selectedThoughtId.flatMap { id in items.firstIndex { $0.id == id } }
        let nextIndex: Int
        if let currentIndex {
            // 键盘向下接近当前已加载尾部时先触发续载，避免停在第 80 条无法继续翻页
            if delta > 0, currentIndex >= items.count - 5, model.hasMore {
                model.loadNextPageIfNeeded()
            }
            let updatedItems = model.thoughts
            nextIndex = min(max(currentIndex + delta, 0), updatedItems.count - 1)
            let targetId = updatedItems[nextIndex].id
            onSelectThought(targetId)
            withAnimation(HoloAnimation.quick) {
                proxy.scrollTo(targetId, anchor: .center)
            }
            return .handled
        } else {
            nextIndex = delta >= 0 ? 0 : items.count - 1
            let targetId = items[nextIndex].id
            onSelectThought(targetId)
            withAnimation(HoloAnimation.quick) {
                proxy.scrollTo(targetId, anchor: .center)
            }
            return .handled
        }
    }

    @ViewBuilder
    private func rowContextMenu(_ thought: Thought) -> some View {
        Button {
            onEditThought(thought.id)
        } label: {
            Label(String(localized: "编辑"), systemImage: "pencil")
        }
        Button {
            onArchiveThought(thought)
        } label: {
            Label(
                thought.isArchived
                    ? String(localized: "移出归档")
                    : String(localized: "归档"),
                systemImage: "archivebox")
        }
        Divider()
        Button {
            copyThoughtToPasteboard(thought)
        } label: {
            Label(String(localized: "复制文字"), systemImage: "doc.on.doc")
        }
        Button {
            shareCardThought = thought
        } label: {
            Label(String(localized: "生成分享卡"), systemImage: "square.and.arrow.up")
        }
        Divider()
        Button(role: .destructive) {
            deleteConfirmThought = thought
        } label: {
            Label(String(localized: "删除想法"), systemImage: "trash")
        }
    }

    // MARK: - 空态（衬线短句 + 留白）

    private var emptyStateView: some View {
        let isSearching = !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty
        return VStack(spacing: 12) {
            Text(isSearching ? String(localized: "没有找到相关想法") : String(localized: "这里还没有想法"))
                .font(.holoEditorialSerif(size: 15))
                .foregroundColor(.holoToolTextSecondary)
            if ICloudSyncStatusService.shared.isInitialSyncPending {
                Text("正在从 iCloud 恢复数据，稍等片刻就会显示")
                    .font(.system(size: 12))
                    .foregroundColor(.holoTextPlaceholder)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
    }
}

// MARK: - 单行

/// 想法列表的一行。正文预览与元信息拆成只依赖值类型 / 单一关系的子视图：
/// 选中态、悬停态变化只重算底色，不触碰 JSON 解码与富文本排版。
private struct MacThoughtListRow<ContextMenu: View>: View {
    @ObservedObject var thought: Thought
    let isSelected: Bool
    let onSelect: () -> Void
    /// 双击：直接进入这条的编辑态
    let onOpen: () -> Void
    @ViewBuilder let contextMenu: () -> ContextMenu

    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            // 主体是 Button（而不是 onTapGesture）：行才是辅助功能里一个可聚焦、可读出正文的元素
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 9) {
                    MacThoughtRowPreview(
                        richJSON: thought.richContentJSON,
                        plainText: thought.content,
                        style: thought.appearanceStyle)
                    MacThoughtRowMeta(thought: thought)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onTapGesture(count: 2, perform: onOpen)
            .accessibilityLabel(thought.content)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityIdentifier("mac.thought.row.\(thought.id.uuidString)")

            thumbnail
            rowMenu
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            // 选中 = 暖墨底；未选中时悬停只铺一层更淡的，指针落点有回应但不抢选中态
            Color.holoToolText.opacity(isSelected ? 0.07 : (isHovering ? 0.035 : 0)))
        .overlay(alignment: .leading) {
            if isSelected {
                Capsule()
                    .fill(Color.holoToolAction)
                    .frame(width: 2.5, height: 22)
                    .padding(.leading, 1)
            }
        }
        .onHover { isHovering = $0 }
        .contextMenu(menuItems: contextMenu)
    }

    /// 有图片的想法：行尾一枚小缩略图，一眼看出这条带图
    @ViewBuilder
    private var thumbnail: some View {
        if let first = thought.sortedAttachments.first {
            ThoughtAttachmentThumbnailView(
                thumbnailData: first.thumbnailData,
                fileName: first.thumbnailFileName,
                thoughtId: thought.id)
                .frame(width: 38, height: 38)
        }
    }

    /// 悬停才出现的「⋯」（选中行常显）；与右键菜单同一组操作
    private var rowMenu: some View {
        Menu {
            contextMenu()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .opacity(isHovering || isSelected ? 1 : 0)
        .accessibilityLabel(String(localized: "更多操作"))
    }
}

/// 正文预览：只依赖内容字符串这几份值类型输入（同 ThoughtContentBody 的重算隔离思路）
private struct MacThoughtRowPreview: View {
    let richJSON: String?
    let plainText: String
    let style: ThoughtStyle

    var body: some View {
        ReadOnlyRichTextPreview(
            nodes: RichContentSerializer.nodes(richJSON: richJSON, fallbackPlainText: plainText),
            lineLimit: 3,
            compressesBlankLines: true,
            presentationStyle: style)
    }
}

/// 元信息一行：时间 · 图片数 · 标签（至多 3 个，其余折成 +N）
private struct MacThoughtRowMeta: View {
    @ObservedObject var thought: Thought

    /// 列出的是「不在正文里的」认可标签（行内 # 已在预览里高亮，不重复）
    private var tagNames: [String] {
        let inlineKeys = Set(InlineTagDetector.extractTags(from: thought.content)
            .map { ThoughtTagNormalizer.key($0) })
        return thought.recognizedTagNames.filter {
            !inlineKeys.contains(ThoughtTagNormalizer.key($0))
        }
    }

    var body: some View {
        let tags = tagNames
        let shown = tags.prefix(3)
        let hiddenCount = max(0, tags.count - shown.count)
        let photoCount = thought.sortedAttachments.count
        HStack(spacing: 8) {
            Text(thought.formattedDate)
                .monospacedDigit()
            if photoCount > 0 {
                Label("\(photoCount)", systemImage: "photo")
            }
            if !shown.isEmpty {
                Text(shown.map { "#\(ThoughtTagNormalizer.lastSegment($0))" }.joined(separator: "  "))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if hiddenCount > 0 {
                Text("+\(hiddenCount)")
                    .monospacedDigit()
            }
        }
        .font(.system(size: 11))
        .foregroundColor(.holoTextPlaceholder)
        .lineLimit(1)
    }
}
