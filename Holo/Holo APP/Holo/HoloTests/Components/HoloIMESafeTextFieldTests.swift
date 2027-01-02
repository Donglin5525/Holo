//
//  HoloIMESafeTextFieldTests.swift
//  HoloTests
//
//  真 UIKit 组字态（markedTextRange）回归测试：
//  验证微信输入法等中文拼音输入法在敲下首字第一个字母（如「为什么」的 `w`）时：
//  1. 组字期不把未确认拼音写给 SwiftUI 绑定（不触发外层历史名称栏消失/重排）；
//  2. 外部重绘期间不破坏正在进行的 markedTextRange；
//  3. 选词上屏后即时同步最终中文；
//  4. 关闭自动首字母大写与自动纠错；
//  5. 组字期回车不抢提交，结束后正常提交。
//

import XCTest
import SwiftUI
@testable import Holo

#if canImport(UIKit)
import UIKit

@MainActor
final class HoloIMESafeTextFieldTests: XCTestCase {

    private var window: UIWindow!

    override func setUp() {
        super.setUp()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        super.tearDown()
    }

    private func makeFieldAndCoordinator(
        text: Binding<String>,
        isFocused: Binding<Bool>? = nil,
        onSubmit: (() -> Void)? = nil
    ) -> (UITextField, HoloIOSIMESafeTextField.IMEFieldBridge, HoloIOSIMESafeTextField) {
        let representable = HoloIOSIMESafeTextField(
            placeholder: "名称",
            text: text,
            isFocused: isFocused,
            fontSize: 16,
            fontWeight: .regular,
            textColor: .holoToolText,
            placeholderColor: .holoTextPlaceholder,
            isDisabled: false,
            returnKeyType: .done,
            onBeginEditing: nil,
            onSubmit: onSubmit
        )
        let coordinator = representable.makeCoordinator()
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 300, height: 40))
        field.delegate = coordinator
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.addTarget(
            coordinator,
            action: #selector(HoloIOSIMESafeTextField.IMEFieldBridge.editingChanged(_:)),
            for: .editingChanged
        )
        window.rootViewController?.view.addSubview(field)
        return (field, coordinator, representable)
    }

    func testMarkedTextFirstLetterDoesNotLeakToBindingAndCommitsCleanly() {
        var boundText = ""
        let binding = Binding<String>(get: { boundText }, set: { boundText = $0 })
        let (field, coordinator, _) = makeFieldAndCoordinator(text: binding)

        XCTAssertTrue(field.becomeFirstResponder())
        XCTAssertEqual(field.autocapitalizationType, .none)
        XCTAssertEqual(field.autocorrectionType, .no)
        XCTAssertEqual(field.spellCheckingType, .no)

        // 1. 敲下第一个拼音字母 `w`（模拟微信输入法首字进入 markedText 组字期）
        field.setMarkedText("w", selectedRange: NSRange(location: 1, length: 0))
        coordinator.editingChanged(field)

        XCTAssertNotNil(field.markedTextRange, "首字母输入后应处于组字态")
        XCTAssertEqual(boundText, "", "组字期绝不能把未确认的 `w` 同步给外层绑定")

        // 2. 继续敲完 `weishenme`
        field.setMarkedText("weishenme", selectedRange: NSRange(location: 9, length: 0))
        coordinator.editingChanged(field)

        XCTAssertNotNil(field.markedTextRange)
        XCTAssertEqual(boundText, "", "整个拼音组字期间外层绑定应保持静默")

        // 3. 选词上屏「为什么」
        field.insertText("为什么")
        coordinator.editingChanged(field)

        XCTAssertNil(field.markedTextRange, "选词上屏后应退出组字态")
        XCTAssertEqual(boundText, "为什么", "选词上屏后应立刻同步最终中文")
    }

    func testReturnKeyDoesNotSubmitDuringMarkedTextComposition() {
        var boundText = ""
        var submitCount = 0
        let binding = Binding<String>(get: { boundText }, set: { boundText = $0 })
        let (field, coordinator, _) = makeFieldAndCoordinator(
            text: binding,
            onSubmit: { submitCount += 1 }
        )

        XCTAssertTrue(field.becomeFirstResponder())

        // 组字期按回车：放行给输入法，不触发业务提交
        field.setMarkedText("kfc", selectedRange: NSRange(location: 3, length: 0))
        _ = coordinator.textFieldShouldReturn(field)
        XCTAssertEqual(submitCount, 0, "组字期按回车不能抢触发 onSubmit")

        // 退出组字态后按回车：正常触发提交并同步文本
        field.unmarkText()
        _ = coordinator.textFieldShouldReturn(field)
        XCTAssertEqual(submitCount, 1)
        XCTAssertEqual(boundText, "kfc")
    }

    func testExternalUpdateDuringMarkedTextDoesNotClobberComposition() {
        var boundText = ""
        let binding = Binding<String>(get: { boundText }, set: { boundText = $0 })
        let (field, coordinator, representable) = makeFieldAndCoordinator(text: binding)

        XCTAssertTrue(field.becomeFirstResponder())
        field.setMarkedText("w", selectedRange: NSRange(location: 1, length: 0))
        coordinator.editingChanged(field)

        // 模拟 SwiftUI 外层在组字期间触发重绘并调用 updateUIView（此时 boundText 仍为 ""）
        representable.applyExternalUpdates(to: field)

        XCTAssertNotNil(field.markedTextRange, "外部重绘绝不能打断正在进行的 markedTextRange")
        XCTAssertEqual(field.text, "w", "外部重绘绝不能把正在拼写的拼音清回空串")

        // 选词上屏后，外部清空（如点击清空按钮）应正常生效
        field.insertText("为什么")
        coordinator.editingChanged(field)
        XCTAssertEqual(boundText, "为什么")

        boundText = ""
        representable.applyExternalUpdates(to: field)
        XCTAssertEqual(field.text, "")
    }

    func testEndEditingSyncsCommittedTextAndFocusState() {
        var boundText = ""
        var focused = false
        let textBinding = Binding<String>(get: { boundText }, set: { boundText = $0 })
        let focusBinding = Binding<Bool>(get: { focused }, set: { focused = $0 })
        let (field, coordinator, _) = makeFieldAndCoordinator(text: textBinding, isFocused: focusBinding)

        coordinator.textFieldDidBeginEditing(field)
        XCTAssertTrue(focused)

        field.text = "瑞幸咖啡"
        coordinator.textFieldDidEndEditing(field)
        XCTAssertFalse(focused)
        XCTAssertEqual(boundText, "瑞幸咖啡")
    }
}
#endif
