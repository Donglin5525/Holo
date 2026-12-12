//
//  ThoughtCardView.swift
//  Holo
//
//  观点模块 - 想法卡片组件
//  显示单条想法的预览信息
//

import SwiftUI
import CoreData

// MARK: - ThoughtCardView

/// 想法卡片视图
/// 设计参考：
/// - 卡片底色，圆角 16pt，0.5pt 描边（无阴影，容器安静、正文为主角）
/// - 顶部：日期 + 状态
/// - 中间：内容预览（2-3 行）
/// - 底部：标签 + 引用数
struct ThoughtCardView: View {

    // MARK: - Metrics（2026-09-25 flomo 改版：视觉参数集中，便于验收微调）

    private enum Metrics {
        /// 卡片内边距
        static let padding = ThoughtLayout.contentInset
        /// 顶部/正文/底部三区块间距
        static let sectionSpacing = ThoughtLayout.cardGap
        /// 主题弱徽章字色强度（绿=主题语义，降强度不当强调色用）
        /// 标签 chip 底色透明度（统一值，前景仍用用户自选色）
        static let tagChipBackgroundOpacity: Double = 0.08
    }

    // MARK: - Properties

    @ObservedObject var thought: Thought
    /// 点卡片进入编辑器（阅读与编辑合流后的唯一打开路径）
    var onNavigate: (() -> Void)?
    /// 待确认徽章点按：直达编辑器 AI 确认位（列表注入滚动意图；不传时回落 onNavigate）
    var onConfirmNavigate: (() -> Void)? = nil
    var onTagTap: ((String) -> Void)?
    /// 更多操作：移入主题（可选，由列表页接主题选择器）
    var onMoveToTopic: (() -> Void)?
    /// 更多操作：归档（可选）
    var onArchive: (() -> Void)?
    /// 更多操作：重新整理（可选，failed/已整理均可提供）
    var onRetryOrganize: (() -> Void)?
    /// 更多操作：删除（可选）
    var onDelete: (() -> Void)?
    /// 归档操作显示文案（默认「归档」，归档视图下传「恢复」）
    var archiveActionTitle: String = String(localized: "归档")
    /// P0 分级判定输入：用户认可标签集合（归一化 key）。
    /// 列表主入口传入；其他低频调用点不传时降级为「有 ai 标签即待确认」。
    var recognizedTagKeys: Set<String>? = nil
    /// V3 新 UI：点主题徽章「更改主题」（由列表接主题选择器）
    var onChangeTopic: (() -> Void)?
    /// V3 新 UI：点主题徽章「从这条移除」（列表接 TopicRepository.remove）
    var onRemoveTopic: ((Topic) -> Void)?
    /// P1（2026-09-27）：轻点主题行进入主题详情（脉络可逛）；纠错收进长按菜单
    var onOpenTopic: ((Topic) -> Void)?

    /// 操作菜单是否展示
    @State private var showActionSheet = false
    /// V3 主题徽章的纠错菜单
    @State private var topicMenuTopic: Topic? = nil
    /// 「为什么归这里」理由面板（2026-10-12 主题双通道 B1：信任界面——
    /// AI 归属给逐字依据，手动/历史归属给来源说明，零猜测）
    @State private var reasonSheetTopic: Topic? = nil
    @State private var reasonEvidence: (relation: String, verifierQuote: String?, engineVersion: String?)? = nil
    /// 「…」菜单删除的二次确认（软删进回收站，提示可恢复）
    @State private var showDeleteConfirm = false
    /// 与头图是同一张照片的附件：列表里不再重复显示（判定见 ThoughtHeroDuplicateResolver）
    @State private var heroDuplicateAttachmentIDs: Set<UUID> = []
    /// 分享卡面板
    @State private var showShareCard = false
    /// 菜单项的连环弹层意图：菜单自身收起动画结束前请求新弹层会被系统静默丢弃
    /// （真机实证：分享卡点了没反应），先记意图、待菜单收起后再真正弹出。
    private enum PendingMenuAction {
        case shareCard
        case deleteConfirm
    }
    @State private var pendingMenuAction: PendingMenuAction?
    /// 附件大图浏览（与编辑器明细页同一交互：点缩略图进全屏大图，单击屏幕任意处关闭）
    @State private var showAttachmentGallery = false
    @State private var galleryStartIndex = 0

    // MARK: - Body

    var body: some View {
        // AI 标签名单次取用：状态徽章与底部标签行原本各查一遍，
        // 每次访问都要重新遍历 Core Data 的标签分配关系
        let aiTagNames = thought.visibleAITagNames
        let hero = thought.resolveHeroVisual(in: CoreDataStack.shared.viewContext)
        let duplicatesKey = ThoughtHeroDuplicateResolver.key(hero: hero, attachments: thought.sortedAttachments)
        return VStack(alignment: .leading, spacing: 0) {
            // 头图通栏（有显式头图才出现；贴卡片顶边，不进卡片内边距）
            ThoughtHeroListPreview(placement: hero, style: thought.appearanceStyle) {
                onNavigate?()
            }
            cardPaper(aiTagNames: aiTagNames, hero: hero)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: HoloRadius.lg)
                .fill(thought.appearanceStyle.listPaper)
                // 2026-09-25 flomo 改版：去阴影改细描边——阴影是卡片厚重感的主要来源，
                // 连续浏览时让注意力回到正文（容器安静原则）
                .overlay(
                    RoundedRectangle(cornerRadius: HoloRadius.lg)
                        .stroke(thought.appearanceStyle.listBorder, lineWidth: 0.5)
                )
        )
        // 照片头图通栏自己占住卡片顶边，纸张装饰改画在它下方的纸面里（见 cardPaper）
        .overlay {
            if !ThoughtHeroListPreview.isPhotoBand(hero) {
                ThoughtStyleCardDecoration(style: thought.appearanceStyle).allowsHitTesting(false)
            }
        }
        .task(id: duplicatesKey) {
            heroDuplicateAttachmentIDs = await ThoughtHeroDuplicateResolver.duplicateIDs(
                hero: hero, attachments: thought.sortedAttachments,
                in: CoreDataStack.shared.viewContext)
        }
        .contentShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
        .holoHover()
        .holoRecordArrival(thought.id, domain: .thought)
        // 卡片根不再挂打开手势（详情页已下线）：正文区域自己处理单击进编辑器，
        // 根手势若并存会与「…」按钮、标签 chip 抢单击。
        // 挂在卡片根（与「…」菜单不同锚点，避免连环弹层冲突）
        .holoBottomConfirm(
            isPresented: $showDeleteConfirm,
            title: String(localized: "删除这条想法？"),
            message: String(localized: "删除后将进入回收站并保留 30 天，可在「设置 → 数据管理 → 最近删除」中恢复。"),
            confirmTitle: String(localized: "删除"),
            presentation: .sheet
        ) {
            onDelete?()
        }
        // 分享面板同样挂卡片根：与「…」菜单锚点解耦后，菜单收起完成再请求才可靠弹出
        .sheet(isPresented: $showShareCard) {
            ThoughtShareSheet(thought: thought)
        }
        // 附件大图（挂卡片根与编辑器明细页同款）：点缩略图进全屏，单击屏幕任意处关闭
        #if canImport(UIKit)
        .fullScreenCover(isPresented: $showAttachmentGallery) {
            ThoughtGalleryView(
                attachments: thought.sortedAttachments,
                startIndex: galleryStartIndex
            )
        }
        #else
                .sheet(isPresented: $showAttachmentGallery) {
            ThoughtGalleryView(
                attachments: thought.sortedAttachments,
                startIndex: galleryStartIndex
            )
        }
        #endif
        // 「为什么归这里」理由面板（长按菜单入口；confirmationDialog 收起后再弹，
        // 与 pendingMenuAction 同理走一小段延迟避免连环弹层被系统丢弃）
        .sheet(item: $reasonSheetTopic) { topic in
            TopicMembershipReasonSheet(
                thought: thought,
                topic: topic,
                evidence: reasonEvidence,
                onOpenTopic: { target in
                    reasonSheetTopic = nil
                    onOpenTopic?(target)
                })
                .task(id: topic.id) {
                    guard let store = await ThoughtSemanticPipeline.shared.store else { return }
                    reasonEvidence = try? await store.loadRelationEvidence(thoughtID: thought.id, topicID: topic.id) ?? nil
                }
        }
        // 菜单收起动画（约 0.4s）走完后再弹目标层；提前请求会被弹层系统丢弃
        .onChange(of: showActionSheet) { _, isPresented in
            guard !isPresented, let action = pendingMenuAction else { return }
            pendingMenuAction = nil
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 500_000_000)
                switch action {
                case .shareCard: showShareCard = true
                case .deleteConfirm: showDeleteConfirm = true
                }
            }
        }
    }

    // MARK: - 纸面（日期行 + 正文 + 标签）

    /// 卡片纸面。有头图通栏时紧贴通栏下沿：日期行自身 44 高，日期文字落在行中线，
    /// 与照片之间的留白就是这 12；无头图时与原排版逐项相同（顶部内边距 + 区块间距）。
    /// 照片通栏卡片的纸张装饰只画在这一段（01 §6.5：装饰不能覆盖头图主体）。
    @ViewBuilder
    private func cardPaper(aiTagNames: [String], hero: ResolvedPlacement) -> some View {
        let hasBand = ThoughtHeroListPreview.occupiesSpace(hero)
        let paper = VStack(alignment: .leading, spacing: 0) {
            // 顶部：日期 + 状态
            headerView(aiTagNames: aiTagNames)
            // 中间：内容预览
            contentView
                .padding(.top, hasBand ? 0 : Metrics.sectionSpacing)
            // 底部：标签 + 引用信息
            footerView(aiTagNames: aiTagNames)
                .padding(.top, Metrics.sectionSpacing)
        }
        .padding(.horizontal, Metrics.padding)
        .padding(.top, hasBand ? 0 : Metrics.padding)
        .padding(.bottom, Metrics.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        if ThoughtHeroListPreview.isPhotoBand(hero) {
            paper.overlay { ThoughtStyleCardDecoration(style: thought.appearanceStyle).allowsHitTesting(false) }
        } else {
            paper
        }
    }

    // MARK: - 顶部区域

    private func headerView(aiTagNames: [String]) -> some View {
        HStack(spacing: 8) {
            // 日期
            Text(thought.formattedDate)
                .font(ThoughtLayout.secondary)
                .foregroundColor(.holoToolTextSecondary)

            Spacer()

            ThoughtStyleSignature(style: thought.appearanceStyle)

            // 标签级 AI 排除：淡金盾牌角标（提示而不喧宾，2026-10-21 方案画板⑤）
            if ThoughtAIAudience.isExcluded(thought) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoAIShieldTint)
                    .accessibilityLabel(String(localized: "不参与 AI"))
            }

            // V3 新 UI：AI 整理状态（整理中/待确认/失败）不进主路径
            if !ThoughtSemanticFeatureFlags.uiEnabled {
                ThoughtCardStatusBadge(
                    thought: thought,
                    aiTagNames: aiTagNames,
                    recognizedTagKeys: recognizedTagKeys,
                    onRetryOrganize: onRetryOrganize,
                    onOpenConfirmation: onConfirmNavigate ?? onNavigate
                )
            }

            // 更多操作按钮（仅当至少有一个可用操作时才展示）
            if hasAvailableActions {
                Button {
                    HapticManager.light()
                    showActionSheet = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(width: 44, height: 44)
                        // iOS 26 plain 按钮热区会收缩到图标笔画，44×44 里大半是点不动的
                        // 空白（真机「时灵时不灵」的根因）；显式声明热区=整个 frame
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "更多操作"))
                    // 用独立 Button 隔断父卡片的打开手势；点菜单不能同时进入编辑器。
                    .holoBottomActionSheet(
                        isPresented: $showActionSheet,
                        title: String(localized: "操作"),
                        presentation: .sheet
                    ) {
                        var list: [HoloBottomAction] = []
                        #if canImport(UIKit)
                        if let onNavigate {
                            list.append(HoloBottomAction(String(localized: "编辑")) { onNavigate() })
                        }
                        #endif
                        list.append(HoloBottomAction(String(localized: "复制文字")) {
                            copyThoughtToPasteboard(thought)
                        })
                        list.append(HoloBottomAction(String(localized: "生成分享卡")) {
                            pendingMenuAction = .shareCard
                            showActionSheet = false
                        })
                        if let onRetryOrganize, !ThoughtSemanticFeatureFlags.uiEnabled {
                            list.append(HoloBottomAction(String(localized: "重新整理")) { onRetryOrganize() })
                        }
                        if let onMoveToTopic {
                            list.append(HoloBottomAction(String(localized: "移入主题")) { onMoveToTopic() })
                        }
                        if let onArchive {
                            list.append(HoloBottomAction(archiveActionTitle) { onArchive() })
                        }
                        if onDelete != nil {
                            list.append(HoloBottomAction(String(localized: "删除"), role: .destructive) {
                                pendingMenuAction = .deleteConfirm
                                showActionSheet = false
                            })
                        }
                        return list
                    }
            }
        }
        .overlay(alignment: .bottom) {
            ThoughtStyleHeaderRule(style: thought.appearanceStyle).allowsHitTesting(false)
        }
    }

    /// 是否存在至少一个可用的更多操作（含「编辑」兜底入口）
    private var hasAvailableActions: Bool {
        onNavigate != nil || onMoveToTopic != nil || onArchive != nil || onRetryOrganize != nil || onDelete != nil
    }

    // MARK: - 内容区域

    private var contentView: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            if thought.appearanceStyle.photosLead, !visibleAttachments.isEmpty { inlineAttachmentsView }
            HStack(alignment: .top, spacing: HoloSpacing.md) {
                if thought.appearanceStyle == .calendar { ThoughtCardDateMark(date: thought.createdAt) }
            // 内容渲染整体下沉到 ThoughtContentBody：它只依赖内容字符串本身，
            // 点「…」弹菜单、整理队列状态变化等状态型重算不会触碰解码与排版。
            // 正文入口用 Button 承载（2026-09-17 真机「无法编辑历史想法」事故修法）：
            // 纯 onTapGesture 在 iOS 26 不响应触摸；且 Button 外严禁再包
            // .accessibilityElement(children: .ignore)——实证会吞触摸（引用列表
            // 同款教训），Button 自身已合并 label 子元素，无障碍信息直接挂在 Button 上。
            // ⚠️ contentShape 必须声明在 label 内部（探针实证：label 内=命中，Button 外=0 命中）：
            // 挂在 Button 外不参与 Button 自身的点击识别；正文 label 全是禁命中内容
            // （禁交互 UITextView + 禁命中测宽层）时，Button 会因无可命中实体而整体失效。
            Button {
                onNavigate?()
            } label: {
                ThoughtContentBody(
                    richJSON: thought.richContentJSON,
                    fallbackPlainText: thought.content,
                    style: thought.appearanceStyle
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "想法内容"))
            .accessibilityValue(MarkdownTextView.accessibilityText(
                richJSON: thought.richContentJSON,
                fallbackPlainText: thought.content
            ))
            .accessibilityHint(String(localized: "轻点编辑这条想法"))
            }

            if !thought.appearanceStyle.photosLead, !visibleAttachments.isEmpty {
                inlineAttachmentsView
            }
        }
        .padding(.leading, thought.appearanceStyle == .fold ? HoloSpacing.md : 0)
        .padding(.trailing, thought.appearanceStyle == .post ? HoloSpacing.lg : 0)
    }

    // MARK: - 底部区域

    private func footerView(aiTagNames: [String]) -> some View {
        // P1（2026-09-27）双行分离：第一行 = 用户 #标签 + 引用数；第二行 = 主题行
        // （只展示主题名称，轻点进主题、长按纠错）。
        // spacing 0 + 主题行自带 top padding：两行全空（新用户常见）时卡片底部不多占位
        VStack(alignment: .leading, spacing: 0) {
            tagAndReferenceRow(aiTagNames: aiTagNames)
            if ThoughtSemanticFeatureFlags.uiEnabled, onRemoveTopic != nil {
                topicBadgeRow
            }
        }
    }

    private func tagAndReferenceRow(aiTagNames: [String]) -> some View {
        HStack(spacing: 0) {
            // V3 新 UI：AI 产出的标签退为内部索引，卡片只展示用户标签 + 主题弱徽章
            let aiNames = ThoughtSemanticFeatureFlags.uiEnabled ? [] : aiTagNames
            // 认可口径（自己打的 + 确认过 AI 建议的）走 assignment 事实源：
            // tagArray 兼容镜像混有编辑保存时回填的 AI 标签；确认过的 AI 标签也
            // 必须在这里出现，否则「确认=收进标签库」的承诺在卡片上看不到兑现
            // 行内标签已在正文高亮渲染，底部不再重复列（真机反馈：三处重复）
            let inlineKeys = Set(InlineTagDetector.extractTags(from: thought.content)
                .map { ThoughtTagNormalizer.key($0) })
            let recognizedTagNames = thought.recognizedTagNames.filter {
                !inlineKeys.contains(ThoughtTagNormalizer.key($0))
            }
            // PRD AC-05：卡片最多展示 3 个标签（手动 ≤2 + AI ≤1），超出以 +N 提示
            let presentation = ThoughtTagPresentation.card(
                manualNames: recognizedTagNames,
                aiNames: aiNames,
                manualLimit: 2,
                aiLimit: 1
            )

            if !presentation.isEmpty {
                // 用户标签与 AI 标签同时展示，同名标签只展示一次。
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(presentation.manualNames, id: \.self) { tagName in
                            // 颜色信息存在 ThoughtTag 上，按名称回查兼容镜像
                            if let tag = thought.tagArray.first(where: {
                                ThoughtTagNormalizer.key($0.name) == ThoughtTagNormalizer.key(tagName)
                            }) {
                                tagChip(tag)
                            }
                        }
                        ForEach(presentation.aiNames, id: \.self) { tagName in
                            aiTagChip(tagName)
                        }
                        if presentation.hiddenCount > 0 {
                            Text("+\(presentation.hiddenCount)")
                                .font(ThoughtLayout.metadata)
                                .foregroundColor(.holoToolTextSecondary)
                        }
                    }
                }
            } else if !ThoughtSemanticFeatureFlags.uiEnabled, thought.organizedStatus == "processing" {
                // 正在整理（V3 新 UI 下不出现：AI 过程不进主路径）
                Text("AI 正在整理...")
                    .font(ThoughtLayout.metadata)
                    .foregroundColor(.holoToolTextSecondary)
            }

            Spacer()

            // 引用信息
            let refCount = thought.referenceCount + thought.referencedByCount
            if refCount > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "link")
                        .font(.system(size: 12))
                    Text("\(refCount)")
                        .font(ThoughtLayout.metadata)
                }
                // 引用数是信息不是操作：品牌橙只留给主操作（2026-09-25 颜色纪律）
                .foregroundColor(.holoToolTextSecondary)
            }
        }
    }

    // MARK: - V3 主题行（P1 双行制）

    /// 卡片底部的主题行（V3 §4.3 + P1 §3.2）：来自 ThoughtTopicLink 投影，最多 2 个。
    /// 只展示主题名称；来源保留在无障碍说明，轻点进详情、长按出纠错菜单。
    private var topicBadgeRow: some View {
        let topics = ThoughtTopicLinkProjection.effectiveTopics(for: thought)
            .filter { $0.statusEnum == .active || $0.statusEnum == .classification }
            .prefix(2)
        return Group {
            if !topics.isEmpty {
                // 放得下时并排，放不下时上下排列；不能用徽章的理想宽度撑大整张卡片。
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Array(topics), id: \.id) { topic in
                            topicBadge(topic)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(topics), id: \.id) { topic in
                            topicBadge(topic)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // padding 在有内容的分支内：无主题行时不占位（校验实锤 2026-09-27）
                .padding(.top, 6)
            }
        }
    }

    private func topicBadge(_ topic: Topic) -> some View {
        // 可见徽章只保留名称；VoiceOver 继续说明来源，避免 AI 归类冒充用户决定。
        let source = ThoughtTopicLinkProjection.membershipSource(of: thought, in: topic)
        let sourceAX: String
        switch source {
        case .ai:
            sourceAX = String(localized: "Holo 自动归入")
        case .user:
            sourceAX = String(localized: "你加入的")
        default:
            sourceAX = String(localized: "已归入")
        }
        return Button {
            HapticManager.light()
            onOpenTopic?(topic)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 9, weight: .semibold))
                Text(topic.title)
                    .font(ThoughtLayout.metadata)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundColor(Color.holoSuccessText)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minHeight: 28)
            .background(Color.holoSuccess.opacity(0.09))
            .cornerRadius(HoloRadius.sm)
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("thought.topic.\(thought.id.uuidString).\(topic.id.uuidString)")
        // 轻点=进主题详情（脉络可逛）；纠错菜单收进长按（P1 行为变化，原轻点弹菜单）
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                HapticManager.light()
                topicMenuTopic = topic
            }
        )
        // 徽章是子 Button，独占点击不触发卡片进详情（父子 onTapGesture 双触发坑）
        .contentShape(Rectangle())
        .accessibilityLabel(String(localized: "主题 \(topic.title)，\(sourceAX)，轻点查看脉络"))
        .accessibilityHint(String(localized: "长按可更改或移除"))
        .holoBottomActionSheet(
            isPresented: Binding(
                get: { topicMenuTopic?.id == topic.id },
                set: { if !$0 { topicMenuTopic = nil } }
            ),
            title: String(localized: "「\(topic.title)」· 这条想法"),
            presentation: .sheet
        ) {
            [
                HoloBottomAction(String(localized: "为什么归这里？")) {
                    let target = topic
                    topicMenuTopic = nil
                    reasonEvidence = nil
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        reasonSheetTopic = target
                    }
                },
                HoloBottomAction(String(localized: "更改主题…")) {
                    topicMenuTopic = nil
                    onChangeTopic?()
                },
                HoloBottomAction(String(localized: "从这条移除"), role: .destructive) {
                    topicMenuTopic = nil
                    onRemoveTopic?(topic)
                }
            ]
        }
    }

    /// 列表里实际展示的附件：与头图是同一张照片的不再重复
    private var visibleAttachments: [ThoughtAttachment] {
        thought.sortedAttachments.filter { !heroDuplicateAttachmentIDs.contains($0.id) }
    }

    private var inlineAttachmentsView: some View {
        let sources = visibleAttachments.map {
            ThoughtPaperPhotoSource(id: $0.id, thumbnailData: $0.thumbnailData, fileName: $0.thumbnailFileName, thoughtId: thought.id)
        }
        return ThoughtCardPaperPhotos(sources: sources, style: thought.appearanceStyle) { id in
            guard let index = visibleAttachments.firstIndex(where: { $0.id == id }) else { return }
            HapticManager.light()
            galleryStartIndex = thought.sortedAttachments.firstIndex(where: { $0.id == id }) ?? index
            showAttachmentGallery = true
        }
    }

    // MARK: - 标签 Chip

    private func tagChip(_ tag: ThoughtTag) -> some View {
        Button {
            onTagTap?(tag.name)
        } label: {
            // 展示叶段名（路径是存储结构，不进 UI 文案）；筛选仍用完整路径。
            // 有 emoji 图标时以图标代替 # 前缀，无 emoji 恢复 # 前缀（2026-09-26 R0 冒烟修复）
            let emoji = ThoughtTagEmojiStore.emoji(forKey: tag.name)
            // 排除标签转淡金盾系配色（2026-10-21 标签级 AI 排除）
            let chipColor = tag.excludeFromAI ? Color.holoAIShieldTint : tag.tagColor
            HStack(spacing: 3) {
                if let emoji {
                    Text(emoji)
                        .font(.system(size: 11))
                    Text(ThoughtTagNormalizer.lastSegment(tag.name))
                } else {
                    Text("#\(ThoughtTagNormalizer.lastSegment(tag.name))")
                }
                if tag.excludeFromAI {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 9, weight: .semibold))
                }
            }
                .font(ThoughtLayout.metadata)
                .foregroundColor(chipColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(chipColor.opacity(Metrics.tagChipBackgroundOpacity))
                .cornerRadius(HoloRadius.sm)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "按标签 \(tag.name) 筛选"))
    }

    // MARK: - AI 标签 Chip（灰色调 + AI 角标）

    private func aiTagChip(_ tagName: String) -> some View {
        Button {
            onTagTap?(tagName)
        } label: {
            HStack(spacing: 3) {
                // AI 归类展示完整主题路径（#碎碎念/加班），让「归到了哪」一眼可见；筛选仍用原始路径
                Text("#\(ThoughtTagNormalizer.displayPath(tagName))")
                    .font(ThoughtLayout.metadata)
                    .foregroundColor(.holoToolTextSecondary)

                Text("AI")
                    .font(ThoughtLayout.metadata.weight(.semibold))
                    // 微标不做半透明降档：深色下会跌破可读线
                    .foregroundColor(.holoToolTextSecondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.holoToolTextSecondary.opacity(0.08))
            .cornerRadius(HoloRadius.sm)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "按 AI 标签 \(tagName) 筛选"))
    }
}

// MARK: - 主题归属理由面板（2026-10-12 主题双通道 B1）

/// 长按主题徽章「为什么归这里？」：AI 归属给判定值 + 逐字依据（可回源不硬造），
/// 手动/历史归属给来源说明。只读不改判定；「查看主题」直达主题详情（定义卡所在）。
private struct TopicMembershipReasonSheet: View {
    let thought: Thought
    let topic: Topic
    let evidence: (relation: String, verifierQuote: String?, engineVersion: String?)?
    var onOpenTopic: ((Topic) -> Void)?

    @Environment(\.dismiss) private var dismiss

    private var sourceText: String {
        switch ThoughtTopicLinkProjection.membershipSource(of: thought, in: topic) {
        case .user: return String(localized: "你加入的")
        case .ai: return String(localized: "Holo 自动归入")
        case .legacy: return String(localized: "早期整理归入")
        case nil: return String(localized: "已归入")
        }
    }

    private var relationText: String? {
        switch evidence?.relation {
        case "fits_category": return String(localized: "符合「\(topic.title)」这个类别的定义")
        case "same_thread": return String(localized: "和「\(topic.title)」谈论同一件事")
        default: return nil
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: HoloSpacing.md) {
                HStack(spacing: 6) {
                    Image(systemName: "leaf.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.holoSuccess)
                    Text(sourceText)
                        .font(ThoughtLayout.secondary)
                        .foregroundColor(.holoTextSecondary)
                }
                if let relationText {
                    Text(relationText)
                        .font(ThoughtLayout.body)
                        .foregroundColor(.holoTextPrimary)
                }
                if let quote = evidence?.verifierQuote, !quote.isEmpty {
                    Text("「\(quote)」")
                        .font(ThoughtLayout.secondary)
                        .foregroundColor(.holoTextSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: HoloRadius.md)
                            .fill(Color.holoSuccess.opacity(0.07)))
                }
                if let engine = evidence?.engineVersion, !engine.isEmpty {
                    Text(String(localized: "判定引擎 \(engine)"))
                        .font(ThoughtLayout.metadata)
                        .foregroundColor(.holoTextPlaceholder)
                }
                // A1.6：只承诺这条（pair 级）不复活，不再承诺「同类内容不收」；
                // 长期规则引导进主题详情的「这个主题收什么」定义编辑器（「查看主题」直达）
                Text(String(localized: "不想要这个归属：长按徽章「从这条移除」，移出后，Holo 不会再自动把这条归到这里；想让它以后少收这类内容，到主题的「这个主题收什么」写一句规则。"))
                    .font(ThoughtLayout.metadata)
                    .foregroundColor(.holoTextPlaceholder)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, HoloSpacing.lg)
            .padding(.top, HoloSpacing.md)
            .navigationTitle(String(localized: "为什么归这里"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.navLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(.holoPrimary)
                }
                ToolbarItem(placement: HoloToolbarPlacement.navTrailing) {
                    Button(String(localized: "查看主题")) {
                        onOpenTopic?(topic)
                    }
                    .foregroundColor(.holoPrimary)
                    .fontWeight(.semibold)
                }
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
        }
        .holoSheetShell()
        // 可选长引文超出半屏时需要全屏档才能读全
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 状态徽章子视图

/// 卡片右上角的状态徽章（整理中/待确认/整理失败）。
/// 独立成视图并在此订阅整理队列：队列的进度/断网状态跳变只重算这个小徽章，
/// 不再把整张卡片（乃至整个列表）拖进状态型重算。
private struct ThoughtCardStatusBadge: View {

    let thought: Thought
    let aiTagNames: [String]
    var recognizedTagKeys: Set<String>? = nil
    var onRetryOrganize: (() -> Void)?
    var onOpenConfirmation: (() -> Void)?

    @ObservedObject private var orgQueue = ThoughtOrganizationQueue.shared

    /// 徽章点按语义：整理失败可重试、待确认进详情确认位；nil = 纯展示态
    private enum StatusBadgeAction {
        case retryOrganize
        case openConfirmation
    }

    var body: some View {
        // 正常态不说话：已归类/已整理对用户没有信息量，徽章只在需要用户知道异动时亮
        if let status = organizationDisplayStatus {
            switch status.action {
            case .retryOrganize:
                if let onRetryOrganize {
                    Button {
                        onRetryOrganize()
                    } label: {
                        badgeLabel(status)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "整理失败，点按重试"))
                } else {
                    badgeLabel(status)
                }
            case .openConfirmation:
                if let onOpenConfirmation {
                    Button {
                        onOpenConfirmation()
                    } label: {
                        badgeLabel(status)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "查看 AI 归纳建议"))
                    .accessibilityHint(String(localized: "打开详情，确认或拒绝 AI 给这条想法打的标签"))
                } else {
                    badgeLabel(status)
                }
            case nil:
                badgeLabel(status)
            }
        }
    }

    private func badgeLabel(_ status: (title: String, icon: String, color: Color, action: StatusBadgeAction?)) -> some View {
        HStack(spacing: 4) {
            Image(systemName: status.icon)
                .font(.system(size: 9, weight: .semibold))
            Text(status.title)
                .font(ThoughtLayout.metadata)
        }
        .foregroundColor(status.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minHeight: 28)
        .background(status.color.opacity(0.1))
        .clipShape(Capsule())
        // iOS 26 plain 按钮会把命中区收缩到文字内容：显式声明热区=可视胶囊
        .contentShape(Capsule())
    }

    /// 徽章三态：整理中（含等网络）/ 待确认 / 整理失败（可点重试）；正常态返回 nil 不渲染
    private var organizationDisplayStatus: (title: String, icon: String, color: Color, action: StatusBadgeAction?)? {
        if thought.organizedStatus == "processing" {
            return (String(localized: "整理中"), "smallcircle.filled.circle", .holoPrimary, nil)
        }
        if thought.organizedStatus == "pending" {
            // 断网挂起的 pending 实际是「等网络恢复再整理」，如实告知而非装作在整理
            if orgQueue.isOffline {
                return (String(localized: "整理中"), "wifi.slash", .holoToolTextSecondary, nil)
            }
            return (String(localized: "整理中"), "smallcircle.filled.circle", .holoPrimary, nil)
        }
        // failed 优先于待确认：用户需要先知道失败并可一键重试
        if thought.organizedStatus == "failed" {
            return (String(localized: "整理失败"), "exclamationmark.circle.fill", .holoError, .retryOrganize)
        }
        // 「待确认」：含新标签或低置信主题，点徽章直达详情页确认位（D-07′，规则集中在 Policy）
        if showsPendingConfirmation {
            return (String(localized: "待确认"), "questionmark.circle", .holoToolAction, .openConfirmation)
        }
        return nil
    }

    /// 卡片层待确认判定：优先用精确认可集合（D-07′ 新标签语义），降级为「有 ai 标签」
    private var showsPendingConfirmation: Bool {
        guard thought.organizedStatus == "organized" else { return false }
        if let recognizedTagKeys {
            return ThoughtOrganizationPresentationPolicy.cardShowsPendingConfirmation(
                organizedStatus: thought.organizedStatus,
                hasPendingTagConfirmation: ThoughtOrganizationPresentationPolicy.aiTagPresentation(
                    hasAITagAssignments: !aiTagNames.isEmpty,
                    aiTagNames: aiTagNames,
                    recognizedTagKeys: recognizedTagKeys
                ) == .pendingConfirmation,
                topicConfidence: thought.topicConfidence
            )
        }
        // 降级：无认可集合时以「存在 ai 标签或低置信主题」近似
        let lowConfidenceTopic = thought.topicConfidence > 0
            && thought.topicConfidence < ThoughtRepository.topicConfirmationThreshold
        return !aiTagNames.isEmpty || lowConfidenceTopic
    }
}

// MARK: - 内容预览子视图

/// 卡片正文预览。只依赖内容字符串这两份值类型输入：SwiftUI 在父卡片因菜单、
/// 队列状态等重算时，会因输入相等直接跳过这里的 body——JSON 解码、富文本排版
/// （长笔记的主要成本）随之整体消失，卡片状态型重算降为常数成本。
private struct ThoughtContentBody: View {

    let richJSON: String?
    let fallbackPlainText: String
    var style: ThoughtStyle = .plain

    var body: some View {
        let nodes = RichContentSerializer.nodes(
            richJSON: richJSON,
            fallbackPlainText: fallbackPlainText
        )
        // 所有卡片内容都走结构化阅读管线；没有 rich JSON 的存量纯文本也先转成 text/tag
        // 节点，避免列表外层重新走一套 Text/ExpandableText，导致 Markdown、空行和行距漂移。
        // 长文只在列表做预览，但通过同一套排版测量明确提示“点击查看全文”。
        // 预览压掉空白行：行数配额让给有效文字（详情页/编辑器仍忠实原文格式）。
        ReadOnlyRichTextPreview(
            nodes: nodes,
            lineLimit: 7,
            compressesBlankLines: true,
            presentationStyle: style
        )
    }
}

// MARK: - Preview

#Preview("想法卡片") {
    VStack(spacing: 16) {
        Text("预览需要 Core Data context")
            .font(ThoughtLayout.body)
            .foregroundColor(.holoToolTextSecondary)
    }
    .padding()
    .background(Color.holoToolBackground)
}
