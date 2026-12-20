//
//  FinanceTagNameInputSheet.swift
//  Holo
//
//  单行命名输入弹层：「标签与对象」页的「新建分组」「新建标签」「重命名分组」共用。
//  原先是系统 .alert + TextField——macOS 的 alert 不渲染输入框，Mac 上这三个框是空的；
//  换成 App 自己的弹层（HoloSheetScaffold 外壳）后全平台一致。
//

import SwiftUI

struct FinanceTagNameInputSheet: View {
    let title: String
    /// 输入框占位符
    let placeholder: String
    /// 底部主按钮文字
    let confirmTitle: String
    /// 打开时输入框里的文字（改名带原名；新建为空）
    var initialText: String
    /// 点底部主按钮或在键盘上按回车时触发，参数已去掉首尾空白
    let onConfirm: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var isInputFocused: Bool

    /// 键盘收起时卡片的高度（标题 + 一行输入 + 贴底主按钮）
    private static let cardHeight: CGFloat = 220

    init(
        title: String,
        placeholder: String,
        confirmTitle: String,
        initialText: String = "",
        onConfirm: @escaping (String) -> Void
    ) {
        self.title = title
        self.placeholder = placeholder
        self.confirmTitle = confirmTitle
        self.initialText = initialText
        self.onConfirm = onConfirm
        _text = State(initialValue: initialText)
    }

    /// 去掉首尾空白后的输入；只有空白视同没填
    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        HoloSheetScaffold(
            title: title,
            onClose: { dismiss() },
            primaryTitle: confirmTitle,
            primaryAction: submit,
            primaryDisabled: trimmedText.isEmpty,
            footerShowsDivider: false
        ) {
            TextField(placeholder, text: $text)
                .font(.system(size: 16))
                .foregroundStyle(Color.holoToolText)
                .focused($isInputFocused)
                .submitLabel(.done)
                .onSubmit { submit() }
                .padding(.vertical, 7)
                .overlay(alignment: .bottom) { HoloHairlineDivider() }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 18)
                .accessibilityIdentifier("finance.tagInput.field")
        }
        // 平时是一张小卡片；键盘弹出时系统会切到 `.large` 抬到键盘上方（与「新建任务」弹层同一行为，
        // 定高弹层在 iOS 17 上不做键盘避让，会被键盘整层盖住）
        .presentationDetents([.height(Self.cardHeight), .large])
        .onAppear { isInputFocused = true }
    }

    /// 回车与底部主按钮等价：空的或只有空白时不提交
    private func submit() {
        guard !trimmedText.isEmpty else { return }
        onConfirm(trimmedText)
        dismiss()
    }
}
