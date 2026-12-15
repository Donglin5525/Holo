//
//  HoloProfileEditorView.swift
//  Holo
//
//  个人档案编辑器
//  Markdown 文本编辑器 + 大小指示器 + 保存/恢复模板
//

import SwiftUI

struct HoloProfileEditorView: View {

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var profileService = HoloProfileService.shared
    /// true = 在外层导航栈内被推入（弹层里「进入页面」）：左上是返回而非关闭 X。
    /// 本页从不自带 NavigationStack——弹层场景由调用方包栈。
    var isPushed = false
    var showsBackButton = true
    @State private var editedContent: String = ""
    @State private var showResetConfirmation = false
    @State private var errorMessage: String?
    /// 关闭确认（sheet 无系统返回键，左上关闭钮/下拉拦截共用此弹窗）
    @State private var showCloseConfirmation = false

    private var hasUnsavedChanges: Bool {
        editedContent != profileService.profileContent
    }

    private var currentSizeKB: Double {
        Double(editedContent.utf8.count) / 1024.0
    }

    private var sizeLimitKB: Double {
        Double(HoloProfileService.maxFileSize) / 1024.0
    }

    var body: some View {
        VStack(spacing: 0) {
            if isPushed {
                HoloPageHeader(
                    title: String(localized: "个人档案"),
                    style: .compact,
                    onBack: showsBackButton ? { requestClose() } : nil,
                    topInset: 8
                ) {
                    Menu {
                        Button(role: .destructive) {
                            showResetConfirmation = true
                        } label: {
                            Label("恢复默认模板", systemImage: "arrow.counterclockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.holoToolText)
                            .frame(width: HoloPageHeaderMetrics.backDiameter, height: HoloPageHeaderMetrics.backDiameter)
                            .background(Color.holoToolSurface, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("更多操作")
                }
            }

            // 编辑区（纸底无灰卡 + 0.5pt 发丝细框）
            ZStack(alignment: .topLeading) {
                if editedContent.isEmpty {
                    Text("在这里描述你自己...\n\n包括你的角色、生活习惯、沟通偏好等，\nAI 在对话中会参考这些信息。")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.holoInkSoft)
                        .lineSpacing(5)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                }

                TextEditor(text: $editedContent)
                    .font(.system(size: 15, design: .monospaced))
                    .foregroundStyle(Color.holoInkDeep)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            .background(Color.holoPaperWarm.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.holoRule, lineWidth: HoloPaperMetrics.hairline)
            )
            .padding(.horizontal, HoloSpacing.page)
            .padding(.top, isPushed ? 14 : 8)

            // 底部工具栏
            HStack {
                // 字数指示器
                Text(currentSizeKB > sizeLimitKB
                    ? String(localized: "已写 \(editedContent.count) 字（超出上限，请适当精简）")
                    : String(localized: "已写 \(editedContent.count) 字"))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(currentSizeKB > sizeLimitKB ? Color.holoToolError : Color.holoInkSoft)

                Spacer()

                // 保存按钮（暖墨纸感）
                Button("保存") {
                    saveProfile()
                }
                .buttonStyle(.holoPaperInkSmall)
                .disabled(!hasUnsavedChanges)
            }
            .padding(.horizontal, HoloSpacing.page)
            .padding(.vertical, HoloSpacing.md)
        }
        .background(Color.holoToolBackground.ignoresSafeArea())
        .navigationTitle("个人档案")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isPushed ? .hidden : .visible, for: .navigationBar)
        #endif
        #if os(macOS)
        // Mac 推入态：已有带返回的纸本页头，隐藏推入时长出的系统窗口工具栏与系统返回；
        // 弹层态：纸本弹层头（✕ 走未保存确认，右侧「⋯」恢复默认模板），同样隐藏系统工具栏
        .toolbar(.hidden, for: .windowToolbar)
        .navigationBarBackButtonHidden(isPushed)
        .profileEditorMacSheetHeader(isSheetRoot: !isPushed, onClose: requestClose) {
            Menu {
                Button(role: .destructive) {
                    showResetConfirmation = true
                } label: {
                    Label("恢复默认模板", systemImage: "arrow.counterclockwise")
                }
            } label: {
                HoloMacHeaderMenuGlyph()
            }
            .holoMacHeaderMenuStyle(help: String(localized: "更多操作"))
            .accessibilityLabel("更多操作")
        }
        #else
        .toolbar { editorToolbar }
        #endif
        .swipeBackToDismiss(isEnabled: isPushed && showsBackButton, ignoreNavigationStack: true) { requestClose() }
        // 有改动时关闭需确认（保存并关闭 / 放弃修改 / 取消）。
        // 用 .alert 而非 confirmationDialog：聚焦 TextEditor 时弹 actionSheet 有失焦竞态。
        .alert("未保存的修改", isPresented: $showCloseConfirmation) {
            Button(String(localized: "保存并关闭")) {
                saveProfile()
            }
            Button(String(localized: "放弃修改"), role: .destructive) {
                dismiss()
            }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: {
            Text(String(localized: "个人档案的修改尚未保存，要保存后关闭吗？"))
        }
        .alert("恢复默认模板", isPresented: $showResetConfirmation) {
            Button("取消", role: .cancel) {}
            Button("恢复", role: .destructive) {
                resetToTemplate()
            }
        } message: {
            Text("将清空当前内容并恢复为默认模板，此操作不可撤销。")
        }
        .alert("保存失败", isPresented: .constant(errorMessage != nil), actions: {
            Button("确定") { errorMessage = nil }
        }, message: {
            Text(errorMessage ?? "")
        })
        // 仅弹层态拦截下拉关闭；推入态不挂 sheetDismissGuard 避免入场帧遍历 VC 树
        .interactiveDismissDisabled(hasUnsavedChanges)
        .modifier(ConditionalSheetDismissGuard(enabled: !isPushed, onAttempt: requestClose))
        .onAppear {
            if editedContent.isEmpty {
                editedContent = profileService.profileContent
            }
        }
        .task {
            let loaded = profileService.loadProfile()
            if !hasUnsavedChanges {
                editedContent = loaded
            }
        }
    }

    // MARK: - Actions

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        if !isPushed {
            ToolbarItem(placement: HoloToolbarPlacement.topBarLeading) {
                Button {
                    requestClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                }
                .accessibilityIdentifier("page.close")
            }

            ToolbarItem(placement: HoloToolbarPlacement.navTrailing) {
                Menu {
                    Button(role: .destructive) {
                        showResetConfirmation = true
                    } label: {
                        Label("恢复默认模板", systemImage: "arrow.counterclockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundColor(.holoTextSecondary)
                }
            }
        }
    }

    /// 关闭入口（左上关闭钮 / 下拉拦截共用）：有未保存改动先确认，无改动直接关
    private func requestClose() {
        if hasUnsavedChanges {
            showCloseConfirmation = true
        } else {
            dismiss()
        }
    }

    private func saveProfile() {
        do {
            try profileService.saveProfile(editedContent)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resetToTemplate() {
        editedContent = HoloProfileService.defaultTemplate
    }
}

// MARK: - Preview

#if os(macOS)
fileprivate extension View {
    /// 个人档案编辑器在 Mac 上作为弹层根页时套纸本弹层头；推入态已有自绘页头，原样返回
    @ViewBuilder
    func profileEditorMacSheetHeader<Trailing: View>(
        isSheetRoot: Bool,
        onClose: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) -> some View {
        if isSheetRoot {
            holoMacSheetHeader(String(localized: "个人档案"), onClose: onClose, trailing: trailing)
        } else {
            self
        }
    }
}
#endif

#Preview {
    NavigationStack {
        HoloProfileEditorView()
    }
}
