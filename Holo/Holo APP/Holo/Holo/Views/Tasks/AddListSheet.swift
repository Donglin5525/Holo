//
//  AddListSheet.swift
//  Holo
//
//  添加清单表单
//  统一全局风格：圆角卡片、自定义样式
//

import SwiftUI
import OSLog

struct AddListSheet: View {
    @ObservedObject var repository: TodoRepository
    let folder: TodoFolder?
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var color: String = HoloEntityPalette.inkBlue.lightHex
    @State private var showDismissAlert: Bool = false

    private static let logger = Logger(subsystem: "com.holo.app", category: "AddListSheet")

    // 预设颜色（全 App 统一精选 12 色纸本双模调色盘）
    private let colors = HoloEntityPalette.presetHexes

    var body: some View {
        NavigationStack {
            ZStack {
                Color.holoBackground.ignoresSafeArea()

                VStack(spacing: HoloSpacing.lg) {
                    // 清单名称
                    VStack(alignment: .leading, spacing: 6) {
                        Text("清单名称")
                            .font(.holoLabel)
                            .foregroundColor(.holoTextSecondary)

                        TextField("输入清单名称", text: $name)
                            .font(.holoBody)
                            .foregroundColor(.holoTextPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.holoCardBackground)
                            .cornerRadius(HoloRadius.sm)
                    }

                    // 所属文件夹
                    if let folder = folder {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("所属文件夹")
                                .font(.holoLabel)
                                .foregroundColor(.holoTextSecondary)

                            HStack(spacing: HoloSpacing.sm) {
                                Image(systemName: "folder")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundColor(.holoTextSecondary)

                                Text(folder.name)
                                    .font(.holoBody)
                                    .foregroundColor(.holoTextPrimary)

                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.holoCardBackground)
                            .cornerRadius(HoloRadius.sm)
                        }
                    }

                    // 颜色选择
                    VStack(alignment: .leading, spacing: 6) {
                        Text("清单颜色")
                            .font(.holoLabel)
                            .foregroundColor(.holoTextSecondary)

                        HoloColorPaletteGrid(selectedHex: color, dotSize: 34) { hex in
                            color = hex
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.top, HoloSpacing.md)
            }
            .navigationTitle("新建清单")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（✕ 走 requestDismiss，未保存确认照常生效）
            .holoMacSheetHeader(String(localized: "新建清单"), onClose: { requestDismiss() }) {
                HoloMacSheetPrimaryButton(
                    title: String(localized: "创建"),
                    isEnabled: !name.trimmingCharacters(in: .whitespaces).isEmpty
                ) {
                    createList()
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.navLeading) {
                    Button("取消") {
                        requestDismiss()
                    }
                    .foregroundColor(.holoTextSecondary)
                }

                ToolbarItem(placement: HoloToolbarPlacement.navTrailing) {
                    Button("创建") {
                        createList()
                    }
                    .foregroundColor(name.trimmingCharacters(in: .whitespaces).isEmpty ? .holoTextSecondary : .holoPrimary)
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            #endif
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .sheetDismissGuard { requestDismiss() }
        .unsavedChangesAlert(isPresented: $showDismissAlert) {
            dismiss()
        }
        // 带所属文件夹区块时内容略超 320pt 且含裸 Spacer，补全屏档兜底
        .presentationDetents([.height(320), .large])
        .presentationDragIndicator(.visible)
    }

    private var hasUnsavedChanges: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func requestDismiss() {
        if hasUnsavedChanges {
            showDismissAlert = true
        } else {
            dismiss()
        }
    }

    private func createList() {
        do {
            _ = try repository.createList(
                name: name.trimmingCharacters(in: .whitespaces),
                folder: folder,
                color: color
            )
            dismiss()
        } catch {
            Self.logger.error("创建清单失败: \(error.localizedDescription)")
        }
    }
}

#Preview {
    AddListSheet(repository: TodoRepository.shared, folder: nil)
}
