//
//  TaskPaperSwipeRow.swift
//  Holo
//
//  R4 纸感任务行左滑操作：露出三格纯文字动作（明天 / 改期 / 删除），
//  每格 44pt 共 132pt。iOS 下沿用 SwipeActionView 已验证的 window 挂载模式：
//  UIPanGestureRecognizer 挂在 window 上、通过 overlayView.bounds 命中判定 +
//  HorizontalGestureLock 方向锁，既不拦截行内点击，也不抢外层 ScrollView 纵向滚动；
//  常驻模块隐藏时（holoMotionSurfaceIsActive == false）自动摘除 window 手势。
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct TaskPaperSwipeRow<Content: View>: View {
    let rowID: UUID
    let enabled: Bool
    @Binding var activeSwipeID: UUID?
    let onTomorrow: () -> Void
    let onReschedule: () -> Void
    let onDelete: () -> Void
    var onVoiceAction: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content

    @State private var dragOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.holoMotionSurfaceIsActive) private var motionSurfaceActive

    private let actionWidth: CGFloat = 44
    private var totalActionsWidth: CGFloat {
        actionWidth * (onVoiceAction != nil ? 4 : 3)
    }

    private var effectiveEnabled: Bool {
        enabled && motionSurfaceActive
    }

    private var isRevealed: Bool {
        activeSwipeID == rowID
    }

    private var currentOffset: CGFloat {
        if !enabled { return 0 }
        if dragOffset != 0 { return dragOffset }
        return isRevealed ? -totalActionsWidth : 0
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if enabled && (isRevealed || dragOffset < -1) {
                actionsTray
            }

            content()
                .background(Color.holoToolBackground)
                .offset(x: currentOffset)
                .contentShape(Rectangle())
                .overlay {
                    if isRevealed {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                                    activeSwipeID = nil
                                    dragOffset = 0
                                }
                            }
                    }
                }
                #if os(macOS)
                .contextMenu {
                    if enabled {
                        if let onVoiceAction {
                            Button(String(localized: "对 Holo 说")) {
                                onVoiceAction()
                            }
                            Divider()
                        }
                        Button(String(localized: "推迟到明天")) {
                            onTomorrow()
                        }
                        Button(String(localized: "改期")) {
                            onReschedule()
                        }
                        Divider()
                        Button(String(localized: "删除"), role: .destructive) {
                            onDelete()
                        }
                    }
                }
                #endif
                #if canImport(UIKit)
                .overlay {
                    PaperSwipeWindowPanOverlay(
                        isEnabled: effectiveEnabled,
                        isRevealed: isRevealed,
                        totalWidth: totalActionsWidth,
                        onDragChanged: { offset in
                            dragOffset = offset
                        },
                        onDragEnded: { shouldReveal in
                            withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                                dragOffset = 0
                                if shouldReveal {
                                    if activeSwipeID != rowID {
                                        HapticManager.selection()
                                    }
                                    activeSwipeID = rowID
                                } else if activeSwipeID == rowID {
                                    activeSwipeID = nil
                                }
                            }
                        }
                    )
                    // pan 挂在 window 上、本视图仅作 bounds 锚点；iOS 17 的 PlatformViewHost 不随子 view hitTest==nil 穿透
                    .allowsHitTesting(false)
                }
                #endif
        }
        .clipped()
        .onChange(of: activeSwipeID) { _, newValue in
            if newValue != rowID && dragOffset != 0 {
                withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
                    dragOffset = 0
                }
            }
        }
        .accessibilityActions {
            if enabled {
                Button(String(localized: "改到明天")) { onTomorrow() }
                Button(String(localized: "改期")) { onReschedule() }
                Button(String(localized: "删除")) { onDelete() }
            }
        }
    }

    private var actionsTray: some View {
        HStack(spacing: 0) {
            if let onVoiceAction {
                swipeButton(title: String(localized: "语音"), color: .holoAI) {
                    closeAndRun(onVoiceAction)
                }
            }
            swipeButton(title: String(localized: "明天"), color: .holoChart1) {
                closeAndRun(onTomorrow)
            }
            swipeButton(title: String(localized: "改期"), color: .holoChart8) {
                closeAndRun(onReschedule)
            }
            swipeButton(title: String(localized: "删除"), color: .holoChart4) {
                closeAndRun(onDelete)
            }
        }
        .frame(width: totalActionsWidth)
    }

    private func swipeButton(title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.holoToolBackground)
                .frame(width: actionWidth)
                .frame(maxHeight: .infinity)
                .background(color)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func closeAndRun(_ action: @escaping () -> Void) {
        withAnimation(reduceMotion ? nil : HoloAnimation.quick) {
            activeSwipeID = nil
            dragOffset = 0
        }
        action()
    }
}

#if canImport(UIKit)
private struct PaperSwipeWindowPanOverlay: UIViewRepresentable {
    let isEnabled: Bool
    let isRevealed: Bool
    let totalWidth: CGFloat
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: (Bool) -> Void

    func makeCoordinator() -> SwipePanCoordinator {
        SwipePanCoordinator(parent: self)
    }

    func makeUIView(context: Context) -> SwipeBoundsAnchorView {
        let view = SwipeBoundsAnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false

        let pan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(SwipePanCoordinator.handlePan(_:))
        )
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        context.coordinator.panGesture = pan
        context.coordinator.anchorView = view
        view.onWindowChange = { [weak coordinator = context.coordinator] hasWindow in
            if hasWindow {
                coordinator?.ensureAttached()
            } else {
                coordinator?.detach()
            }
        }
        return view
    }

    func updateUIView(_ uiView: SwipeBoundsAnchorView, context: Context) {
        context.coordinator.parent = self
        if isEnabled {
            context.coordinator.ensureAttached()
            context.coordinator.panGesture?.isEnabled = true
        } else {
            context.coordinator.detach()
        }
    }

    final class SwipeBoundsAnchorView: UIView {
        var onWindowChange: ((Bool) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(window != nil)
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            nil
        }
    }

    final class SwipePanCoordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PaperSwipeWindowPanOverlay
        var panGesture: UIPanGestureRecognizer?
        weak var anchorView: SwipeBoundsAnchorView?
        private weak var disabledScrollView: UIScrollView?
        private var lock = HorizontalGestureLock()
        private var startOffset: CGFloat = 0

        init(parent: PaperSwipeWindowPanOverlay) {
            self.parent = parent
        }

        deinit {
            if let pan = panGesture {
                pan.view?.removeGestureRecognizer(pan)
            }
        }

        func ensureAttached() {
            guard parent.isEnabled, let pan = panGesture else {
                detach()
                return
            }
            guard let window = anchorView?.window else { return }
            if pan.view === window { return }
            pan.view?.removeGestureRecognizer(pan)
            window.addGestureRecognizer(pan)
        }

        func detach() {
            restoreScrollView()
            guard let pan = panGesture else { return }
            pan.isEnabled = false
            pan.view?.removeGestureRecognizer(pan)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard parent.isEnabled, let anchor = anchorView, anchor.window != nil else { return false }
            let loc = touch.location(in: anchor)
            return anchor.bounds.contains(loc)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let vel = pan.velocity(in: pan.view)
            guard ChartGestureArbitration.shouldBeginHorizontalPan(velocity: vel) else { return false }
            // 未展开时只响应向左滑；已展开时允许左右微调/右滑收起
            if !parent.isRevealed && vel.x > 0 { return false }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer.view is UIScrollView
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: gesture.view)
            switch gesture.state {
            case .began:
                lock.reset()
                startOffset = parent.isRevealed ? -parent.totalWidth : 0
            case .changed:
                let axis = lock.update(translation: translation)
                guard axis == .horizontal else { return }
                disableEnclosingScrollView()
                let raw = startOffset + translation.x
                let clamped = min(0, max(-parent.totalWidth * 1.15, raw))
                parent.onDragChanged(clamped)
            case .ended, .cancelled, .failed:
                restoreScrollView()
                let velocity = gesture.velocity(in: gesture.view).x
                let raw = startOffset + translation.x
                let shouldReveal = (raw < -44) || (velocity < -300 && translation.x < -12)
                lock.reset()
                parent.onDragEnded(shouldReveal)
            default:
                break
            }
        }

        private func disableEnclosingScrollView() {
            guard disabledScrollView == nil, var current = anchorView?.superview else { return }
            while let next = current.superview {
                if let sv = current as? UIScrollView, sv.isScrollEnabled {
                    sv.isScrollEnabled = false
                    disabledScrollView = sv
                    return
                }
                current = next
            }
        }

        private func restoreScrollView() {
            disabledScrollView?.isScrollEnabled = true
            disabledScrollView = nil
        }
    }
}
#endif
