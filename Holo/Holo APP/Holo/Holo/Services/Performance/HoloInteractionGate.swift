//
//  HoloInteractionGate.swift
//  Holo
//
//  主线程治理（2026-12-06）：交互闸门——「衍生工作」只在用户手停下来之后做。
//
//  背景：真机录制显示，记一笔习惯 / 切页 / 回前台时，小组件快照、记忆库迁移、
//  通知重排、目标里程碑等与当前操作无关的本地计算，按「固定延时」（sleep 2s）
//  落在主线程上，恰好撞进用户还在看动画、还在滑动的时刻，造成连续 60~500ms 占用。
//  固定延时无法知道用户在干什么；这里改成「看用户在不在操作」：
//  有手指按着、或刚抬手不久，就继续等；用户静下来才放行；等得太久（兜底）也放行。
//
//  只回答「现在是不是适合做后台活」，不改变任何业务语义；衍生工作自己仍须分片
//  （片间 await Task.yield()），否则放行后的一整块同步计算照样会卡住下一次触摸。
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 「是否安静」的纯判定（与 UIKit 解耦，可单测）。
nonisolated enum HoloIdlePolicy {
    /// 抬手后需要再安静多久才算空闲（覆盖惯性滚动尾巴与连续点按间隙）
    static let defaultQuietInterval: TimeInterval = 0.6
    /// 最长等待：持续操作时衍生工作也不能无限推迟（退后台前另有立即落盘通道）
    static let defaultMaxWait: TimeInterval = 8

    static func isIdle(
        now: Date,
        lastActivityAt: Date,
        isTouching: Bool,
        quietInterval: TimeInterval = defaultQuietInterval
    ) -> Bool {
        guard !isTouching else { return false }
        return now.timeIntervalSince(lastActivityAt) >= quietInterval
    }
}

@MainActor
final class HoloInteractionGate {

    static let shared = HoloInteractionGate()

    private(set) var isTouching = false
    private(set) var lastActivityAt = Date.distantPast
    private var touchCount = 0

    private init() {}

    /// 记一次交互活动（触摸、键盘出现等）
    func noteActivity() {
        lastActivityAt = Date()
    }

    fileprivate func touchesBegan(count: Int) {
        touchCount += count
        isTouching = true
        noteActivity()
    }

    fileprivate func touchesMoved() {
        noteActivity()
    }

    fileprivate func touchesEnded(count: Int) {
        touchCount = max(touchCount - count, 0)
        isTouching = touchCount > 0
        noteActivity()
    }

    /// 当前是否安静
    func isIdleNow(quietInterval: TimeInterval = HoloIdlePolicy.defaultQuietInterval) -> Bool {
        HoloIdlePolicy.isIdle(
            now: Date(), lastActivityAt: lastActivityAt,
            isTouching: isTouching, quietInterval: quietInterval
        )
    }

    /// 等到用户静下来再返回；超过 `maxWait` 兜底放行。被取消时立即返回。
    /// 100ms 轮询一次，只读两个字段，成本可忽略。
    func waitUntilIdle(
        quietInterval: TimeInterval = HoloIdlePolicy.defaultQuietInterval,
        maxWait: TimeInterval = HoloIdlePolicy.defaultMaxWait
    ) async {
        let deadline = Date().addingTimeInterval(maxWait)
        while !isIdleNow(quietInterval: quietInterval), Date() < deadline {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: - 触摸探针安装

    #if canImport(UIKit)
    private var installedWindows = NSHashTable<UIWindow>.weakObjects()

    /// 在窗口上挂一个「只看不管」的被动手势识别器（不取消、不延迟、不参与任何手势仲裁）。
    /// 幂等；场景/窗口变化后可重复调用。
    func installProbeIfNeeded() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where !installedWindows.contains(window) {
                installedWindows.add(window)
                window.addGestureRecognizer(HoloTouchProbeRecognizer())
            }
        }
    }
    #else
    func installProbeIfNeeded() {}
    #endif
}

#if canImport(UIKit)
/// 被动触摸探针：状态永远停在 .possible，不会触发动作，也不会让别的识别器等它失败。
private final class HoloTouchProbeRecognizer: UIGestureRecognizer {

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        MainActor.assumeIsolated { HoloInteractionGate.shared.touchesBegan(count: touches.count) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        MainActor.assumeIsolated { HoloInteractionGate.shared.touchesMoved() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        MainActor.assumeIsolated { HoloInteractionGate.shared.touchesEnded(count: touches.count) }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        MainActor.assumeIsolated { HoloInteractionGate.shared.touchesEnded(count: touches.count) }
        state = .failed
    }
}
#endif
