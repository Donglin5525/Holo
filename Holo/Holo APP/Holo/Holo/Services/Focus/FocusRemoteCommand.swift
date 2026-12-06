//
//  FocusRemoteCommand.swift
//  Holo
//
//  锁屏 / 灵动岛上「暂停·继续」「放下」按钮的指令通道。
//  本文件同时编译进主 App 与小组件扩展：意图类型两边都要有，
//  但 perform() 只会在主 App 进程里执行（LiveActivityIntent 语义），所以只经由总线转交，
//  不引用任何仅主 App 才有的类型。
//

import Foundation
#if os(iOS)
import AppIntents
#endif

nonisolated enum FocusRemoteCommand: String, Sendable {
    case togglePause
    case giveUp
}

/// 主 App 启动时由 FocusEngine 安装处理函数
@MainActor
enum FocusRemoteCommandBus {
    static var handler: ((FocusRemoteCommand) -> Void)?

    static func send(_ command: FocusRemoteCommand) {
        handler?(command)
    }
}

#if os(iOS)
/// 暂停 / 继续（锁屏卡片与灵动岛展开态）
struct FocusTogglePauseIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "暂停或继续专注"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { FocusRemoteCommandBus.send(.togglePause) }
        return .result()
    }
}

/// 放下 / 跳过休息
struct FocusGiveUpIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "放下这一次专注"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        await MainActor.run { FocusRemoteCommandBus.send(.giveUp) }
        return .result()
    }
}
#endif
