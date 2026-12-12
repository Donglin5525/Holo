//
//  MacThoughtDetailView.swift
//  HoloMac
//
//  三栏工作台 · 右栏：选中想法的阅读态（Mac 专属）
//
//  2026-12-05 桌面整治后的结构——只留对读者有信息量的东西：
//    固定头部一行：时间 · 心情 ·（已归档）｜ 编辑 · 更多
//    正文：ReadOnlyRichTextView 全文（richContentJSON 优先 / content 纯文本回退）
//    标签 chips（点击切到该标签的浏览范围）
//    AI 归类确认区（有待确认的 AI 标签才出现；保留 / 拒绝，交互对齐 iOS 编辑器）
//    附件缩略图（有才出现）
//    引用 / 被引用（有才出现；点击联动跳转）
//    「你之前也写过」语义召回（命中才出现）
//  去掉的：「原样」这类内部样式名、常驻的编辑/归档/删除三个按钮、每个分区标题前的图标、
//  以及底部的「信息」区（创建时间 / 更新时间 / 来源设备编号）——归档与删除收进「更多」菜单。
//  写库与选中态联动由工作台统一承担，与 iOS 同口径。
//

import SwiftUI
import CoreData

struct MacThoughtDetailView: View {

    /// 选中想法 id（nil = 未选择）
    let thoughtId: UUID?
    /// 中栏当前列表（先命中内存，未命中再查库——引用跳转可跨范围）
    let listThoughts: [Thought]
    /// 点引用对端想法：联动切右栏（由工作台接）
    let onOpenThought: (UUID) -> Void
    /// 点「编辑」：打开编辑器（由工作台接）
    var onEditThought: (UUID) -> Void = { _ in }
    /// 点「归档/移出归档」：写库与选中态联动由工作台统一承担
    var onArchiveThought: (Thought) -> Void = { _ in }
    /// 点「删除」并经二次确认后：由工作台软删（与 iOS 同口径）
    var onDeleteThought: (Thought) -> Void = { _ in }
    /// 点标签 chip：切到该标签的浏览范围（由工作台接）
    let onTagTap: (String) -> Void
    /// 点主题 chip：切到该主题的浏览范围（由工作台接）
    var onOpenTopic: ((Topic) -> Void)? = nil

    private let thoughtRepository = ThoughtRepository()

    /// 解析后的当前想法（NSManagedObject 活对象，字段变更自动反映）
    @State private var thought: Thought?

    // AI 归类确认区：当前想法可展示的 AI 标签分配（只读回显 + 确认/拒绝）
    @State private var aiAssignments: [ThoughtTagAssignment] = []

    // 附件大图浏览
    @State private var showAttachmentGallery = false
    @State private var galleryStartIndex = 0

    // 删除二次确认（文案与 iOS 编辑器/列表删除确认同一口径）
    @State private var showDeleteConfirm = false
    /// 「生成分享卡」面板
    @State private var shareCardThought: Thought?

    var body: some View {
        Group {
            if let thought {
                detailContent(thought)
            } else {
                placeholderView
            }
        }
        .background(Color.holoToolBackground)
        .task(id: thoughtId) {
            resolveThought()
            refreshAIAssignments()
        }
        // AI 整理结果落库 / 归并应用后刷新确认区（幂等）
        .onReceive(NotificationCenter.default.publisher(for: .thoughtDataDidChange)) { _ in
            refreshAIAssignments()
        }
        // 删除二次确认（macOS 原生确认表单）
        .confirmationDialog(
            "删除这条想法？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let current = thought {
                    onDeleteThought(current)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(String(localized: "删除后将进入回收站并保留 30 天，可在「设置 → 数据管理 → 最近删除」中恢复。"))
        }
    }

    // MARK: - 解析

    /// 中栏列表优先；跨范围引用跳转查库（fetchById 过滤归档，
    /// 兜底 fetchByIdInternal 保证被引用的归档想法仍可读）
    private func resolveThought() {
        guard let thoughtId else {
            thought = nil
            return
        }
        if let cached = listThoughts.first(where: { $0.id == thoughtId }), cached.isRenderable {
            thought = cached
            return
        }
        thought = (try? thoughtRepository.fetchById(thoughtId))
            ?? (try? thoughtRepository.fetchByIdInternal(thoughtId))
    }

    // MARK: - 未选择（衬线短句 + 留白）

    private var placeholderView: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("选择一条想法")
                .font(.holoEditorialSerifFixed(size: 20))
                .foregroundColor(.holoToolTextSecondary)
            HoloHairlineDivider()
                .frame(width: 36)
                .padding(.top, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(.bottom, 80)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 详情

    private func detailContent(_ thought: Thought) -> some View {
        VStack(spacing: 0) {
            headerBar(thought)
            HoloHairlineDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    bodySection(thought)
                    aiClassificationSection(thought)
                    tagSection(thought)
                    topicSection(thought)
                    attachmentSection(thought)
                    referenceSection(thought)
                    relatedSection(thought)
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 28)
                .frame(maxWidth: 660, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .sheet(isPresented: $showAttachmentGallery) {
                ThoughtGalleryView(
                    attachments: thought.sortedAttachments,
                    startIndex: galleryStartIndex)
            }
        }
    }

    /// 固定头部：时间 · 心情 ·（已归档）｜ 编辑 · 更多
    private func headerBar(_ thought: Thought) -> some View {
        HStack(spacing: 8) {
            Text(thought.formattedDate)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundColor(.holoToolTextSecondary)

            if let mood = thought.moodType {
                Text("\(mood.emoji) \(mood.displayName)")
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
            }

            if thought.isArchived {
                Text(String(localized: "已归档"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.holoTextPlaceholder)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.holoToolTextSecondary.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }

            Spacer(minLength: 12)

            Button {
                onEditThought(thought.id)
            } label: {
                Text(String(localized: "编辑"))
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.holoToolText.opacity(0.06)))
            .holoHover()
            .help(String(localized: "编辑 (⌘E)"))
            .keyboardShortcut("e", modifiers: .command)
            .accessibilityIdentifier("mac.thought.editButton")

            Menu {
                Button {
                    onArchiveThought(thought)
                } label: {
                    Label(
                        thought.isArchived
                            ? String(localized: "移出归档")
                            : String(localized: "归档"),
                        systemImage: "archivebox")
                }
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
                    showDeleteConfirm = true
                } label: {
                    Label(String(localized: "删除想法"), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.holoToolTextSecondary)
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(String(localized: "更多操作"))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 10)
        .background(Color.holoToolBackground)
        .sheet(item: $shareCardThought) { target in
            ThoughtShareSheet(thought: target)
                .frame(minWidth: 480, minHeight: 640)
        }
    }

    /// 正文：结构化阅读管线全文渲染（无行数上限）
    private func bodySection(_ thought: Thought) -> some View {
        ReadOnlyRichTextView(
            nodes: RichContentSerializer.nodes(
                richJSON: thought.richContentJSON,
                fallbackPlainText: thought.content),
            deletedReferenceIds: deletedNoteIds(thought),
            onTokenTap: { node in
                switch node {
                case .tag(_, let displayPath):
                    onTagTap(displayPath)
                case .reference(let noteId, _, _):
                    onOpenThought(noteId)
                case .taskMark, .text:
                    break
                }
            },
            lineLimit: nil,
            presentationStyle: thought.appearanceStyle)
            .onTapGesture(count: 2) {
                onEditThought(thought.id)
            }
    }

    // MARK: - 标签

    /// 标签 chips（认可标签 + 旧 UI 开关下的 AI 标签，点击切范围）
    @ViewBuilder
    private func tagSection(_ thought: Thought) -> some View {
        let recognizedTagNames = thought.recognizedTagNames
        // V3 新 UI：AI 产出的标签退为内部索引，只在 AI 归类确认区出现
        let aiTagNames = ThoughtSemanticFeatureFlags.uiEnabled ? [] : thought.visibleAITagNames
        if !recognizedTagNames.isEmpty || !aiTagNames.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(recognizedTagNames, id: \.self) { name in
                    tagChip(name: name)
                }
                ForEach(aiTagNames, id: \.self) { name in
                    tagChip(name: name)
                }
            }
        }
    }

    private func tagChip(name: String) -> some View {
        Button {
            onTagTap(name)
        } label: {
            HStack(spacing: 3) {
                if let emoji = ThoughtTagEmojiStore.emoji(forKey: name) {
                    Text(emoji).font(.system(size: 11))
                }
                Text("#\(ThoughtTagNormalizer.lastSegment(name))")
            }
            .font(.system(size: 12))
            .foregroundColor(.holoToolTextSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.holoToolTextSecondary.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "按标签 \(name) 浏览"))
    }

    // MARK: - 主题

    /// 这条想法所属的主题（与卡片底部主题徽章同一投影口径：生效中的归属，至多全部列出）
    @ViewBuilder
    private func topicSection(_ thought: Thought) -> some View {
        let topics = ThoughtTopicLinkProjection.effectiveTopics(for: thought)
            .filter { $0.statusEnum == .active || $0.statusEnum == .classification }
        if !topics.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(topics.renderable, id: \.id) { topic in
                    topicChip(topic)
                }
            }
        }
    }

    /// 主题 chip：叶形小图标是「主题」的辨识符（区别于带 # 的标签），点击切到该主题
    private func topicChip(_ topic: Topic) -> some View {
        Button {
            onOpenTopic?(topic)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 9, weight: .semibold))
                Text(topic.title)
                    .lineLimit(1)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(Color.holoSuccessText)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.holoSuccess.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .disabled(onOpenTopic == nil)
        .accessibilityLabel(String(localized: "按主题 \(topic.title) 浏览"))
    }

    // MARK: - AI 归类（单条确认）

    /// AI 建议标签回显 + 保留/拒绝（数据通道与交互对齐 iOS 编辑器 AI 归类确认区：
    /// fetchVisibleAIAssignments 只读回显；确认走 confirmAssignment（ai→confirmedAI），
    /// 拒绝走 rejectAssignmentCurrentOnly（仅本条 → rejectedAI），全局抑制放右键菜单）
    @ViewBuilder
    private func aiClassificationSection(_ thought: Thought) -> some View {
        if !aiAssignments.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    HoloAIBadge(title: "AI 归类")
                    Text(String(localized: "合适的保留，不合适的拒绝"))
                        .font(.system(size: 11))
                        .foregroundColor(.holoTextPlaceholder)
                }
                FlowLayout(spacing: 6) {
                    ForEach(aiAssignments.renderable, id: \.id) { assignment in
                        aiAssignmentChip(assignment, thoughtId: thought.id)
                    }
                }
            }
        }
    }

    /// AI 标签 chip：未确认时提供保留/拒绝操作（与 iOS 编辑器 aiTagChip 同交互）
    private func aiAssignmentChip(_ assignment: ThoughtTagAssignment, thoughtId: UUID) -> some View {
        let tagName = assignment.tag?.name ?? ""
        let isConfirmed = assignment.source == ThoughtTagAssignment.Source.confirmedAI.rawValue

        return HStack(spacing: 4) {
            // AI 归类展示归一化后的完整主题路径（#碎碎念/加班），与列表/编辑器口径一致
            Text("#\(ThoughtTagNormalizer.displayPath(tagName))")
                .font(.system(size: 12))
                .foregroundColor(isConfirmed ? .holoToolText : .holoToolTextSecondary)

            if !isConfirmed {
                Button {
                    let service = ThoughtOrganizationService()
                    service.confirmAssignment(assignmentId: assignment.id)
                    ThoughtClassificationFeedbackStore.log(.confirm, thoughtId: thoughtId, tagName: tagName)
                    refreshAIAssignments()
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color.holoSuccessText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "保留 AI 标签 \(tagName)"))

                // 仅本条不适合（不写全局抑制偏好，不影响未来推荐）
                Button {
                    let service = ThoughtOrganizationService()
                    service.rejectAssignmentCurrentOnly(assignmentId: assignment.id)
                    ThoughtClassificationFeedbackStore.log(.rejectCurrent, thoughtId: thoughtId, tagName: tagName)
                    refreshAIAssignments()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color.holoError)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "拒绝 AI 标签 \(tagName)"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            isConfirmed
                ? Color.holoToolTextSecondary.opacity(0.09)
                : Color.holoAI.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .fixedSize(horizontal: true, vertical: false)
        // 全局抑制放右键菜单（与 iOS 长按菜单对位）
        .contextMenu {
            if !isConfirmed {
                Button(role: .destructive) {
                    let service = ThoughtOrganizationService()
                    service.rejectAndRecord(assignmentId: assignment.id, tagName: tagName)
                    ThoughtClassificationFeedbackStore.log(.suppressGlobal, thoughtId: thoughtId, tagName: tagName)
                    refreshAIAssignments()
                } label: {
                    Label("以后不要推荐 #\(tagName)", systemImage: "hand.raised")
                }
            }
        }
    }

    /// 刷新 AI 归类标签（确认/拒绝后与整理结果落库后调用）
    private func refreshAIAssignments() {
        guard let thoughtId else {
            aiAssignments = []
            return
        }
        aiAssignments = (try? thoughtRepository.fetchVisibleAIAssignments(thoughtId: thoughtId)) ?? []
    }

    // MARK: - 相关旧想法（语义召回）

    /// 「你之前也写过」：本机向量召回相关旧想法（含「不相关」反馈写入）；
    /// 复用 iOS ThoughtRelatedSection，命中才渲染、未建索引安静留空
    @ViewBuilder
    private func relatedSection(_ thought: Thought) -> some View {
        if !ThoughtAIAudience.isExcluded(thought),
           ThoughtSemanticFeatureFlags.resurfacingEnabled {
            ThoughtRelatedSection(
                thoughtID: thought.id,
                content: thought.content,
                onOpenThought: { targetId in
                    onOpenThought(targetId)
                })
        }
    }

    // MARK: - 附件

    @ViewBuilder
    private func attachmentSection(_ thought: Thought) -> some View {
        let attachments = thought.sortedAttachments
        if !attachments.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(Array(attachments.renderable.enumerated()), id: \.element.id) { index, attachment in
                    Button {
                        galleryStartIndex = index
                        showAttachmentGallery = true
                    } label: {
                        ThoughtAttachmentThumbnailView(
                            thumbnailData: attachment.thumbnailData,
                            fileName: attachment.thumbnailFileName,
                            thoughtId: thought.id)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 引用 / 被引用

    /// 引用关系对。与 ThoughtRelatedSection（AI 语义召回，含「不相关」反馈写入）
    /// 是两个概念；这里只读展示 ThoughtReference 关系事实。
    @ViewBuilder
    private func referenceSection(_ thought: Thought) -> some View {
        let outgoing = linkItems(from: thought.references, peer: \.targetThought)
        let incoming = linkItems(from: thought.referencedBy, peer: \.sourceThought)
        if !outgoing.isEmpty || !incoming.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !outgoing.isEmpty {
                    linkGroup(String(localized: "引用"), items: outgoing)
                }
                if !incoming.isEmpty {
                    linkGroup(String(localized: "被引用"), items: incoming)
                }
            }
        }
    }

    private func linkGroup(_ title: String, items: [MacThoughtLinkItem]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionLabel(title)
            ForEach(items) { item in
                linkRow(item)
            }
        }
    }

    /// 引用对端快照（displayText 优先，回退对端首行/正文；对端已删用快照）
    private func linkItems(from refs: NSSet?, peer: KeyPath<ThoughtReference, Thought?>) -> [MacThoughtLinkItem] {
        ((refs as? Set<ThoughtReference>) ?? [])
            .map { ref -> MacThoughtLinkItem in
                let peerThought = ref[keyPath: peer]
                let deleted = peerThought == nil || peerThought?.deletedAt != nil
                var title = ref.displayText ?? ""
                if title.isEmpty, let firstLine = peerThought?.firstLine, !firstLine.isEmpty {
                    title = firstLine
                }
                if title.isEmpty, let content = peerThought?.content, !content.isEmpty {
                    title = String(content.prefix(60))
                }
                if title.isEmpty, let snapshot = ref.snapshot, !snapshot.isEmpty {
                    title = String(snapshot.prefix(60))
                }
                return MacThoughtLinkItem(
                    id: ref.id,
                    peerThoughtId: peerThought?.id,
                    title: title.isEmpty ? String(localized: "已删除的想法") : title,
                    date: ref.createdAt,
                    deleted: deleted)
            }
            .sorted { $0.date > $1.date }
    }

    private func linkRow(_ item: MacThoughtLinkItem) -> some View {
        Button {
            if let peerId = item.peerThoughtId {
                onOpenThought(peerId)
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.title)
                    .font(.system(size: 13))
                    .foregroundColor(item.deleted ? .holoTextPlaceholder : .holoToolText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text(item.date.formatted(.dateTime.year().month().day()))
                    .font(.system(size: 11))
                    .foregroundColor(.holoTextPlaceholder)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.peerThoughtId == nil)
        .accessibilityLabel(String(localized: "打开引用的想法：\(item.title)"))
    }

    /// 分区标题：纯排印（字距 + 弱化色），不加前置图标
    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.1)
            .foregroundColor(.holoToolTextSecondary)
            .lineLimit(1)
    }

    /// 正文渲染的「目标已删除」引用集合（node.noteId = 目标想法主键）
    private func deletedNoteIds(_ thought: Thought) -> Set<UUID> {
        guard let refs = thought.references as? Set<ThoughtReference> else { return [] }
        var out = Set<UUID>()
        for ref in refs {
            guard let target = ref.targetThought, target.deletedAt == nil else {
                if let targetId = ref.targetThought?.id { out.insert(targetId) }
                continue
            }
        }
        return out
    }
}

// MARK: - 引用条目

private struct MacThoughtLinkItem: Identifiable {
    let id: UUID              // ThoughtReference 主键
    let peerThoughtId: UUID?  // 对端想法（引用→目标 / 被引用→来源）
    let title: String
    let date: Date
    let deleted: Bool
}
