//
//  DaySwipeContainer.swift
//  Holo
//
//  日切换滑动容器（自 FinanceLedgerView.swift 原样拆出，2026-11-30）：
//  账本交易列表与健康看板/详情页共用；含豁免区 PreferenceKey 与实时手势状态。
//

import SwiftUI

/// 日切换滑动容器（账本交易列表与健康看板/详情页共用）：
/// 把手势状态（偏移量/滑动中标记）隔离在子视图，
/// 拖动期间的每帧写入只失效本容器，不再重算整页 body
/// （账单页头部、汇总卡、列表此前都跟着每帧陪跑，行多时横滑跟手性下降）。
///
/// `state` 是父视图持有的引用对象：isSwiping 的 @State 写入要等重绘才对
/// allowsHitTesting 生效，快速轻扫（下探-横移-抬起挤在同一两帧）时点击回调
/// 会抢在重绘前执行，所以点击方必须同步读 `state.isSwiping` 兜底。
struct DaySwipeContainer<Content: View>: View {
    /// 实时滑动标记（供行点击回调同步读取）
    let state: DaySwipeGestureState
    /// 提交切换回调：forward = 左滑切到后一天
    let onDayChange: (Bool) -> Void
    /// 左滑切向未来方向是否放行：健康页封顶今天（今天再左滑只回弹），账本页恒放行
    var canSwipeForward: Bool = true
    /// 起点落在容器左缘该宽度内的拖动不参与切天：健康页整页挂着右滑返回手势
    /// （只接管屏幕左缘约 20pt），左缘起步的横向拖动留给返回，避免一次拖动既切天又返回
    var edgeExclusionWidth: CGFloat = 0
    @ViewBuilder let content: () -> Content

    @State private var offset: CGFloat = 0
    @State private var isSwiping = false
    @State private var gestureLock = HorizontalGestureLock()
    /// 本次拖动已命中豁免区（左缘返回带、图表卡片豁免区或子图表横滑进行中）：整段拖动让位
    @State private var gestureExcluded = false
    /// 子视图通过 `.daySwipeExcluded()` 上报的切天豁免区域（相对本容器坐标系）
    @State private var excludedFrames: [CGRect] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content()
            .environment(\.daySwipeGestureState, state)
            .allowsHitTesting(!isSwiping) // 滑动中禁止点击账单（含 contextMenu）
            .scrollDisabled(isSwiping) // 水平滑动时锁定垂直滚动
            .offset(x: offset)
            .coordinateSpace(name: DaySwipeCoordinateSpace.name)
            .onPreferenceChange(DaySwipeExcludedFramesKey.self) { frames in
                excludedFrames = frames
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 15, coordinateSpace: .named(DaySwipeCoordinateSpace.name))
                    .onChanged { value in
                        if gestureExcluded { return }
                        if state.isChildGestureActive || DaySwipeExclusionPolicy.shouldExclude(
                            startLocation: value.startLocation,
                            edgeExclusionWidth: edgeExclusionWidth,
                            excludedFrames: excludedFrames
                        ) {
                            gestureExcluded = true
                            endSwipe()
                            isSwiping = false
                            offset = 0
                            return
                        }
                        switch gestureLock.update(translation: value.translation) {
                        case .horizontal:
                            isSwiping = true
                            state.isSwiping = true
                            offset = value.translation.width * 0.3
                        case .vertical:
                            endSwipe()
                            offset = 0
                        case .undecided:
                            break
                        }
                    }
                    .onEnded { value in
                        defer {
                            gestureLock.reset()
                            gestureExcluded = false
                        }
                        guard !gestureExcluded, !state.isChildGestureActive, gestureLock.axis == .horizontal else {
                            endSwipe()
                            isSwiping = false
                            offset = 0
                            return
                        }

                        let threshold: CGFloat = 50
                        if value.translation.width < -threshold {
                            if canSwipeForward {
                                performDaySwipe(forward: true)
                            } else {
                                bounceBack()
                            }
                        } else if value.translation.width > threshold {
                            performDaySwipe(forward: false)
                        } else {
                            bounceBack()
                        }
                    }
            )
    }

    /// 滑动收尾：清实时标记（渲染用的 isSwiping 由各自分支按需复位）
    private func endSwipe() {
        state.isSwiping = false
    }

    /// 未过阈值的回弹（含未来方向被封顶时的左滑）
    private func bounceBack() {
        withAnimation(HoloAnimation.resolved(HoloAnimation.snappy, reduceMotion: reduceMotion, fallback: HoloAnimation.reducedFade)) { offset = 0 }
        endSwipe()
        isSwiping = false
    }

    /// 执行日期切换动画
    /// - Parameter forward: true = 左滑 → 后一天，false = 右滑 → 前一天
    private func performDaySwipe(forward: Bool) {
        // 减少动态效果：不做滑出/弹入，直接换天，跟手偏移淡回原位
        if reduceMotion {
            onDayChange(forward)
            withAnimation(HoloAnimation.reducedFade) { offset = 0 }
            isSwiping = false
            state.isSwiping = false
            return
        }

        // 阶段1: 快速滑出
        let slideOut: CGFloat = forward
            ? -holoScreenWidth() * 0.3
            : holoScreenWidth() * 0.3

        withAnimation(HoloAnimation.enter) {
            offset = slideOut
        }

        // 阶段2: 更新数据 + 弹入新一天
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            onDayChange(forward)

            // 瞬移到对侧，然后弹入
            offset = -slideOut
            withAnimation(HoloAnimation.snappy) {
                offset = 0
            }

            isSwiping = false
            state.isSwiping = false
        }
    }
}

/// 日滑动容器的命名坐标系：让豁免区 frame 与 DragGesture.startLocation 严格同源，
/// 不受安全区、导航栏或滚动位置偏移影响。
enum DaySwipeCoordinateSpace {
    static let name = "holo.daySwipeContainer"
}

/// 子视图向外层 `DaySwipeContainer` 上报「禁止切天手势介入」的矩形集合（如趋势图、时间轴卡片）。
struct DaySwipeExcludedFramesKey: PreferenceKey {
    static var defaultValue: [CGRect] { [] }
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue().filter { !$0.isEmpty })
    }
}

/// 切天手势豁免判定（纯逻辑，便于单测）：左缘返回带或任意交互图表卡片区域内的起手拖动直接放行。
enum DaySwipeExclusionPolicy {
    static func shouldExclude(
        startLocation: CGPoint,
        edgeExclusionWidth: CGFloat,
        excludedFrames: [CGRect]
    ) -> Bool {
        if startLocation.x < edgeExclusionWidth {
            return true
        }
        return excludedFrames.contains { !$0.isEmpty && $0.contains(startLocation) }
    }
}

extension View {
    /// 声明本视图区域为 `DaySwipeContainer` 的切天手势豁免区：
    /// 起手落在该区域内的横向拖动交由内部控件（如图表横滑、分段切换）独占，不触发整页切天。
    func daySwipeExcluded() -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: DaySwipeExcludedFramesKey.self,
                    value: [proxy.frame(in: .named(DaySwipeCoordinateSpace.name))]
                )
            }
        )
    }
}

/// 日滑动的实时手势标记：引用类型，跨视图共享同一份状态，
/// 点击回调与图表手势协调器执行时同步读写，不等 SwiftUI 重绘。
final class DaySwipeGestureState {
    var isSwiping = false
    /// 子视图内部横向手势（如图表横滑查看数据）正在进行的计数：> 0 时外层切天必须让位
    private(set) var activeChildGestureCount = 0

    var isChildGestureActive: Bool { activeChildGestureCount > 0 }

    nonisolated deinit {}

    func beginChildGesture() {
        activeChildGestureCount += 1
    }

    func endChildGesture() {
        activeChildGestureCount = max(activeChildGestureCount - 1, 0)
    }
}

private struct DaySwipeGestureStateKey: EnvironmentKey {
    static let defaultValue: DaySwipeGestureState? = nil
}

extension EnvironmentValues {
    var daySwipeGestureState: DaySwipeGestureState? {
        get { self[DaySwipeGestureStateKey.self] }
        set { self[DaySwipeGestureStateKey.self] = newValue }
    }
}
