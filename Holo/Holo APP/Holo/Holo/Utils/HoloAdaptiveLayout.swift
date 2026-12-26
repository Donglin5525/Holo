//
//  HoloAdaptiveLayout.swift
//  Holo
//
//  iPad/大屏自适应布局工具层（iPad 适配方案 docs/ipad-adaptation/plan.md Phase 1 基建）
//  策略：限宽居中——compact 宽度（iPhone）自然撑满、行为与不包裹完全一致；
//  regular 宽度（iPad 全屏）内容列限宽居中，两侧留白透出全局背景色。
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// 全局自适应布局常量（集中管理，禁止在业务视图里散落魔法数字）
enum HoloAdaptiveLayout {

    /// regular 宽度下内容列的最大宽度。
    /// iPad 竖屏 768–834pt / 横屏 1024–1366pt，内容列恒定，
    /// 横竖屏切换只改变两侧留白、不触发内容重排。
    static let contentColumnMaxWidth: CGFloat = 720

    /// 记忆长廊在 expanded 档的内容列宽度。长廊是通览型纸面（照片/卡片可拉伸），
    /// 720 在 11-13 寸横屏两侧留白过大（东林反馈「没平铺」），扩到 920；
    /// 竖屏 medium 档仍用 720 保持与手机一致的阅读栏。
    static let galleryColumnMaxWidth: CGFloat = 920

    /// 长廊章节排印的宽屏放大系数：iPad 阅读距离更远，章节头/注脚在 expanded 档
    /// 整体放大约 1.25 倍；iPhone 与 medium 档维持原设计字号。
    static func galleryTypeScale(forWindowWidth width: CGFloat?) -> CGFloat {
        isExpandedWidth(width) ? 1.25 : 1
    }

    /// 判断当前水平 size class 是否为 regular（iPad 全屏恒为 regular；iPhone 恒为 compact）
    static func isRegularWidth(_ sizeClass: UserInterfaceSizeClass?) -> Bool {
        sizeClass == .regular
    }

    // MARK: - 设备与壳层判定（纸本工作台 v3；纯决策，可单测）

    /// 当前设备是否为 iPad。与 size class 无关：iPad 分屏窄窗的 size class 会落到 compact，设备不变。
    static var isPadDevice: Bool {
        #if canImport(UIKit)
        return UIDevice.current.userInterfaceIdiom == .pad
        #else
        return false
        #endif
    }

    /// iPad 侧边栏壳层判定（单一事实源，ContentView 与 HomeView 共用同一口径）。
    /// iPad 设备恒 true——含 Split View 窄窗：size class 落到 compact 时若按宽度判定会误回 iPhone 路径，
    /// 壳层已是侧边栏而业务侧不认侧边栏目的地，点侧边栏就无反应；其余设备看 regular 宽度。iPhone 恒 false。
    static func usesSidebarShell(isPad: Bool, isRegularWidth: Bool) -> Bool {
        isPad || isRegularWidth
    }

    /// 弹层限宽（`holoSheetWidth`）是否生效：iPad 设备无论 size class 都限宽居中，
    /// 紧凑分屏下不退成全宽；iPhone / Mac 原生只在 regular 宽度生效。
    static func constrainsSheetWidth(isPad: Bool, isRegularWidth: Bool) -> Bool {
        isPad || isRegularWidth
    }

    // MARK: - v2 宽度断点（docs/ipad-adaptation/v2-plan.md 阶段 1；
    // 2026-09-16 可用性改造升级为「内容宽」语义，见 plans/2026-09-16-Holo-iPad-完整可用性改造方案.md）

    /// expanded 档阈值 = 双栏就绪线（360 列表 + 440 详情 + 60 间隔与内边距），
    /// 与 `HoloLayoutPolicy.splitReadyWidth` 同值。
    /// ⚠️ 语义变更：2026-09-16 起本函数的输入必须是 `holoContentWidth`（主内容区实得宽，
    /// 已扣除侧边栏），禁止再传全窗口宽度——1024 窗口常驻侧边栏后仅 791.5，不得双栏。
    /// iPhone 路径不注入 contentWidth（nil）→ 恒 false，手机端零变化。
    /// 实测档位：11 寸横屏 1194 常驻（969.5）双栏；11 寸竖屏 834 抽屉全宽 → 紧凑双栏；
    /// 13 寸竖屏 1032 抽屉全宽 → 宽双栏；分屏窄窗 505 单列。
    static let expandedWidthThreshold: CGFloat = HoloLayoutPolicy.splitReadyWidth

    /// 侧边栏宽度（纸本工作台 v3；与 HoloLayoutPolicy 内的镜像常量必须同步修改）
    static let sidebarWidth: CGFloat = 224

    /// expanded 判定：主内容实得宽度足以双栏。
    /// 输入 nil（iPhone / 未注入）恒 false。
    static func isExpandedWidth(_ contentWidth: CGFloat?) -> Bool {
        guard let contentWidth else { return false }
        return contentWidth >= expandedWidthThreshold
    }

    /// 实时窗口宽度。仅供快捷键命令、总线处理等**非视图**代码在事件瞬间读取；
    /// 视图内一律用 `holoWindowWidth` 环境（旋转时自动刷新），避免读屏幕尺寸的
    /// static 值不触发 SwiftUI 重算的问题。
    static var currentWindowWidth: CGFloat? {
        #if canImport(UIKit)
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if let keyWindow = windowScene.windows.first(where: { $0.isKeyWindow }) {
                return keyWindow.bounds.width
            }
        }
        return nil
        #else
        return NSApp?.keyWindow?.frame.width
        #endif
    }
}

// MARK: - 窗口宽度环境

/// 窗口宽度环境键：由 ContentView 根部 GeometryReader 注入。
/// 旋转 / 窗口变化时所有读取环境的视图自动重算。
private struct HoloWindowWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

/// 主内容区实得宽度环境键：由 ContentView 的模块宿主区注入
/// （iPad = 窗口宽 − 侧边栏实占；iPhone 不注入）。
/// 业务模块的 expanded / 双栏 / 列数 / 字号档判定只允许读它；
/// `holoWindowWidth` 仅供外壳（侧边栏形态）与极少数全幅覆盖层使用。
private struct HoloContentWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    /// 当前窗口宽度（pt）。未注入（理论上不会发生）时为 nil，按最窄档处理。
    var holoWindowWidth: CGFloat? {
        get { self[HoloWindowWidthKey.self] }
        set { self[HoloWindowWidthKey.self] = newValue }
    }

    /// 主内容区实得宽度（pt）：业务模块布局只看它。
    /// nil = iPhone / 非模块宿主上下文 → 所有 expanded 判定恒 false（手机零变化）。
    /// sheet / fullScreenCover 继承呈现方的值，弹层内的档位与宿主一致。
    var holoContentWidth: CGFloat? {
        get { self[HoloContentWidthKey.self] }
        set { self[HoloContentWidthKey.self] = newValue }
    }
}

// MARK: - 侧边栏形态环境（2026-12-25）

/// 侧边栏形态环境键：由 ContentView 壳层注入 iPad 当前的侧边栏形态。
/// iPhone、Mac 与非壳层宿主不注入（nil = 左侧没有常驻侧边栏）。
private struct HoloSidebarVisibilityKey: EnvironmentKey {
    static let defaultValue: HoloLayoutPolicy.SidebarVisibility? = nil
}

extension EnvironmentValues {
    /// iPad 侧边栏当前形态（常驻 / 图标条 / 抽屉）；nil = 非侧边栏壳层
    var holoSidebarVisibility: HoloLayoutPolicy.SidebarVisibility? {
        get { self[HoloSidebarVisibilityKey.self] }
        set { self[HoloSidebarVisibilityKey.self] = newValue }
    }
}

extension HoloAdaptiveLayout {
    /// 模块根页头的「返回 Holo」是否与左侧常驻侧边栏重复。
    /// 只有常驻全宽侧栏（图标带文字，看得出「今天」在哪）才算重复；
    /// 图标条（只有图标）与抽屉（不常驻）保留页内返回钮。纯决策，供单测对账。
    static func rootBackButtonIsRedundant(sidebarVisibility: HoloLayoutPolicy.SidebarVisibility?) -> Bool {
        sidebarVisibility == .persistent
    }
}

/// 三档宽度档位：compact（手机）/ medium（iPad 窄形态与竖屏）/ expanded（双栏就绪）
/// 2026-09-16 起 width 参数应传 `holoContentWidth`（主内容实得宽）。
enum HoloWidthTier {
    case compact
    case medium
    case expanded

    init(width: CGFloat?, isRegular: Bool) {
        if HoloAdaptiveLayout.isExpandedWidth(width) {
            self = .expanded
        } else if isRegular {
            self = .medium
        } else {
            self = .compact
        }
    }
}

/// 限宽居中容器：iPad 上内容像「报纸栏目」居中，两侧留白显示全局背景。
struct ContentColumnContainer<Content: View>: View {

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// 内容列最大宽度，默认全局常量；个别模块需要更宽时在调用处覆盖
    private let maxWidth: CGFloat
    private let content: () -> Content

    init(
        maxWidth: CGFloat = HoloAdaptiveLayout.contentColumnMaxWidth,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.maxWidth = maxWidth
        self.content = content
    }

    var body: some View {
        if HoloAdaptiveLayout.isRegularWidth(horizontalSizeClass) {
            content()
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
        } else {
            content()
        }
    }
}

// MARK: - 便捷用法

/// 限宽修饰器：regular 宽度下内容限宽居中。
/// paintsBackground=true 时自带全幅背景衬底（覆盖层/弹层没有外层背景可依赖，
/// 两侧留白须自己画，否则露出系统底色）。
/// paintsBackground=false 时只做限宽居中——模块容器已有全屏背景时用这档，
/// 避免内嵌 ignoresSafeArea 的背景层与外层 safeAreaInset（吸底 Tab 栏）互相干扰，
/// 导致 Tab 栏宽度提议也被限到列宽。
struct HoloContentColumnModifier: ViewModifier {

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let maxWidth: CGFloat
    let paintsBackground: Bool

    func body(content: Content) -> some View {
        if HoloAdaptiveLayout.isRegularWidth(horizontalSizeClass) {
            if paintsBackground {
                ZStack {
                    Color.holoBackground.ignoresSafeArea()
                    content
                        .frame(maxWidth: maxWidth)
                }
            } else {
                content
                    .frame(maxWidth: maxWidth)
                    .frame(maxWidth: .infinity)
            }
        } else {
            content
        }
    }
}

extension View {

    /// 把内容包进限宽居中容器：iPhone 无感（自然撑满），iPad 内容列居中、
    /// 两侧画全幅背景。骨架层（ContentView 三 tab）与全屏覆盖层内容统一用它。
    func holoContentColumn(maxWidth: CGFloat = HoloAdaptiveLayout.contentColumnMaxWidth,
                           paintsBackground: Bool = true) -> some View {
        modifier(HoloContentColumnModifier(maxWidth: maxWidth, paintsBackground: paintsBackground))
    }

    /// 通宵冲刺 2026-09-08：iPad 弹层宽度政策（v2 计划阶段 3 欠账）。
    /// iPad 上 .sheet 的呈现宽度跟随内容理想宽度，给表单内容套上限即可得到
    /// 居中的合理宽度弹窗；iPad 紧凑分屏（size class 落到 compact）同样限宽，不退成全宽。
    /// iPhone（compact）sheet 恒全宽，此修饰器无感。
    /// - form：常规表单（记账/筛选/确认类），560pt
    /// - wide：宽内容（图表/对照/编辑类），720pt
    func holoSheetWidth(_ kind: HoloSheetWidthKind = .form) -> some View {
        modifier(HoloSheetWidthModifier(kind: kind))
    }

    #if canImport(UIKit)
    /// 通宵冲刺 2026-09-08：宽屏 hover 反馈（触控板/妙控键盘指针）。
    /// iPhone/无指针环境无任何效果；仅在 regular 宽度挂载，保证手机端零变化。
    func holoHover(_ style: HoverEffect = .highlight) -> some View {
        modifier(HoloHoverModifier(style: style))
    }
    #else
    /// macOS：指针悬停微高亮反馈（克制暖墨 5% 叠层 + HoloAnimation.quick，尊重减少动态效果）
    func holoHover(_ style: AnyObject? = nil) -> some View {
        modifier(HoloMacHoverModifier())
    }
    #endif
}

// MARK: - 弹层宽度政策（v2 阶段 3）

enum HoloSheetWidthKind {
    /// 常规表单：记账、筛选、确认类
    case form
    /// 宽内容：图表、对照列表、富文本
    case wide
    /// 自定义宽度（pt）
    case custom(CGFloat)

    var maxWidth: CGFloat {
        switch self {
        case .form: return 560
        case .wide: return 720
        case .custom(let w): return w
        }
    }
}

struct HoloSheetWidthModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let kind: HoloSheetWidthKind

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .frame(
                minWidth: min(kind.maxWidth, 480),
                idealWidth: kind.maxWidth,
                maxWidth: kind.maxWidth
            )
            .frame(maxWidth: .infinity)
        #else
        // 用「设备 + size class」而非窗口宽度门控：iPhone 横屏宽度可达 932pt 也必须零变化。
        // iPad 在紧凑分屏下 size class 落到 compact，但仍是 iPad——限宽照常生效，不退成全宽。
        if HoloAdaptiveLayout.constrainsSheetWidth(
            isPad: HoloAdaptiveLayout.isPadDevice,
            isRegularWidth: HoloAdaptiveLayout.isRegularWidth(horizontalSizeClass)
        ) {
            content
                .frame(maxWidth: kind.maxWidth)
                .frame(maxWidth: .infinity)
        } else {
            content
        }
        #endif
    }
}

// MARK: - hover 反馈基建（通宵冲刺 E 轮铺量用）

#if canImport(UIKit)
struct HoloHoverModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let style: HoverEffect

    func body(content: Content) -> some View {
        if HoloAdaptiveLayout.isRegularWidth(horizontalSizeClass) {
            content.hoverEffect(style)
        } else {
            content
        }
    }
}
#else
struct HoloMacHoverModifier: ViewModifier {
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                    .fill(Color.holoAlmanacInk.opacity(isHovering ? 0.05 : 0))
                    .allowsHitTesting(false)
            }
            .animation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion), value: isHovering)
            .onHover { hovering in
                isHovering = hovering
            }
    }
}
#endif

// MARK: - 列表-详情双栏容器（2026-09-16 可用性改造重写）

/// 双栏容器：由 `holoContentWidth`（主内容实得宽）决定单/双栏，
/// 不再看全窗口宽度；双栏时列表栏按 `HoloLayoutPolicy.masterColumnWidth`
/// 定宽（360–520pt 钳制），详情栏弹性撑满剩余。
/// 窄档（含 iPhone 的 nil）只渲染列表，详情交互语义由调用方分流（sheet / 全屏）。
struct HoloListDetailSplit<Master: View, Detail: View>: View {
    @Environment(\.holoContentWidth) private var contentWidth

    var separator: Bool = true
    /// 列表栏宽度策略：普通列表用 `HoloLayoutPolicy.masterColumnWidth`（默认）；
    /// 画布型页面（月历）传 `canvasMasterColumnWidth` 让画布铺得更开。
    var masterWidth: (CGFloat) -> CGFloat = HoloLayoutPolicy.masterColumnWidth(forSplitWidth:)
    @ViewBuilder var master: () -> Master
    @ViewBuilder var detail: () -> Detail

    init(separator: Bool = true,
         masterWidth: @escaping (CGFloat) -> CGFloat = HoloLayoutPolicy.masterColumnWidth(forSplitWidth:),
         @ViewBuilder master: @escaping () -> Master,
         @ViewBuilder detail: @escaping () -> Detail) {
        self.separator = separator
        self.masterWidth = masterWidth
        self.master = master
        self.detail = detail
    }

    var body: some View {
        if let contentWidth, HoloLayoutPolicy.isSplitReady(contentWidth: contentWidth) {
            HStack(spacing: 0) {
                master()
                    .frame(width: masterWidth(contentWidth))
                if separator {
                    Rectangle()
                        .fill(Color.holoBorder.opacity(0.4))
                        .frame(width: 0.5)
                }
                detail()
                    .frame(maxWidth: .infinity)
            }
        } else {
            master()
        }
    }
}

// MARK: - 宽屏排印分档（长廊 1.25x 的通用化，健康/目标等复用）

extension HoloAdaptiveLayout {

    /// 通用宽屏排印放大系数：与长廊同规则（expanded ×1.25）。
    /// 阅读距离更远的大屏统一提字号，iPhone 与竖屏 medium 档维持原设计。
    static func wideTypeScale(forWindowWidth width: CGFloat?) -> CGFloat {
        galleryTypeScale(forWindowWidth: width)
    }
}

// MARK: - Mac 宽窗口「服帖」布局（2026-12-10）

extension HoloAdaptiveLayout {
    /// 看板/列表类页面的内容列上限（macOS 与 iPad 共用）。取代手机阅读栏的 720
    /// （iPad 11 寸横屏扣掉常驻侧栏还有 985pt，720 会让两侧各空 130pt，图表被压窄）。
    /// 2026-12-15 由 1160 调到 1280：常用窗口（内容区 ≤1280pt）里内容左缘与模块顶栏页签同为 20pt，
    /// 不再比顶栏、账本、任务等满宽页多缩进一截；只在更大的窗口才居中留边。
    /// iPhone 仍走 720 阅读栏（`holoDashboardColumn` 内按设备分流）。
    static let macDashboardColumnMaxWidth: CGFloat = 1280

    /// 看板类页面在当前设备上是否用宽列：macOS 与 iPad 用宽列，iPhone 用阅读栏。
    static var usesWideDashboardColumn: Bool {
        #if os(macOS)
        return true
        #else
        return isPadDevice
        #endif
    }

    /// 宽屏左右并排所需的最小内容宽（macOS 与 iPad 共用）。
    /// 放在非泛型的枚举上，`HoloAdaptiveTwoColumn` / `HoloAdaptivePairedColumns` 都从这里取，
    /// 保证「并排 / 堆叠」是同一条线。
    static let twoColumnMinimumWidth: CGFloat = 880
}

extension View {
    /// 看板型页面的内容列：macOS / iPad 用宽列（服帖），iPhone 仍用 720 阅读栏，行为不变。
    func holoDashboardColumn(paintsBackground: Bool = false) -> some View {
        if HoloAdaptiveLayout.usesWideDashboardColumn {
            return holoContentColumn(maxWidth: HoloAdaptiveLayout.macDashboardColumnMaxWidth,
                                     paintsBackground: paintsBackground)
        }
        return holoContentColumn(paintsBackground: paintsBackground)
    }
}

/// 宽窗口双栏、窄窗口回退单栏：实际给到的内容宽 ≥ 880pt 时左右并排，否则上下堆叠。
/// macOS 与 iPad 共用（2026-12-22 起）：iPad 11 寸横屏扣掉常驻侧栏与页边距约 945pt → 并排；
/// 竖屏 834 − 页边距 ≈ 794pt、mini 横屏 ≈ 868pt → 堆叠。手机恒堆叠，与不包裹时一致。
struct HoloAdaptiveTwoColumn<Left: View, Right: View>: View {
    /// 并排所需最小宽度；低于它退回单栏
    static var minimumWidth: CGFloat { HoloAdaptiveLayout.twoColumnMinimumWidth }

    private let spacing: CGFloat
    private let left: Left
    private let right: Right

    init(spacing: CGFloat = 36,
         @ViewBuilder left: () -> Left,
         @ViewBuilder right: () -> Right) {
        self.spacing = spacing
        self.left = left()
        self.right = right()
    }

    var body: some View {
        HoloAdaptiveTwoColumnLayout(spacing: spacing, minimumWidth: Self.minimumWidth) {
            left
            right
        }
    }
}

/// 按「实际给到的宽度」决定并排或堆叠（不看子视图理想宽度——长文案的理想宽度会误判成放不下）。
private struct HoloAdaptiveTwoColumnLayout: Layout {
    let spacing: CGFloat
    let minimumWidth: CGFloat

    private func sizes(width: CGFloat, subviews: Subviews) -> (columns: Bool, heights: [CGFloat]) {
        let columns = width >= minimumWidth && subviews.count == 2
        let childWidth = columns ? (width - spacing) / 2 : width
        let heights = subviews.map {
            $0.sizeThatFits(ProposedViewSize(width: childWidth, height: nil)).height
        }
        return (columns, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimumWidth
        let (columns, heights) = sizes(width: width, subviews: subviews)
        let height = columns
            ? (heights.max() ?? 0)
            : heights.reduce(0, +) + spacing * CGFloat(max(heights.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (columns, heights) = sizes(width: bounds.width, subviews: subviews)
        let childWidth = columns ? (bounds.width - spacing) / 2 : bounds.width
        var y = bounds.minY
        for (index, subview) in subviews.enumerated() {
            let x = columns ? bounds.minX + CGFloat(index) * (childWidth + spacing) : bounds.minX
            let originY = columns ? bounds.minY : y
            subview.place(at: CGPoint(x: x, y: originY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: childWidth, height: heights[index]))
            if !columns { y += heights[index] + spacing }
        }
    }
}

// MARK: - 宽屏交错配对（2026-12-25）

/// 「交错配对」双栏：子视图按书写顺序给出；宽屏（≥880pt）时第 1、3、5 张落左栏、第 2、4、6 张落右栏，
/// 两栏各自从上往下堆叠；窄屏退回单栏时严格保持书写顺序。
/// 用在「宽屏左右配对」与「窄屏阅读顺序」不一样的看板（任务统计）：宽屏配对与 Mac 一致
/// （左：趋势 / 时刻 / 事项，右：节奏 / 清单 / 计划），窄屏即 1→2→3→4→5→6，与手机顺序一致。
/// `HoloAdaptiveTwoColumn` 做不到这一点——它的窄屏顺序固定是「左栏整列 → 右栏整列」。
struct HoloAdaptivePairedColumns<Content: View>: View {
    private let spacing: CGFloat
    private let content: () -> Content

    init(spacing: CGFloat = HoloSpacing.lg, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        HoloAdaptivePairedColumnsLayout(spacing: spacing, minimumWidth: HoloAdaptiveLayout.twoColumnMinimumWidth) {
            content()
        }
    }
}

/// 宽屏按「序号奇偶」分左右两栏（奇数序号 = 左），窄屏单栏顺排；并排阈值与 `HoloAdaptiveTwoColumn` 同源。
struct HoloAdaptivePairedColumnsLayout: Layout {
    let spacing: CGFloat
    let minimumWidth: CGFloat

    /// 第 index 个子视图落在哪一栏（0 = 左 / 1 = 右）；单栏时全部同栏顺排。纯决策，供单测对账。
    static func columnIndex(of index: Int, isPaired: Bool) -> Int {
        isPaired ? index % 2 : 0
    }

    private func isPaired(width: CGFloat, count: Int) -> Bool {
        width >= minimumWidth && count > 1
    }

    private func childWidth(for width: CGFloat, count: Int) -> CGFloat {
        isPaired(width: width, count: count) ? (width - spacing) / 2 : width
    }

    private func heights(of subviews: Subviews, childWidth: CGFloat) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: childWidth, height: nil)).height }
    }

    /// 各栏内容总高（栏内卡片之间留 spacing）；单栏时全部落在左栏
    private func columnHeights(_ heights: [CGFloat], isPaired: Bool) -> (left: CGFloat, right: CGFloat) {
        var sums: [CGFloat] = [0, 0]
        var counts: [Int] = [0, 0]
        for (index, height) in heights.enumerated() {
            let column = Self.columnIndex(of: index, isPaired: isPaired)
            sums[column] += height
            counts[column] += 1
        }
        func stackHeight(_ column: Int) -> CGFloat {
            counts[column] > 0 ? sums[column] + spacing * CGFloat(counts[column] - 1) : 0
        }
        return (stackHeight(0), stackHeight(1))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimumWidth
        let paired = isPaired(width: width, count: subviews.count)
        let heights = heights(of: subviews, childWidth: childWidth(for: width, count: subviews.count))
        let columns = columnHeights(heights, isPaired: paired)
        let height = paired ? max(columns.left, columns.right) : columns.left
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let paired = isPaired(width: bounds.width, count: subviews.count)
        let width = childWidth(for: bounds.width, count: subviews.count)
        let heights = heights(of: subviews, childWidth: width)
        var nextY: [CGFloat] = [bounds.minY, bounds.minY]
        for (index, subview) in subviews.enumerated() {
            let column = Self.columnIndex(of: index, isPaired: paired)
            let x = paired && column == 1 ? bounds.minX + width + spacing : bounds.minX
            subview.place(at: CGPoint(x: x, y: nextY[column]), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: heights[index]))
            nextY[column] += heights[index] + spacing
        }
    }
}
