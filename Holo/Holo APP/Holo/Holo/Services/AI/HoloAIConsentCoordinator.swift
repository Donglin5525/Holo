//
//  HoloAIConsentCoordinator.swift
//  Holo
//
//  统一即时 AI 数据处理授权协调器（新手引导 V6 · P1）：
//  引导不再预问 AI 授权，改为用户第一次真正发起 AI 功能时再询问；
//  同意后自动续跑当前操作，不打断流程。
//

import Combine
import Foundation

@MainActor
final class HoloAIConsentCoordinator: ObservableObject {

    static let shared = HoloAIConsentCoordinator()

    struct Request: Identifiable, Equatable {
        let id = UUID()
    }

    @Published var activeRequest: Request?

    private var continuations: [CheckedContinuation<Bool, Never>] = []
    private var grantedCallbacks: [() -> Void] = []

    private init() {}

    /// 确保用户已授予 AI 数据处理授权；未授权时弹出统一即时授权弹层并挂起等待决定。
    func ensureConsent() async -> Bool {
        if HoloAIDataProcessingConsent.shared.isGranted {
            return true
        }
        return await withCheckedContinuation { continuation in
            continuations.append(continuation)
            if activeRequest == nil {
                activeRequest = Request()
            }
        }
    }

    /// 同步入口拉起即时授权弹层（如聊天未授权引导按钮、截图捕捉开启入口）。
    func present(onGranted: (() -> Void)? = nil) {
        if HoloAIDataProcessingConsent.shared.isGranted {
            onGranted?()
            return
        }
        if let onGranted {
            grantedCallbacks.append(onGranted)
        }
        if activeRequest == nil {
            activeRequest = Request()
        }
    }

    /// 用户点击「同意并继续」：写入授权、关闭弹层并续跑所有等待中的操作。
    func accept() {
        HoloAIDataProcessingConsent.shared.grant()
        activeRequest = nil
        resolveAll(granted: true)
    }

    /// 用户点击「暂不开启」。
    func decline() {
        activeRequest = nil
        resolveAll(granted: false)
    }

    /// 弹层被系统收起（如下滑关闭）时的兜底恢复，防止 await 永久挂起。
    func handleDismiss() {
        let granted = HoloAIDataProcessingConsent.shared.isGranted
        resolveAll(granted: granted)
    }

    private func resolveAll(granted: Bool) {
        let pendingContinuations = continuations
        let pendingCallbacks = grantedCallbacks
        continuations.removeAll()
        grantedCallbacks.removeAll()

        for continuation in pendingContinuations {
            continuation.resume(returning: granted)
        }
        if granted {
            for callback in pendingCallbacks {
                callback()
            }
        }
    }
}
