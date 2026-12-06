//
//  HoloKeyboardMode.swift
//  Holo
//
//  全局键盘模式（iPad 纸本工作台 v3 · docs/_common/plans/2026-12-03-Holo-iPadOS完整适配方案.md §4）
//  检测「外接物理键盘是否在位」并以环境值 `holoHasHardwareKeyboard` 注入视图树。
//  只负责检测与随连接 / 断开更新；接上键盘后界面怎么分流（记一笔不弹数字键盘等）
//  由读取该环境的各视图自行决定。
//

import SwiftUI
import GameController

/// 外接硬件键盘在位状态。由 App 根部持有并以 `@State` 保活（见 HoloApp），
/// 视图内一律读环境值 `holoHasHardwareKeyboard`，不要直接引用本对象。
@Observable
final class HoloKeyboardMode {

    /// 当前是否有外接物理键盘（妙控键盘 / 蓝牙键盘 / Mac 键盘）
    private(set) var hasHardwareKeyboard: Bool = GCKeyboard.coalesced != nil

    private var observers: [NSObjectProtocol] = []

    init() {
        // 指定主队列：状态只在主线程改，环境值变化才能安全驱动界面刷新
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
                self?.hasHardwareKeyboard = true
            },
            center.addObserver(forName: .GCKeyboardDidDisconnect, object: nil, queue: .main) { [weak self] _ in
                // 断开一块键盘时另一块可能还在：以系统当前的合并键盘为准
                self?.hasHardwareKeyboard = GCKeyboard.coalesced != nil
            }
        ]
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}

// MARK: - 环境值

private struct HoloHasHardwareKeyboardKey: EnvironmentKey {
    static let defaultValue: Bool = {
        #if os(macOS)
        // Mac 原生版没有 HoloApp 根部注入点；桌面恒有硬件键盘
        return true
        #else
        return false
        #endif
    }()
}

extension EnvironmentValues {
    /// 是否接入了外接物理键盘。
    /// iOS：由 HoloApp 根部随 `HoloKeyboardMode` 注入，键盘连接 / 断开自动更新；
    /// 未注入（Preview / 单测）= false，即触控模式。
    var holoHasHardwareKeyboard: Bool {
        get { self[HoloHasHardwareKeyboardKey.self] }
        set { self[HoloHasHardwareKeyboardKey.self] = newValue }
    }
}
