//
//  SwipeBackModifier.swift
//  Holo
//
//  可复用的右滑返回手势修饰器
//  使用 UIScreenEdgePanGestureRecognizer，不会与 ScrollView 冲突
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import Foundation

// MARK: - SwipeBackModifier

/// 右滑返回手势修饰器
/// 基于 UIScreenEdgePanGestureRecognizer，从屏幕左侧边缘右滑触发页面关闭
/// 不会与内部 ScrollView 的滚动手势冲突
#if canImport(UIKit)
struct SwipeBackModifier: ViewModifier {

    // MARK: - Properties

    /// 是否启用手势
    let isEnabled: Bool

    /// 是否忽略 NavigationStack 让位逻辑
    /// 用于隐藏了系统导航栏的 push 详情页：系统 pop 手势因导航栏隐藏而失效，
    /// 此时本手势必须强制接管，否则用户无法返回
    let ignoreNavigationStack: Bool

    /// 是否为 HomeView ZStack 常驻模块的根视图
    /// 为 true 时，关闭前通过 holoSwipeCloseMarker 通知 HomeView 本次关闭来自右滑，
    /// HomeView 据此改用纯淡出退出转场，避免手势右滑之后再叠一次下滑转场
    let isResidentScreenRoot: Bool

    /// 关闭回调
    let onDismiss: () -> Void

    /// 当前偏移量
    @State private var offset: CGFloat = 0

    /// 右滑关闭标记（由 HomeView 注入，见 isResidentScreenRoot）
    @Environment(\.holoSwipeCloseMarker) private var swipeCloseMarker
    @Environment(\.holoContentWidth) private var contentWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    // MARK: - Init

    init(
        isEnabled: Bool = true,
        ignoreNavigationStack: Bool = false,
        isResidentScreenRoot: Bool = false,
        onDismiss: @escaping () -> Void
    ) {
        self.isEnabled = isEnabled
        self.ignoreNavigationStack = ignoreNavigationStack
        self.isResidentScreenRoot = isResidentScreenRoot
        self.onDismiss = onDismiss
    }

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .offset(x: isEnabled ? offset : 0)
            // 滑动时右边缘产生阴影，增加层次感
            .shadow(
                color: isEnabled && offset > 0
                    ? .black.opacity(min(0.2, Double(offset / screenWidth) * 0.4))
                    : .clear,
                radius: 10,
                x: offset > 0 ? -3 : 0
            )
            // 必须将手势覆盖层约束在左缘 20pt 条带内（2026-12-11 iOS 17 全页点击失灵根治）：
            // iOS 17 上 SwiftUI 给 UIViewRepresentable 套的 PlatformViewHost 不会因为子 UIView 的
            // hitTest 返回 nil 而穿透触摸；若整屏铺开，整个页面的按钮与列表都会被 PlatformViewHost 吃掉。
            // 仅在左缘 20pt 挂载后，手势起点仍在条带内、拖拽过程 UIKit 照常持续交付，页面主体完全不受遮挡。
            .overlay(alignment: .leading) {
                if isEnabled {
                    EdgeGestureOverlay(
                        isEnabled: isEnabled,
                        ignoreNavigationStack: ignoreNavigationStack,
                        onTranslate: { rawTranslation in
                            // 1:1 跟手（与 iOS 原生侧滑返回一致），无动画事务保证中途重新抓起立刻跟手不滞后
                            var tx = SwiftUI.Transaction(animation: nil)
                            tx.disablesAnimations = true
                            withTransaction(tx) {
                                offset = min(rawTranslation, containerWidth)
                            }
                        },
                        onEnd: { velocity in
                            // 阈值：滑动超过 32% 容器宽 或 速度足够快
                            let shouldDismiss = offset > containerWidth * 0.32 || velocity > 480

                            if shouldDismiss {
                                dismissWithVelocity(velocity)
                            } else {
                                snapBack()
                            }
                        },
                        // 手势层被中途拆除（见 dismantleUIView）：无动画静默归位
                        onInterrupt: resetOffset
                    )
                    .frame(width: 20)
                }
            }
            // 中断复位（2026-12-22 东林实报「今天」页整页停在半路）：拖拽进行中只要页面
            // 失活（切后台、控制中心、通知、截屏）或手势被停用，偏移一律归零，
            // 不依赖识别器是否还送来结束事件。
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { resetOffset() }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { resetOffset() }
            }
    }

    /// 无动画归位：中断场景下任何隐式动画都可能因页面失活被丢弃，直接写值
    private func resetOffset() {
        var tx = SwiftUI.Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            offset = 0
        }
    }

    // MARK: - 容器宽度

    private var containerWidth: CGFloat {
        if let contentWidth, contentWidth > 0 { return contentWidth }
        return UIScreen.main.bounds.width
    }

    private var screenWidth: CGFloat {
        containerWidth
    }

    // MARK: - 关闭动画（速度自适应临界阻尼弹簧）

    private func dismissWithVelocity(_ velocity: CGFloat) {
        let remaining = max(0, containerWidth - offset)
        let safeVelocity = max(velocity, 360)
        let duration = min(0.28, max(0.16, Double(remaining / safeVelocity)))

        withAnimation(HoloAnimation.resolved(.spring(duration: duration, bounce: 0.0), reduceMotion: reduceMotion)) {
            offset = containerWidth
        }
        let completionDelay = reduceMotion ? 0.02 : duration + 0.02
        DispatchQueue.main.asyncAfter(deadline: .now() + completionDelay) {
            // 常驻模块根视图：先标记"本次关闭来自右滑"，再走正常关闭回调
            if isResidentScreenRoot {
                swipeCloseMarker?()
            }
            onDismiss()
            // 常驻栈（2026-10 重构）关闭=隐藏不卸载，模块视图与本 @State offset 跨
            // 关闭存活。不复位则 offset 永久停在整屏宽——模块重开时内容整层停在
            // 屏外，页面黑屏只剩底部标签栏（2026-10-07 真机+模拟器双实锤，
            // 八个常驻模块同坑）。延迟到模块淡出结束之后在隐藏态静默复位，用户不可见。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                var tx = SwiftUI.Transaction(animation: nil)
                tx.disablesAnimations = true
                withTransaction(tx) {
                    offset = 0
                }
            }
        }
    }

    // MARK: - 回弹动画（柔和弹簧）

    private func snapBack() {
        withAnimation(HoloAnimation.resolved(HoloAnimation.grounded, reduceMotion: reduceMotion)) {
            offset = 0
        }
    }
}

// MARK: - 导航栈让位判定

/// 判定内层手势是否应当让位给上层已推入的 NavigationStack 页面。
enum SwipeBackNavigationYield {
    static func shouldYield(for view: UIView, ignoreNavigationStack: Bool) -> Bool {
        var responder: UIResponder? = view
        while let next = responder?.next ?? (responder as? UIViewController)?.parent {
            if let navController = next as? UINavigationController {
                guard navController.viewControllers.count > 1 else { return false }
                guard ignoreNavigationStack else { return true }
                // ignoreNavigationStack 仅表示「本页自身是隐藏系统导航栏的推入页，
                // 允许接管本页自己的返回」；一旦本页之上又推入更深一层页面，必须让位给栈顶页。
                if let topView = navController.topViewController?.viewIfLoaded {
                    return !view.isDescendant(of: topView)
                }
                return false
            }
            responder = next
        }
        return false
    }
}

// MARK: - Edge Gesture Overlay

/// 基于 UIScreenEdgePanGestureRecognizer 的手势覆盖层
/// 仅拦截左侧边缘手势，其余触摸穿透到下层视图
private struct EdgeGestureOverlay: UIViewRepresentable {

    let isEnabled: Bool
    let ignoreNavigationStack: Bool
    let onTranslate: (CGFloat) -> Void
    let onEnd: (CGFloat) -> Void
    /// 手势层在拖拽进行中被拆除/失活时的复位回调
    let onInterrupt: () -> Void

    static func dismantleUIView(_ uiView: EdgeGestureHostView, coordinator: Coordinator) {
        // 视图先脱离层级、识别器才收到取消：此时 view.superview 已为 nil，
        // 旧实现在句首 guard 处直接 return，onEnd 永不触发 → 整页停在半路
        coordinator.interrupt()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> EdgeGestureHostView {
        let view = EdgeGestureHostView(ignoreNavigationStack: ignoreNavigationStack)

        let recognizer = UIScreenEdgePanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleGesture(_:))
        )
        recognizer.edges = .left
        recognizer.cancelsTouchesInView = false
        view.addGestureRecognizer(recognizer)
        context.coordinator.recognizer = recognizer

        return view
    }

    func updateUIView(_ uiView: EdgeGestureHostView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.recognizer?.isEnabled = isEnabled
        uiView.gestureEnabled = isEnabled
    }

    // MARK: - Coordinator

    class Coordinator {
        var parent: EdgeGestureOverlay
        weak var recognizer: UIScreenEdgePanGestureRecognizer?
        private var session = SwipeBackDragSession()

        init(_ parent: EdgeGestureOverlay) {
            self.parent = parent
        }

        /// 拖拽进行中被外部打断（手势层拆除）：复位并通知页面归位
        func interrupt() {
            guard session.isActive else { return }
            session.interrupt()
            parent.onInterrupt()
        }

        @objc func handleGesture(_ recognizer: UIScreenEdgePanGestureRecognizer) {
            // 坐标系取识别器自身所在视图：结束时它可能已脱离层级（superview == nil）
            guard let view = recognizer.view else {
                interrupt()
                return
            }

            switch recognizer.state {
            case .began:
                session.handle(.began)
            case .changed:
                let translation = recognizer.translation(in: view)
                if case .translate(let x) = session.handle(
                    .changed(CGSize(width: translation.x, height: translation.y))
                ) {
                    parent.onTranslate(x)
                }
            case .ended:
                if case .dismiss(let velocity) = session.handle(.ended(recognizer.velocity(in: view).x)) {
                    parent.onEnd(velocity)
                } else {
                    parent.onEnd(0)
                }
            case .cancelled, .failed:
                session.interrupt()
                parent.onInterrupt()
            default:
                break
            }
        }
    }
}

// MARK: - 拖拽会话

/// 右滑返回的一次拖拽会话（纯逻辑，可单测）。
/// 任何结束路径——正常结束、系统取消、识别失败、手势层被拆除——都会把会话置回未激活，
/// 页面偏移不可能在没有后续事件的情况下被留在半路。
struct SwipeBackDragSession {
    enum Event {
        case began
        case changed(CGSize)
        case ended(CGFloat)
    }

    enum Step: Equatable {
        /// 无动作
        case none
        /// 跟手偏移
        case translate(CGFloat)
        /// 松手，按速度决定关闭或回弹
        case dismiss(CGFloat)
    }

    private(set) var isActive = false
    private var lock = HorizontalGestureLock()

    /// 是否握着一次进行中的拖拽
    var isHorizontal: Bool { lock.axis == .horizontal }

    mutating func handle(_ event: Event) -> Step {
        switch event {
        case .began:
            lock.reset()
            isActive = true
            return .none
        case .changed(let translation):
            guard isActive else { return .none }
            switch lock.update(translation: translation) {
            case .horizontal:
                return .translate(max(0, translation.width))
            case .vertical:
                return .translate(0)
            case .undecided:
                return .none
            }
        case .ended(let velocity):
            defer { interrupt() }
            guard isActive, isHorizontal else { return .none }
            return .dismiss(velocity)
        }
    }

    /// 外部打断：未激活则无事发生；进行中则归位（不关闭）
    mutating func interrupt() {
        isActive = false
        lock.reset()
    }
}

// MARK: - Edge Gesture Host View

/// 仅响应左侧边缘区域触摸的 UIView
/// 非边缘触摸返回 nil，穿透到下层视图（ScrollView 等）
/// 当 NavigationStack 有推送内容时，不拦截手势，让 NavigationStack 的内置返回手势优先处理
private class EdgeGestureHostView: UIView {
    private let edgeWidth: CGFloat = 20

    /// 是否忽略 NavigationStack 让位逻辑（见 hitTest 注释）
    let ignoreNavigationStack: Bool

    /// isEnabled 的镜像。false 时必须整层失效——只停用手势不够，
    /// 这层 overlay 仍会在 hitTest 里截留左缘 20pt 的触摸，压死下层页面
    /// （如 push 上来的详情页）自己的边缘返回手势，表现为边缘右滑彻底无响应。
    var gestureEnabled = true

    init(ignoreNavigationStack: Bool) {
        self.ignoreNavigationStack = ignoreNavigationStack
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        self.ignoreNavigationStack = false
        super.init(coder: coder)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard gestureEnabled,
              point.x < edgeWidth,
              isUserInteractionEnabled,
              !isHidden,
              alpha > 0.01
        else { return nil }

        // 当 NavigationStack 有推送内容时，不拦截手势
        // 让 NavigationStack 的内置返回手势优先处理（只 pop 一层，不关闭整个页面）；
        // ignoreNavigationStack=true 时仅当本视图位于栈顶控制器内才接管，若上方又推入更深页面仍让位。
        if SwipeBackNavigationYield.shouldYield(for: self, ignoreNavigationStack: ignoreNavigationStack) {
            return nil
        }

        // 当子视图有活跃的 UIPanGestureRecognizer（如 SwipeActionView）时，不拦截
        // 避免边缘手势抢占卡片级左滑操作
        if hasActivePanGestureInChildren() {
            return nil
        }

        return super.hitTest(point, with: event)
    }

    /// 检查子视图中是否有活跃的 UIPanGestureRecognizer
    private func hasActivePanGestureInChildren() -> Bool {
        guard let superview = self.superview else { return false }
        return checkForActivePanGesture(in: superview)
    }

    private func checkForActivePanGesture(in view: UIView) -> Bool {
        for recognizer in view.gestureRecognizers ?? [] {
            if let pan = recognizer as? UIPanGestureRecognizer,
               pan.state == .began || pan.state == .changed {
                return true
            }
        }
        for subview in view.subviews {
            if subview == self { continue }
            if checkForActivePanGesture(in: subview) {
                return true
            }
        }
        return false
    }
}

#else
/// macOS：无 UIScreenEdgePan 手势体系，右滑返回恒等透传
struct SwipeBackModifier: ViewModifier {
    var isEnabled: Bool = true
    var ignoreNavigationStack: Bool = false
    var isResidentScreenRoot: Bool = false
    var onDismiss: () -> Void = {}

    func body(content: Content) -> some View { content }
}
#endif

// MARK: - View Extension

extension View {
    /// 添加右滑返回手势
    /// - Parameters:
    ///   - isEnabled: 是否启用手势（默认 true）
    ///   - ignoreNavigationStack: 是否忽略 NavigationStack 让位逻辑（默认 false）。
    ///     用于隐藏了系统导航栏的 push 详情页（系统 pop 手势失效），需强制接管时传 true
    ///   - isResidentScreenRoot: 是否为 HomeView ZStack 常驻模块的根视图（默认 false）。
    ///     传 true 时关闭前会通知 HomeView 改用纯淡出退出转场，避免右滑后再叠下滑动画
    ///   - onDismiss: 关闭回调
    /// - Returns: 应用了手势的视图
    ///
    /// ⚠️ 挂载位置决定「让位判断」是否有效：「NavigationStack 有 push 内容时让位」
    /// 靠沿响应链向上找 UINavigationController 判断；SwiftUI 会把 `UIViewRepresentable`
    /// 裹在单子视图 `PlatformViewHost` 内，外层子视图扫描（原 `containsPushedNavigationStack`）
    /// 永远看不到兄弟分支里的栈，且 iOS 17 上外层 `PlatformViewHost` 仍会拦截左缘触摸，因此已移除该扫描。
    /// 两种合法用法二选一：
    /// 1. 挂在 NavigationStack 内部的根内容上：让位判断正常工作，覆盖一切 push 方式；
    /// 2. 挂在栈外：必须用 isEnabled 按 push 状态显式门控（如健康页
    ///    `isEnabled: selectedMetric == nil && !showVitals`），禁用态为整层失效、触摸穿透。
    /// 另外，`ignoreNavigationStack: true` 在本页上方又推入更深一层页面时仍会自动让位给栈顶页。
    func swipeBackToDismiss(
        isEnabled: Bool = true,
        ignoreNavigationStack: Bool = false,
        isResidentScreenRoot: Bool = false,
        onDismiss: @escaping () -> Void
    ) -> some View {
        self.modifier(SwipeBackModifier(
            isEnabled: isEnabled,
            ignoreNavigationStack: ignoreNavigationStack,
            isResidentScreenRoot: isResidentScreenRoot,
            onDismiss: onDismiss
        ))
    }
}

// MARK: - Preview

#Preview {
    VStack {
        Text("从左边缘右滑返回")
            .font(.holoHeading)
            .foregroundColor(.holoTextPrimary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.holoBackground)
    .swipeBackToDismiss {
        // Preview 中无法实际 dismiss
    }
}

// MARK: - 弹出层闸门

/// window 手势弹出层闸门。全屏编辑器、sheet、alert 盖住列表时，
/// 卡片滑动和侧栏关闭 pan 仍能收到 window 触摸；弹出期间不接收新触摸。


enum HoloWindowGestureGate {
    #if canImport(UIKit)
    static func isOverlayPresented(_ window: UIWindow?) -> Bool {
        guard let root = window?.rootViewController else { return false }
        return root.presentedViewController != nil
    }
    #else
    // macOS：无 UIWindow 弹出层体系，恒无闸门
    static func isOverlayPresented(_ window: AnyObject?) -> Bool { false }
    #endif
}
