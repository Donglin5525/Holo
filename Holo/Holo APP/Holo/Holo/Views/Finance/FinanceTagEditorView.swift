//
//  FinanceTagEditorView.swift
//  Holo
//
//  财务标签编辑（改名 / 换类型 / 管识别词 / 归档 / 删除），三件事按重要性排：
//  - FinanceTagEditorDraft：编辑草稿，表单的唯一数据源，保存逻辑只此一份
//  - FinanceTagEditorForm：表单内容，两种壳共用
//  - FinanceTagEditorPage：iOS 从「标签与对象」管理页推入的编辑页（2026-12-19 原型 ⑧）
//  - FinanceTagEditorSheet：弹层壳（统计页标签明细的「编辑」、Mac 管理页）
//

import SwiftUI

// MARK: - 编辑草稿

/// 标签编辑草稿：名称 / 类型 / 识别词。推入页与弹层壳共用同一份保存逻辑
@MainActor
struct FinanceTagEditorDraft {
    /// 被编辑的标签 id
    let tagId: UUID
    var name: String
    var groupId: String
    /// 已确认的识别词
    private(set) var aliases: [String]
    /// 是否正在输入新的识别词（输入框展开中）
    private(set) var isAddingAlias = false
    /// 输入框里还没按回车确认的识别词
    var aliasInput = ""
    /// 上次保存因「新名字与已有标签重名」被拒。留在草稿里：表单据它在名称下面报错，
    /// 用户一改名字就清掉（见 FinanceTagEditorForm）
    var showsDuplicateNameError = false

    init(tag: FinanceTagItem) {
        tagId = tag.id
        name = tag.name
        groupId = tag.groupId
        aliases = tag.aliases
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 名称为空时不能保存
    var canSave: Bool {
        !trimmedName.isEmpty
    }

    /// 实际会写进仓库的识别词 = 已确认的 + 输入框里已经打了字的
    ///（直接点「保存」时，输入框里没按回车的词不会丢）
    var resolvedAliases: [String] {
        let pending = aliasInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pending.isEmpty, !isDuplicateAlias(pending) else { return aliases }
        return aliases + [pending]
    }

    /// 与进入编辑时的标签相比是否有改动
    func hasChanges(comparedTo tag: FinanceTagItem) -> Bool {
        trimmedName != tag.name || groupId != tag.groupId || resolvedAliases != tag.aliases
    }

    /// 写回仓库。归档与保存走同一次写入，刚改过的名称 / 类型 / 识别词不会丢。
    /// 新名字与已有标签重名时仓库整次不写，返回 `.duplicateName`（同时在草稿里记下报错）
    mutating func persist(isArchived: Bool? = nil) -> FinanceTagSaveOutcome {
        let outcome = FinanceTagRepository.shared.updateTag(
            id: tagId,
            name: trimmedName,
            groupId: groupId,
            aliases: resolvedAliases,
            isArchived: isArchived
        )
        showsDuplicateNameError = outcome == .duplicateName
        return outcome
    }

    mutating func removeAlias(_ alias: String) {
        aliases.removeAll { $0 == alias }
    }

    mutating func beginAddingAlias() {
        isAddingAlias = true
    }

    /// 收起输入框：打了字的算一条识别词
    mutating func endAliasInput() {
        appendAlias(aliasInput)
        aliasInput = ""
        isAddingAlias = false
    }

    /// 输入框回车：有内容就收下并清空、接着输下一条；空的就直接收起
    mutating func submitAliasInput() {
        if aliasInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            endAliasInput()
        } else {
            appendAlias(aliasInput)
            aliasInput = ""
        }
    }

    private func isDuplicateAlias(_ alias: String) -> Bool {
        aliases.contains { $0.caseInsensitiveCompare(alias) == .orderedSame }
    }

    /// 空的、重复的（不区分大小写）不留
    private mutating func appendAlias(_ raw: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !isDuplicateAlias(cleaned) else { return }
        aliases.append(cleaned)
    }
}

// MARK: - 删除确认

/// 「删除标签」二次确认的内容：标题 / 正文 / 按钮文案只此一处，推入页与弹层壳共用
struct FinanceTagDeleteConfirmation {
    let tagName: String
    let transactionCount: Int

    var title: String {
        String(localized: "删除「\(tagName)」？")
    }

    var message: String {
        String(localized: "会从 \(transactionCount) 笔账单上去掉这个标签。账单本身不受影响。")
    }
}

extension View {
    /// 删除标签的底部二次确认
    func financeTagDeleteConfirm(
        _ confirmation: Binding<FinanceTagDeleteConfirmation?>,
        presentation: HoloBottomSheetPresentation = .overlay,
        onConfirm: @escaping () -> Void
    ) -> some View {
        holoBottomConfirm(
            isPresented: Binding(
                get: { confirmation.wrappedValue != nil },
                set: { if !$0 { confirmation.wrappedValue = nil } }
            ),
            title: confirmation.wrappedValue?.title ?? "",
            message: confirmation.wrappedValue?.message,
            cancelTitle: String(localized: "先不删"),
            confirmTitle: String(localized: "去掉标签"),
            presentation: presentation,
            onConfirm: onConfirm
        )
    }

    /// 「放弃修改？」确认：文案只此一处，推入页与弹层壳共用
    func financeTagDiscardConfirm(
        isPresented: Binding<Bool>,
        presentation: HoloBottomSheetPresentation,
        onConfirm: @escaping () -> Void
    ) -> some View {
        holoBottomConfirm(
            isPresented: isPresented,
            title: String(localized: "放弃修改？"),
            message: String(localized: "你有未保存的修改，确定要退出吗？"),
            cancelTitle: String(localized: "继续编辑"),
            confirmTitle: String(localized: "放弃"),
            presentation: presentation,
            onConfirm: onConfirm
        )
    }
}

// MARK: - 表单内容（两种壳共用）

struct FinanceTagEditorForm: View {
    @Binding var draft: FinanceTagEditorDraft
    /// 点「先收起来（归档）」
    let onArchive: () -> Void

    @FocusState private var isAliasInputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            nameBlock
            typeBlock
            aliasBlock
            archiveBlock
        }
        .padding(.top, 4)
    }

    private var nameBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            label("名称")
            TextField(String(localized: "标签名称"), text: $draft.name)
                .font(.system(size: 16))
                .foregroundStyle(Color.holoToolText)
                // 原型是 8pt 内边距 + 一行 16px 文字；系统输入框本身比一行文字略高，
                // 内边距收到 7pt，底线位置才与原型对齐
                .padding(.vertical, 7)
                .overlay(alignment: .bottom) { nameUnderline }
                // 保存被重名拒绝后，一改名字提示就让位；再点保存才重新校验
                .onChange(of: draft.name) { _, _ in draft.showsDuplicateNameError = false }
                .accessibilityIdentifier("finance.tagEditor.name")

            if draft.showsDuplicateNameError {
                Text("已经有叫这个名字的标签了")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.holoToolError)
                    .padding(.top, 6)
                    .accessibilityIdentifier("finance.tagEditor.nameError")
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    /// 名称输入框底线：报错时换成错误色
    @ViewBuilder
    private var nameUnderline: some View {
        if draft.showsDuplicateNameError {
            Rectangle()
                .fill(Color.holoToolError)
                .frame(height: 0.5)
        } else {
            HoloHairlineDivider()
        }
    }

    private var typeBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            label("类型")
            help("决定它出现在「对象」还是「标签」那一组。")
            FinanceTagFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(FinanceTagRepository.shared.groups) { group in
                    FinanceTagChip(
                        title: group.name,
                        isObject: group.isObjectGroup,
                        isSelected: draft.groupId == group.id
                    ) {
                        draft.groupId = group.id
                    }
                }
            }
            .padding(.top, 8)
        }
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    private var aliasBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            label("自动识别")
            help("记账时，名称里出现这些词，就会提示带上这个标签。只是提示，不会自动带上。")
            FinanceTagFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(draft.aliases.indices, id: \.self) { index in
                    FinanceTagAliasChip(title: draft.aliases[index]) {
                        draft.removeAlias(draft.aliases[index])
                    }
                }
                if draft.isAddingAlias {
                    aliasInput
                } else {
                    FinanceTagChip(title: String(localized: "+ 添加"), isDashed: true) {
                        draft.beginAddingAlias()
                        // 输入框这一帧才插入视图，下一拍再把焦点给它
                        DispatchQueue.main.async { isAliasInputFocused = true }
                    }
                }
            }
            .padding(.top, 8)
        }
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    /// 就地输入框：与虚线「+ 添加」同一个胶囊外形
    private var aliasInput: some View {
        TextField(String(localized: "识别词"), text: $draft.aliasInput)
            .font(.system(size: 13))
            .foregroundStyle(Color.holoToolText)
            .focused($isAliasInputFocused)
            .submitLabel(.done)
            .onSubmit { draft.submitAliasInput() }
            .frame(minWidth: 96, maxWidth: 140)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.holoToolAction.opacity(0.08)))
            .overlay(
                Capsule().strokeBorder(Color.holoToolAction, style: StrokeStyle(lineWidth: 0.8, dash: [3, 2]))
            )
            .onChange(of: isAliasInputFocused) { _, focused in
                if !focused { draft.endAliasInput() }
            }
            .accessibilityIdentifier("finance.tagEditor.aliasInput")
    }

    private var archiveBlock: some View {
        Button(action: onArchive) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("先收起来（归档）")
                        .font(.system(size: 14.5))
                        .foregroundStyle(Color.holoToolText)
                    Text("不想在列表里看到它时用，账单上的标签会保留")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { HoloHairlineDivider() }
        }
        .buttonStyle(.plain)
        .padding(.top, 10)
        .accessibilityIdentifier("finance.tagEditor.archive")
    }

    /// 表单小标签（12.5pt 次要色）
    private func label(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 12.5))
            .foregroundStyle(Color.holoToolTextSecondary)
    }

    /// 标签下的一句说明（13pt 次要色，1.6 倍行高）：行间用 lineSpacing，
    /// 首行上方与末行下方各补半个行距（与原型的行盒一致，下面的胶囊才不会贴上来）
    private func help(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 13))
            .lineSpacing(5)
            .foregroundStyle(Color.holoToolTextSecondary)
            .padding(.top, 5.5)
            .padding(.bottom, 2.5)
    }
}

/// 识别词胶囊：文字 + 右侧 ×，× 的点按热区 22pt
private struct FinanceTagAliasChip: View {
    let title: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 13))
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .frame(width: 15, height: 15)
                    .background(Circle().fill(Color.holoToolInset))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "删除识别词 \(title)"))
            // 22pt 热区上下各溢出胶囊 4pt（原型同款负外边距），胶囊本身保持 27pt 高、与「+ 添加」同高
            .padding(.vertical, -4)
        }
        .foregroundStyle(Color.holoToolText)
        .padding(.leading, 11)
        .padding(.trailing, 5)
        .padding(.vertical, 6)
        .overlay(Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.6))
    }
}

#if os(iOS)
// MARK: - 推入式编辑页（iOS：从「标签与对象」管理页推入）

struct FinanceTagEditorPage: View {
    /// 进入编辑时的标签快照：id 用于写回，原值用于判断有没有改动
    let tag: FinanceTagItem
    /// 页面底部被财务模块页签栏占住的高度（由管理页从宿主一路传进来；弹层里为 0）
    let bottomBarInset: CGFloat

    @Environment(\.dismiss) private var dismiss
    @State private var draft: FinanceTagEditorDraft
    @State private var deleteConfirmation: FinanceTagDeleteConfirmation?
    @State private var showDiscardAlert = false
    @State private var keyboardHeight: CGFloat = 0

    init(tag: FinanceTagItem, bottomBarInset: CGFloat) {
        self.tag = tag
        self.bottomBarInset = bottomBarInset
        _draft = State(initialValue: FinanceTagEditorDraft(tag: tag))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView(showsIndicators: false) {
                FinanceTagEditorForm(draft: $draft) { archive() }
                    .padding(.horizontal, HoloSpacing.page)
                    .padding(.bottom, 28)
            }
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { saveBar }
        .toolbar(.hidden, for: .navigationBar)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let endFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            keyboardHeight = endFrame.origin.y >= holoScreenHeight() ? 0 : endFrame.height
        }
        // 自绘顶栏、隐藏系统导航栏后系统返回手势失效，由这里接管本页的右滑返回
        .swipeBackToDismiss(ignoreNavigationStack: true) { requestClose() }
        // 本页压在财务模块底部页签栏下面，页内 overlay 会被页签栏盖住，
        // 所以底部卡一律用贴底 sheet 呈现（放弃确认与弹层壳共用同一份文案）
        .financeTagDiscardConfirm(isPresented: $showDiscardAlert, presentation: .sheet) {
            dismiss()
        }
        .financeTagDeleteConfirm($deleteConfirmation, presentation: .sheet) { deleteTag() }
    }

    /// 顶栏：‹ 返回 ｜ 编辑标签 ｜ 删除
    private var header: some View {
        ZStack {
            Text("编辑标签")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.holoToolText)
                .lineLimit(1)
                .padding(.horizontal, 72)
            HStack {
                Button {
                    requestClose()
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .medium))
                        Text("返回")
                            .font(.system(size: 14))
                    }
                    .foregroundStyle(Color.holoToolAction)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("finance.tagEditor.back")

                Spacer()

                Button {
                    requestDelete()
                } label: {
                    Text("删除")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.holoToolError)
                        .padding(.horizontal, 4)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("finance.tagEditor.delete")
            }
        }
        .frame(height: 40)
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    /// 贴底主按钮（主按钮全 App 贴底）；在财务模块里垫在底部页签栏上面。
    /// 键盘弹出时页签栏已被键盘盖住，这段让位要去掉，否则按钮和键盘之间空出一条
    private var saveBar: some View {
        VStack(spacing: 0) {
            HoloHairlineDivider()
            Button("保存") { save() }
                .buttonStyle(.holoPrimaryFullWidth)
                .disabled(!draft.canSave)
                .accessibilityIdentifier("finance.tagEditor.save")
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, 10)
        }
        .padding(.bottom, keyboardHeight > 0 ? 0 : bottomBarInset)
        .background(Color.holoToolBackground)
    }

    /// 返回与右滑返回共用：有改动先确认，没改动直接回列表
    private func requestClose() {
        if draft.hasChanges(comparedTo: tag) {
            showDiscardAlert = true
        } else {
            dismiss()
        }
    }

    /// 新名字与已有标签重名时仓库整次不写：页面留着，表单在「名称」下面报错
    private func save() {
        guard draft.persist() == .saved else { return }
        dismiss()
    }

    private func archive() {
        guard draft.persist(isArchived: true) == .saved else { return }
        dismiss()
    }

    private func requestDelete() {
        deleteConfirmation = FinanceTagDeleteConfirmation(
            tagName: tag.name,
            transactionCount: FinanceTagRepository.shared.transactionCount(forTag: tag.name)
        )
    }

    private func deleteTag() {
        FinanceTagRepository.shared.deleteTag(id: tag.id, removeFromTransactions: true)
        dismiss()
    }
}
#endif

// MARK: - 弹层壳（统计页标签明细的「编辑」、Mac 管理页）

struct FinanceTagEditorSheet: View {
    let tag: FinanceTagItem
    /// 保存后回传新名字；归档 / 删除后回传 nil
    var onSaved: ((String?) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var draft: FinanceTagEditorDraft
    @State private var deleteConfirmation: FinanceTagDeleteConfirmation?
    @State private var showDiscardAlert = false

    init(tag: FinanceTagItem, onSaved: ((String?) -> Void)? = nil) {
        self.tag = tag
        self.onSaved = onSaved
        _draft = State(initialValue: FinanceTagEditorDraft(tag: tag))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { requestClose() }
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Text("编辑标签")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Button("保存") { save() }
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolAction)
                    .disabled(!draft.canSave)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            HoloHairlineDivider()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    FinanceTagEditorForm(draft: $draft) { archive() }
                    deleteRow
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.bottom, 24)
            }
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        // 有未保存修改时下拉关不掉（回弹），改走与「取消」相同的放弃确认；没修改时照旧直接关
        .interactiveDismissDisabled(draft.hasChanges(comparedTo: tag))
        .sheetDismissGuard { requestClose() }
        .financeTagDiscardConfirm(isPresented: $showDiscardAlert, presentation: .overlay) {
            dismiss()
        }
        .financeTagDeleteConfirm($deleteConfirmation) { deleteTag() }
    }

    /// 弹层壳没有顶栏「删除」位，删除入口放在表单最下面
    private var deleteRow: some View {
        Button {
            deleteConfirmation = FinanceTagDeleteConfirmation(
                tagName: tag.name,
                transactionCount: FinanceTagRepository.shared.transactionCount(forTag: tag.name)
            )
        } label: {
            HStack {
                Text("删除标签")
                    .foregroundStyle(Color.holoToolError)
                Spacer()
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 取消与下拉关闭共用：有改动先确认，没改动直接关（与推入页同一口径）
    private func requestClose() {
        if draft.hasChanges(comparedTo: tag) {
            showDiscardAlert = true
        } else {
            dismiss()
        }
    }

    /// 只回传真正保存下来的名字：新名字与已有标签重名时仓库整次不写，
    /// 弹层留着（表单在「名称」下面报错），也不回传
    private func save() {
        guard draft.persist() == .saved else { return }
        onSaved?(draft.trimmedName)
        dismiss()
    }

    private func archive() {
        guard draft.persist(isArchived: true) == .saved else { return }
        onSaved?(nil)
        dismiss()
    }

    private func deleteTag() {
        FinanceTagRepository.shared.deleteTag(id: tag.id, removeFromTransactions: true)
        onSaved?(nil)
        dismiss()
    }
}
