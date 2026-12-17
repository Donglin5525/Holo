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

    /// 实时拖拽状态存进 @GestureState：手势被系统打断/取消（切后台、系统边缘手势、
    /// 弹窗、内部滚动抢占等）不会调用 onEnded，但 SwiftUI 会保证自动复位为初始值，
    /// 根治 offset 偏移残留与 allowsHitTesting/scrollDisabled 永久锁死。
    @GestureState private var dragSession = DaySwipeDragSession()
    /// 仅用于松手瞬间把本次手势的最终判定同步传递给 onEnded（不参与视图渲染，零重绘开销）
    @State private var dragTracker = DaySwipeDragTracker()
    /// 切天两段过渡/回弹动画的偏移量（与 @GestureState 的实时跟手偏移分离）
    @State private var transitionOffset: CGFloat = 0
    /// 切天两段过渡进行中标记（仅在真正切天的 0.15s 滑出窗口为 true，回弹不锁交互）
    @State private var isTransitioning = false
    /// 可取消的过渡/回弹任务，切后台/离开常驻模块/新一轮手势时立即作废
    @State private var transitionTask: Task<Void, Never>?
    /// 子视图通过 `.daySwipeExcluded()` 上报的切天豁免区域（相对本容器坐标系）
    @State private var excludedFrames: [CGRect] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.holoMotionSurfaceIsActive) private var motionSurfaceActive

    /// 交互锁：仅在确认水平横滑或切天滑出瞬间屏蔽子控件点击与纵向滚动
    private var isInteractionLocked: Bool {
        dragSession.isHorizontal || isTransitioning
    }

    var body: some View {
        ZStack {
            // 稳定触控底座：即使内部 content() 在横滑瞬间屏蔽子控件点击，
            // 外层容器本身仍保持可命中，避免手势通道彻底失明。
            Color.clear
                .contentShape(Rectangle())

            content()
                .environment(\.daySwipeGestureState, state)
                .allowsHitTesting(!isInteractionLocked) // 滑动中禁止点击卡片/账单（含 contextMenu）
                .scrollDisabled(isInteractionLocked) // 水平滑动时锁定垂直滚动
                .offset(x: dragSession.offset + transitionOffset)
        }
        .coordinateSpace(name: DaySwipeCoordinateSpace.name)
        .onPreferenceChange(DaySwipeExcludedFramesKey.self) { frames in
            excludedFrames = frames
        }
        .onChange(of: dragSession.isActive) { _, isActive in
            if isActive {
                // 新一轮手势开始时，如果此前有未完成的回弹任务，立即清零以免叠加偏移
                if !isTransitioning && (transitionTask != nil || transitionOffset != 0) {
                    transitionTask?.cancel()
                    transitionTask = nil
                    transitionOffset = 0
                }
            } else if !isTransitioning {
                // 手势结束或被系统取消时同步归零实时标记（不在这里清 dragTracker，避免与 onEnded 竞态）
                state.isSwiping = false
            }
        }
        .onChange(of: isInteractionLocked) { _, locked in
            state.isSwiping = locked
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                cancelTransitionAndReset()
            }
        }
        .onChange(of: motionSurfaceActive) { _, isActive in
            if !isActive {
                cancelTransitionAndReset()
            }
        }
        .onDisappear {
            cancelTransitionAndReset()
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 15, coordinateSpace: .named(DaySwipeCoordinateSpace.name))
                .updating($dragSession) { value, session, _ in
                    session.update(
                        startLocation: value.startLocation,
                        translation: value.translation,
                        edgeExclusionWidth: edgeExclusionWidth,
                        excludedFrames: excludedFrames,
                        isChildGestureActive: state.isChildGestureActive
                    )
                    dragTracker.record(session)
                    state.isSwiping = session.isHorizontal || isTransitioning
                }
                .onEnded { value in
                    let endedSession = dragTracker.consume()
                    guard endedSession.isHorizontal, !state.isChildGestureActive else {
                        if !isTransitioning {
                            state.isSwiping = false
                        }
                        return
                    }

                    let threshold: CGFloat = 50
                    if value.translation.width < -threshold {
                        if canSwipeForward {
                            performDaySwipe(forward: true, fromOffset: endedSession.offset)
                        } else {
                            bounceBack(fromOffset: endedSession.offset)
                        }
                    } else if value.translation.width > threshold {
                        performDaySwipe(forward: false, fromOffset: endedSession.offset)
                    } else {
                        bounceBack(fromOffset: endedSession.offset)
                    }
                }
        )
    }

    /// 取消未完成的过渡动画并彻底复位（用于切后台、常驻模块隐藏、页面消失）
    private func cancelTransitionAndReset() {
        transitionTask?.cancel()
        transitionTask = nil
        dragTracker.reset()
        transitionOffset = 0
        isTransitioning = false
        state.isSwiping = false
    }

    /// 未过阈值的回弹（含未来方向被封顶时的左滑）：不锁交互，随时可继续操作
    private func bounceBack(fromOffset: CGFloat) {
        transitionTask?.cancel()
        transitionTask = nil
        isTransitioning = false
        state.isSwiping = false

        guard abs(fromOffset) > 0.5 else {
            transitionOffset = 0
            return
        }

        transitionOffset = fromOffset
        let animation = HoloAnimation.resolved(
            HoloAnimation.snappy,
            reduceMotion: reduceMotion,
            fallback: HoloAnimation.reducedFade
        )
        transitionTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(animation) {
                transitionOffset = 0
            }
            transitionTask = nil
        }
    }

    /// 执行日期切换动画
    /// - Parameters:
    ///   - forward: true = 左滑 → 后一天，false = 右滑 → 前一天
    ///   - fromOffset: 手势松手瞬间的跟手偏移，用于无缝衔接滑出动画
    private func performDaySwipe(forward: Bool, fromOffset: CGFloat) {
        transitionTask?.cancel()
        transitionTask = nil

        // 减少动态效果：不做滑出/弹入，直接换天，跟手偏移淡回原位
        if reduceMotion {
            onDayChange(forward)
            bounceBack(fromOffset: fromOffset)
            return
        }

        isTransitioning = true
        state.isSwiping = true
        transitionOffset = fromOffset

        // 阶段1: 快速滑出
        let slideOut: CGFloat = forward
            ? -holoScreenWidth() * 0.3
            : holoScreenWidth() * 0.3

        transitionTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(HoloAnimation.enter) {
                transitionOffset = slideOut
            }

            // 阶段2: 更新数据 + 弹入新一天
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            onDayChange(forward)

            // 瞬移到对侧，然后弹入
            transitionOffset = -slideOut
            isTransitioning = false
            state.isSwiping = false

            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(HoloAnimation.snappy) {
                transitionOffset = 0
            }
            transitionTask = nil
        }
    }
}

/// 单次拖拽手势的纯值类型状态机（托管在 @GestureState 中，手势取消时自动归零）。
struct DaySwipeDragSession {
    private(set) var lock = HorizontalGestureLock()
    private(set) var isExcluded = false
    private(set) var offset: CGFloat = 0
    private(set) var isActive = false

    /// 是否已确认接管横向切天手势
    var isHorizontal: Bool { !isExcluded && lock.axis == .horizontal }

    mutating func update(
        startLocation: CGPoint,
        translation: CGSize,
        edgeExclusionWidth: CGFloat,
        excludedFrames: [CGRect],
        isChildGestureActive: Bool
    ) {
        isActive = true
        if isExcluded { return }
        if isChildGestureActive || DaySwipeExclusionPolicy.shouldExclude(
            startLocation: startLocation,
            edgeExclusionWidth: edgeExclusionWidth,
            excludedFrames: excludedFrames
        ) {
            isExcluded = true
            offset = 0
            return
        }
        switch lock.update(translation: translation) {
        case .horizontal:
            offset = translation.width * 0.3
        case .vertical:
            offset = 0
        case .undecided:
            break
        }
    }
}

/// 手势松手瞬间的同步交接盒：@GestureState 在 onEnded 时已自动重置，
/// 由本引用对象将最后一帧判定结果无副作用地交给 onEnded 消费并立即清空。
final class DaySwipeDragTracker {
    private var lastSession = DaySwipeDragSession()

    nonisolated deinit {}

    func record(_ session: DaySwipeDragSession) {
        lastSession = session
    }

    func consume() -> DaySwipeDragSession {
        let session = lastSession
        lastSession = DaySwipeDragSession()
        return session
    }

    func reset() {
        lastSession = DaySwipeDragSession()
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
