//
//  TaskAttachmentGrid.swift
//  Holo
//
//  附件网格视图 — 3 列 LazyVGrid，支持添加/删除/查看
//

import SwiftUI
import CoreData

struct TaskAttachmentGridItem: Identifiable {
    let id: UUID
    let objectID: NSManagedObjectID
    let thumbnailFileName: String
    let thumbnailData: Data?
}

struct TaskAttachmentGrid: View {
    let attachments: [TaskAttachmentGridItem]
    let taskId: UUID
    let maxCount: Int
    let onAdd: () -> Void
    let onDelete: (NSManagedObjectID) -> Void
    let onTap: (Int) -> Void

    @State private var isEditing = false

    /// 自适应列：手机上仍是 3 列；宽屏（Mac / iPad 右栏）缩略图封顶 104pt，不再被拉成 200pt 的大方块
    private let columns = [
        GridItem(.adaptive(minimum: 88, maximum: 104), spacing: 8, alignment: .leading)
    ]

    var body: some View {
        VStack(spacing: 8) {
            if isEditing {
                editModeBar
            }

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(attachments, id: \.id) { attachment in
                    thumbnailCell(attachment)
                }

                if attachments.count < maxCount {
                    addButton
                }
            }
        }
    }

    // MARK: - 编辑模式顶栏

    private var editModeBar: some View {
        HStack {
            Text("点击附件以删除")
                .font(.holoCaption)
                .foregroundColor(.holoTextSecondary)
            Spacer()
            Button("完成") {
                withAnimation(HoloAnimation.standard) {
                    isEditing = false
                }
            }
            .font(.holoCaption)
            .foregroundColor(.holoPrimary)
        }
    }

    // MARK: - 缩略图卡片

    @ViewBuilder
    private func thumbnailCell(_ attachment: TaskAttachmentGridItem) -> some View {
        let index = attachments.firstIndex(where: { $0.id == attachment.id }) ?? 0

        AttachmentThumbnailView(fileName: attachment.thumbnailFileName, taskId: taskId, thumbnailData: attachment.thumbnailData)
            .overlay(alignment: .topTrailing) {
                if isEditing {
                    deleteButton(attachment)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isEditing {
                    onDelete(attachment.objectID)
                } else {
                    onTap(index)
                }
            }
            .onLongPressGesture {
                withAnimation(HoloAnimation.standard) {
                    isEditing = true
                }
            }
            #if os(macOS)
            // 桌面没有「长按进入删除模式」的习惯：右键直接删
            .contextMenu {
                Button(role: .destructive) {
                    onDelete(attachment.objectID)
                } label: {
                    Label(String(localized: "删除"), systemImage: "trash")
                }
            }
            #endif
    }

    // MARK: - 删除按钮

    private func deleteButton(_ attachment: TaskAttachmentGridItem) -> some View {
        Button {
            onDelete(attachment.objectID)
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 20))
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.3), radius: 2, x: 0, y: 1)
        }
        .padding(4)
    }

    // MARK: - 添加按钮

    private var addButton: some View {
        Button(action: onAdd) {
            RoundedRectangle(cornerRadius: HoloRadius.sm)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .foregroundColor(.holoTextPlaceholder)
                .aspectRatio(1, contentMode: .fit)
                .overlay(
                    Image(systemName: "plus")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.holoTextPlaceholder)
                )
        }
        .buttonStyle(PlainButtonStyle())
    }
}
