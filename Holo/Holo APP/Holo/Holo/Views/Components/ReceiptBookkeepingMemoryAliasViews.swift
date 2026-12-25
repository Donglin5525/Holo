//
//  ReceiptBookkeepingMemoryAliasViews.swift
//  Holo
//
//  「AI 记账记忆 · 同款商品」词条归集子视图与统一别名录入表单（iOS + Mac 共享）。
//  1:1 落实终极融合版原型：
//  - 默认无卡（holoToolBackground 纸底 + 0.5pt holoToolBorder 细线）；
//  - 一页一橙（常规列表页仅顶栏 + 唯一主强调，空态仅主按钮）；
//  - 固定字号（16pt 标准名 / 13pt 别名标签 / 12pt 分区与说明 / 15pt 输入框）；
//  - 靛灰标识「对话记住」，暖浅槽标识「手动添加」；
//  - 全部删除/清空与有草稿取消统一走底锚定确认，空草稿直接关闭。
//

import SwiftUI

// MARK: - 「同款商品」页签内容（按标准名归集）

struct ReceiptItemAliasTabContent: View {
    let groups: [ReceiptItemAliasGroup]
    let totalGroupCount: Int
    let totalAliasCount: Int
    let hasSearchQuery: Bool
    var bottomBarInset: CGFloat = 0
    let onAddNew: () -> Void
    let onAddAliasToGroup: (String) -> Void
    let onRequestRemoveEntry: (ReceiptItemAliasEntry) -> Void
    let onRequestClearAll: () -> Void

    var body: some View {
        if totalAliasCount == 0 {
            emptyState
        } else if hasSearchQuery && groups.isEmpty {
            noSearchResultState
        } else {
            aliasList
        }
    }

    private var aliasList: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(String(localized: "同款商品词条"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.holoToolTextSecondary)
                    Spacer()
                    Text(String(localized: "\(totalGroupCount) 组 · \(totalAliasCount) 条别名"))
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                        .monospacedDigit()
                }
                .padding(.top, 18)
                .padding(.bottom, 8)

                Rectangle()
                    .fill(Color.holoToolBorder)
                    .frame(height: 0.5)

                ForEach(groups) { group in
                    aliasGroupRow(group)
                }

                legendRow
                    .padding(.top, 12)

                Text(String(localized: "同词条下的写法会自动合并算频次、比价与补货周期。"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.top, 8)

                VStack(alignment: .leading, spacing: 0) {
                    Rectangle()
                        .fill(Color.holoToolBorder)
                        .frame(height: 0.5)

                    Button(action: onRequestClearAll) {
                        Text(String(localized: "仅清空同款商品"))
                            .font(.system(size: 15))
                            .foregroundColor(.holoToolError)
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Rectangle()
                        .fill(Color.holoToolBorder)
                        .frame(height: 0.5)
                }
                .padding(.top, 22)

                Text(String(localized: "已随 iCloud 同步；清空操作不影响分类映射规则。"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.top, 12)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, bottomBarInset + 32)
        }
        .background(Color.holoToolBackground)
    }

    private func aliasGroupRow(_ group: ReceiptItemAliasGroup) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(group.canonicalName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)

                Spacer()

                Text(String(localized: "\(group.entries.count) 个别名"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .monospacedDigit()
            }

            FlowLayout(spacing: 6) {
                ForEach(group.entries) { entry in
                    aliasChip(entry)
                }

                Button {
                    onAddAliasToGroup(group.canonicalName)
                } label: {
                    Text(String(localized: "+ 别名"))
                        .font(.system(size: 12))
                        .foregroundColor(.holoToolTextSecondary)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(
                                    Color.holoToolBorder,
                                    style: StrokeStyle(lineWidth: 0.75, dash: [3, 2.5])
                                )
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)
        }
    }

    private func aliasChip(_ entry: ReceiptItemAliasEntry) -> some View {
        let isAI = entry.source == .chatAI
        return HStack(spacing: 5) {
            Text(entry.displaySource)
                .font(.system(size: 13))
                .foregroundColor(isAI ? .holoAI : .holoToolText)
                .lineLimit(1)

            Button {
                onRequestRemoveEntry(entry)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(isAI ? Color.holoAI.opacity(0.75) : .holoToolTextSecondary)
                    .frame(width: 18, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "移除别名 \(entry.displaySource)"))
        }
        .padding(.leading, 11)
        .padding(.trailing, 5)
        .frame(height: 30)
        .background(isAI ? Color.holoAI.opacity(0.10) : Color.holoToolInset)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var legendRow: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.holoAI.opacity(0.10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(Color.holoAI.opacity(0.75), lineWidth: 1)
                    }
                    .frame(width: 10, height: 10)
                Text(String(localized: "对话记住"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
            }

            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.holoToolInset)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(Color.holoToolBorder, lineWidth: 1)
                    }
                    .frame(width: 10, height: 10)
                Text(String(localized: "手动添加"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(width: 38, height: 1)
                .padding(.bottom, 4)

            Text(String(localized: "还没有同款商品归并"))
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(.holoToolText)

            Text(String(localized: "在对话里说「山姆鲜奶和 MM鲜牛奶是同一款」会自动记在这里，也可手动添加。"))
                .font(.system(size: 13))
                .foregroundColor(.holoToolTextSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .frame(maxWidth: 268)

            Button(String(localized: "添加同款商品"), action: onAddNew)
                .buttonStyle(.holoPrimary)
                .padding(.top, 8)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, bottomBarInset)
        .background(Color.holoToolBackground)
    }

    private var noSearchResultState: some View {
        VStack(spacing: 12) {
            Spacer()

            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(width: 38, height: 1)
                .padding(.bottom, 4)

            Text(String(localized: "未找到匹配的同款商品"))
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(.holoToolText)

            Text(String(localized: "换个词试试，或点击右上角新增。"))
                .font(.system(size: 13))
                .foregroundColor(.holoToolTextSecondary)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, bottomBarInset)
        .background(Color.holoToolBackground)
    }
}

// MARK: - 同款商品别名录入表单体（供统一新建抽屉复用）

struct ReceiptItemAliasFormBody: View {
    @Binding var canonicalName: String
    @Binding var aliasSource: String

    private var trimmedCanonical: String {
        canonicalName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedSource: String {
        aliasSource.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var previewReady: Bool {
        !trimmedCanonical.isEmpty
            && !trimmedSource.isEmpty
            && ReceiptAIUserPreferenceStore.normalizeAliasKey(trimmedCanonical)
                != ReceiptAIUserPreferenceStore.normalizeAliasKey(trimmedSource)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "标准商品名称"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)

                    TextField(String(localized: "例如：MM鲜牛奶"), text: $canonicalName)
                        .font(.system(size: 15))
                        .foregroundColor(.holoToolText)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(Color.holoToolSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                        }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "小票上的其他写法（别名）"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)

                    TextField(String(localized: "例如：山姆巴氏鲜奶"), text: $aliasSource)
                        .font(.system(size: 15))
                        .foregroundColor(.holoToolText)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(Color.holoToolSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                        }
                }

                Group {
                    if previewReady {
                        Text(String(localized: "生效效果：看到「\(trimmedSource)」时，自动并入「\(trimmedCanonical)」一起统计。"))
                    } else {
                        Text(String(localized: "保存后，新写法将并入该词条合并算频次、比价与补货。"))
                    }
                }
                .font(.system(size: 13))
                .foregroundColor(.holoToolTextSecondary)
                .lineSpacing(3)
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.holoToolInset)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .background(Color.holoToolBackground)
    }
}
