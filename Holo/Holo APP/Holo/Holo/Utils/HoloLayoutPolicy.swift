//
//  HoloLayoutPolicy.swift
//  Holo
//
//  iPadOS 完整适配（纸本工作台 v3 · docs/_common/plans/2026-12-03-Holo-iPadOS完整适配方案.md）
//  布局决策纯逻辑层：只做数值决策、不碰 SwiftUI，供单测与外壳共用。
//
//  三层宽度契约：
//  - windowWidth  场景窗口宽，只有外壳（ContentView）用它决定侧边栏形态；
//  - contentWidth 主内容区实得宽（扣除常驻侧边栏与分隔线；竖屏抽屉形态为全宽），业务模块只看它；
//  - 各栏真实宽度  列表/详情各自的最小宽与分配，卡片网格、图表按本栏宽调整。
//
//  本文件必须保持零 SwiftUI / 零项目内符号依赖，standalone 单测直接编译本文件。
//

import Foundation

/// 布局决策纯函数集（输入输出可单测）
enum HoloLayoutPolicy {

    /// 侧边栏形态。rawValue 是壳层偏好落盘用的字符串（`ipad.sidebarVisibility`）。
    enum SidebarVisibility: String, Equatable {
        /// 常驻全宽（224pt，图标+文字；11"/13" 横屏默认）
        case persistent
        /// 收起为图标窄条（60pt，仅图标；横屏常驻态下 ⌘⌥S 收起 / 再按展开，选择落盘记住）
        case rail
        /// 收为左上角毛玻璃滑出抽屉（0pt 常驻占位；竖屏 834 / 1032 与分屏窄窗默认，把完整宽度还给内容）
        case drawer
    }

    // MARK: - 常量（单一事实源；业务视图禁止散落这些数字）

    /// 侧边栏默认常驻所需的最低窗口宽度。
    /// 分界线落在「竖屏最宽」与「横屏最窄」之间，四档响应只认这一条线：
    /// - 横屏常驻：11" 1194 / 13" 1366（mini 1133）；
    /// - 竖屏与分屏抽屉：13" 竖屏 1032 / 12.9" 竖屏 1024 / 11" 竖屏 834 / mini 744 / 分屏窄窗 505，
    ///   把完整宽度还给内容（13" 竖屏若常驻只剩 807.5，会落回单列；抽屉后 1032 全宽走宽双栏）。
    static let persistentSidebarMinWindowWidth: CGFloat = 1100

    /// Mac 桌面侧栏的自动折叠线：窗口窄于 1024pt 时收成图标条（`MacModuleRootView`）。
    /// 与上面 iPad 的常驻/抽屉分界线是两个决策——桌面没有浮层抽屉，不随 iPad 竖屏策略变动。
    static let macSidebarAutoRailBelowWindowWidth: CGFloat = 1024

    /// 侧边栏收起窄条宽度（图标 20pt + 触控目标 ≥44pt）
    static let sidebarRailWidth: CGFloat = 60

    /// 双栏就绪线：820pt（覆盖 11" 竖屏抽屉全宽 834pt → 325 列表 + 509 详情、
    /// 13" 竖屏抽屉全宽 1032pt → 454 列表 + 578 详情，
    /// 以及 11" 横屏常驻侧边栏后 969.5pt；500pt 分屏窄窗单列；iPhone nil 恒 false）。
    static let splitReadyWidth: CGFloat = 820

    /// 宽双栏与紧凑双栏分界线（≥940 走宽双栏比例，820–939 走竖屏紧凑双栏比例）
    static let wideSplitThreshold: CGFloat = 940

    /// 宽双栏列表栏（master）最小/最大宽
    static let masterColumnMinWidth: CGFloat = 360
    static let masterColumnMaxWidth: CGFloat = 480

    /// 竖屏紧凑双栏列表栏（master）最小/最大宽
    static let compactMasterMinWidth: CGFloat = 300
    static let compactMasterMaxWidth: CGFloat = 360

    /// 详情栏（detail）最小宽
    static let detailColumnMinWidth: CGFloat = 440

    // MARK: - 画布型页面的栏宽（月历 / 时间轴）

    /// 画布型页面（任务月历）的列表栏：画布要铺开看，比普通列表栏更宽。
    /// 按 54% 起算，钳在 [480, 640]，并至少给右栏留 `canvasDetailMinWidth`。
    /// 实测档位：11 寸横屏 969.5 → 523 + 446.5（原 426.6 + 542.9，月格每格只有 60pt）；
    /// 13 寸横屏 1141.5 → 616.4 + 525.1；13 寸竖屏 1032 → 557.3 + 474.7；
    /// 11 寸竖屏 834 → 474 + 360（先保右栏）；不足双栏线时返回整宽（单栏）。
    static let canvasMasterMinWidth: CGFloat = 480
    static let canvasMasterMaxWidth: CGFloat = 640
    static let canvasDetailMinWidth: CGFloat = 360

    static func canvasMasterColumnWidth(forSplitWidth width: CGFloat) -> CGFloat {
        guard isSplitReady(contentWidth: width) else { return width }
        return min(max(width * 0.54, canvasMasterMinWidth), canvasMasterMaxWidth, width - canvasDetailMinWidth)
    }

    // MARK: - 侧边栏决策

    /// 窗口是否宽到默认常驻侧边栏（≥1100pt）
    static func prefersPersistentSidebar(windowWidth: CGFloat) -> Bool {
        windowWidth >= persistentSidebarMinWindowWidth
    }

    /// 给定窗口宽的默认侧边栏形态：横屏（11"/13"）常驻，竖屏（11"/13"）与分屏窄窗收为浮层抽屉释放全宽
    static func defaultSidebarVisibility(windowWidth: CGFloat) -> SidebarVisibility {
        prefersPersistentSidebar(windowWidth: windowWidth) ? .persistent : .drawer
    }

    // MARK: - 内容宽度推导

    /// 给定窗口宽与侧边栏形态，主内容区实得宽度。
    /// 常驻/窄条扣除侧栏与 0.5pt 分隔线；抽屉形态与无侧栏不占用主内容宽度。
    static func contentWidth(windowWidth: CGFloat, sidebar: SidebarVisibility?) -> CGFloat {
        guard let sidebar else { return windowWidth }
        switch sidebar {
        case .persistent:
            return windowWidth - HoloAdaptiveLayoutSidebarWidth - 0.5
        case .rail:
            return windowWidth - sidebarRailWidth - 0.5
        case .drawer:
            return windowWidth
        }
    }

    // MARK: - 双栏分配

    /// 主内容实得宽是否足以双栏（expanded 判定的单一事实源）。
    static func isSplitReady(contentWidth: CGFloat?) -> Bool {
        guard let contentWidth else { return false }
        return contentWidth >= splitReadyWidth
    }

    /// 双栏下列表栏宽度：
    /// - 宽双栏（≥940）：按 0.44 比例起算，钳制在 [360, 480]；
    /// - 竖屏紧凑双栏（820–939）：按 0.39 比例起算，钳制在 [300, 360]（834pt → 325.26 + 508.74）。
    static func masterColumnWidth(forSplitWidth width: CGFloat) -> CGFloat {
        if width >= wideSplitThreshold {
            return min(max(width * 0.44, masterColumnMinWidth), masterColumnMaxWidth)
        } else {
            return min(max(width * 0.39, compactMasterMinWidth), compactMasterMaxWidth)
        }
    }

    /// 双栏下详情栏宽度（用于布局断言，渲染时详情栏直接弹性撑满）
    static func detailColumnWidth(forSplitWidth width: CGFloat) -> CGFloat {
        width - masterColumnWidth(forSplitWidth: width)
    }
}

/// 侧边栏常驻宽度常量。真实定义在 `HoloAdaptiveLayout.sidebarWidth`（SwiftUI 层）；
/// 本文件为保持零 SwiftUI 依赖，此处按同一数值复制并在单测中与业务常量对账。
/// 修改任一处必须同步另一处。
let HoloAdaptiveLayoutSidebarWidth: CGFloat = 224
