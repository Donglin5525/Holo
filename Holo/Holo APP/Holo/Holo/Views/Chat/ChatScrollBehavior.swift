//
//  ChatScrollBehavior.swift
//  Holo
//
//  对话列表的纯逻辑滚动策略。
//  与 UIKit/SwiftUI 解耦，保证分页触发和消息变更判断可以独立回归。
//

import Foundation

/// 只发布会影响界面决策的滚动状态，避免手指每移动一个像素都触发 SwiftUI 重绘。
nonisolated struct ChatScrollViewportState: Equatable, Sendable {
    let isNearTop: Bool
    let isNearBottom: Bool
    let showsJumpToLatest: Bool
    let isUserInteracting: Bool
    /// 每次手指开始一轮新的拖动时递增，用于限制“一次手势最多读取一页”。
    let interactionSequence: Int

    static let initial = ChatScrollViewportState(
        isNearTop: false,
        isNearBottom: true,
        showsJumpToLatest: false,
        isUserInteracting: false,
        interactionSequence: 0
    )
}

nonisolated struct ChatMessageListSignature: Equatable, Sendable {
    let count: Int
    let firstID: UUID?
    let lastID: UUID?

    init(count: Int, firstID: UUID?, lastID: UUID?) {
        self.count = count
        self.firstID = firstID
        self.lastID = lastID
    }

    init(ids: [UUID]) {
        self.init(count: ids.count, firstID: ids.first, lastID: ids.last)
    }
}

/// 首次进入对话时的呈现时序。
///
/// 页面转场期间，历史消息可能刚好完成异步读取，复杂卡片也会分多帧确定高度。
/// 先在不可见状态完成布局和回底，再等页面转场结束后统一展示，避免卡片像从底部二次滑入。
nonisolated enum ChatInitialPresentationPolicy {
    /// 给首轮布局留出少量稳定窗口（已配合首帧排版预热与进程缓存，无需硬等 120ms）。
    static let layoutSettlingNanoseconds: UInt64 = 30_000_000
    /// 页面转场结束后再留少量余量，避免最后一帧仍与内容呈现重叠。
    static let transitionSafetyMargin: TimeInterval = 0.08

    static func remainingTransitionDelay(
        startedAt: Date,
        now: Date,
        screenTransitionDuration: TimeInterval
    ) -> TimeInterval {
        let requiredInterval = max(0, screenTransitionDuration) + transitionSafetyMargin
        return max(0, requiredInterval - now.timeIntervalSince(startedAt))
    }
}

/// 收起洞察卡、删除消息等内容大幅收缩后的偏移稳定校验策略。
///
/// 为什么不能只靠 contentSize KVO 一次性钳制：setOffset 的重入保护会把布局
/// 过程中同步到来的 contentSize 变化直接丢弃；defaultScrollAnchor(.bottom)
/// 的框架级再定位移动偏移时不再产生 contentSize 事件。两条路都会让最后一次
/// 收缩无人处理，偏移停在使用旧几何算出的合法位置上——落在最终内容之外，
/// 表现为整屏空白。只有逐帧校验「偏移在内容合法范围内」这个最终不变量，
/// 才能在布局彻底稳定前兜住所有时序。
nonisolated struct ChatOffsetSettlingPolicy: Equatable {
    /// 连续无越界帧数达到该值即认为布局已稳定（60Hz 下约 0.2 秒）。
    let stableFrameLimit: Int
    /// 校验窗口硬上限，防止病态的高度震荡让逐帧循环常驻。
    let totalFrameLimit: Int

    private(set) var stableFrameCount = 0
    private(set) var elapsedFrameCount = 0
    private(set) var isFinished = false

    init(stableFrameLimit: Int = 12, totalFrameLimit: Int = 90) {
        self.stableFrameLimit = stableFrameLimit
        self.totalFrameLimit = totalFrameLimit
    }

    /// 每帧推进一次。needClamp=本帧偏移越界并已修正；isUserInteracting=用户正在触摸或惯性滚动。
    mutating func advance(needClamp: Bool, isUserInteracting: Bool) {
        guard !isFinished else { return }
        elapsedFrameCount += 1
        if elapsedFrameCount >= totalFrameLimit {
            isFinished = true
            return
        }
        if isUserInteracting {
            // 用户接管滚动，松手后 UIScrollView 自会回弹到合法范围。
            stableFrameCount = 0
            return
        }
        // LazyVStack 分多帧收缩：稳定几帧后再次越界必须重新计数，窗口保持打开。
        stableFrameCount = needClamp ? 0 : stableFrameCount + 1
        if stableFrameCount >= stableFrameLimit {
            isFinished = true
        }
    }
}

/// 用首尾 ID 判断列表变化来自哪里，防止 prepend 历史消息被误判为“收到新消息”。
nonisolated enum ChatMessageListMutation: Equatable, Sendable {
    case unchanged
    case initial(count: Int)
    case prepended(count: Int)
    case appended(count: Int)
    case replaced

    static func classify(previous: [UUID], current: [UUID]) -> Self {
        classify(
            previous: ChatMessageListSignature(ids: previous),
            current: ChatMessageListSignature(ids: current)
        )
    }

    static func classify(
        previous: ChatMessageListSignature,
        current: ChatMessageListSignature
    ) -> Self {
        guard previous != current else { return .unchanged }
        guard previous.count > 0 else { return .initial(count: current.count) }
        guard current.count > previous.count else { return .replaced }

        let insertedCount = current.count - previous.count
        if current.lastID == previous.lastID,
           current.firstID != previous.firstID {
            return .prepended(count: insertedCount)
        }
        if current.firstID == previous.firstID,
           current.lastID != previous.lastID {
            return .appended(count: insertedCount)
        }
        return .replaced
    }
}

/// 顶部预取门闩：一次真实拖动手势最多触发一页，抬手后再次上滑才允许读取下一页。
/// 这样既支持连续自然上滑，也不会在一次快速甩动的惯性阶段级联加载很多页。
nonisolated struct ChatHistoryLoadGate: Equatable, Sendable {
    private(set) var lastTriggeredInteractionSequence: Int?

    mutating func shouldLoad(
        viewport: ChatScrollViewportState,
        canLoad: Bool,
        isLoading: Bool
    ) -> Bool {
        guard viewport.isNearTop,
              viewport.isUserInteracting,
              viewport.interactionSequence > 0,
              lastTriggeredInteractionSequence != viewport.interactionSequence,
              canLoad,
              !isLoading else {
            return false
        }

        lastTriggeredInteractionSequence = viewport.interactionSequence
        return true
    }
}

/// UIScrollView 几何计算的纯函数，集中定义短内容、底部 inset 和 prepend 补偿规则。
nonisolated enum ChatScrollGeometry {
    static func maximumOffsetY(
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat
    ) -> CGFloat {
        max(
            -topInset,
            contentHeight - viewportHeight + bottomInset
        )
    }

    static func offsetPreservingViewport(
        currentOffsetY: CGFloat,
        prependedHeight: CGFloat
    ) -> CGFloat {
        currentOffsetY + prependedHeight
    }

    static func isPinnedToBottom(
        currentOffsetY: CGFloat,
        maximumOffsetY: CGFloat,
        threshold: CGFloat
    ) -> Bool {
        maximumOffsetY - currentOffsetY <= threshold
    }

    /// 视口高度开始变化时，必须用「变化前」的几何判断用户是否原本贴底。
    /// 如果改用变化后的 bounds，键盘刚出现就会让 maxY 瞬间增大，原本贴底的
    /// 用户会被误判成正在浏览历史，列表因此停在旧位置。
    static func wasPinnedBeforeViewportResize(
        currentOffsetY: CGFloat,
        contentHeight: CGFloat,
        previousViewportHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        threshold: CGFloat
    ) -> Bool {
        isPinnedToBottom(
            currentOffsetY: currentOffsetY,
            maximumOffsetY: maximumOffsetY(
                contentHeight: contentHeight,
                viewportHeight: previousViewportHeight,
                topInset: topInset,
                bottomInset: bottomInset
            ),
            threshold: threshold
        )
    }

    /// 回底动画只覆盖较短距离。长距离若继续使用 UIScrollView 默认动画，
    /// LazyVStack 会在沿途持续补布局并改变 contentSize，导致动画反复追逐新终点。
    static func shouldAnimateJumpToBottom(
        distance: CGFloat,
        viewportHeight: CGFloat,
        maximumAnimatedViewports: CGFloat = 1.5
    ) -> Bool {
        guard distance > 0 else { return false }
        let maximumAnimatedDistance = max(320, viewportHeight * maximumAnimatedViewports)
        return distance <= maximumAnimatedDistance
    }
}

/// 历史页读取结果；失败与“已经到最早消息”必须区分，避免失败后入口永久消失。
nonisolated struct ChatHistoryPageResult: Equatable, Sendable {
    let insertedCount: Int
    let hasEarlierMessages: Bool
    let didFail: Bool

    static func loaded(_ count: Int, hasEarlierMessages: Bool) -> Self {
        ChatHistoryPageResult(
            insertedCount: count,
            hasEarlierMessages: hasEarlierMessages,
            didFail: false
        )
    }

    static func failed(hasEarlierMessages: Bool) -> Self {
        ChatHistoryPageResult(
            insertedCount: 0,
            hasEarlierMessages: hasEarlierMessages,
            didFail: true
        )
    }
}
