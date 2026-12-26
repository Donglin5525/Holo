//
//  DesignSystem.swift
//  Holo
//
//  设计系统 - 包含颜色、字体、间距等设计规范
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

#if canImport(UIKit)
/// 双模式色构造的参数类型：iOS 为 UIColor，macOS 为 NSColor（RGB 分量语义一致）
typealias HoloDynamicColor = UIColor
#else
typealias HoloDynamicColor = NSColor
#endif

// MARK: - macOS 兼容的 iOS 专属视图修饰符（空实现）

#if !canImport(UIKit)
/// macOS 空实现占位枚举：让 iOS 专属修饰符的调用点在 macOS 原样编译（成员查找可解析）。
/// 桌面端这些修饰符语义不成立（无软键盘/无导航栏标题模式），统一恒等透传。
enum HoloMacKeyboardTypeCompat { case URL, decimalPad, numberPad, emailAddress, phonePad, asciiCapable, `default` }
enum HoloMacTextAutocapitalizationCompat { case never, words, sentences, characters }
enum HoloMacNavTitleModeCompat { case automatic, inline, large }

extension View {
    func keyboardType(_ type: HoloMacKeyboardTypeCompat) -> some View { self }
    func textInputAutocapitalization(_ mode: HoloMacTextAutocapitalizationCompat) -> some View { self }
    func autocapitalization(_ mode: HoloMacTextAutocapitalizationCompat) -> some View { self }
    func navigationBarTitleDisplayMode(_ mode: HoloMacNavTitleModeCompat) -> some View { self }
    func navigationBarHidden(_ hidden: Bool) -> some View { self }
    func listRowSpacing(_ spacing: CGFloat?) -> some View { self }
}
#endif

// MARK: - 跨平台系统底色（统一收口至 Holo 去雾令牌，禁止透出 iOS 深色系统灰）

extension Color {
    /// 统一映射到 Holo 工具卡片底（浅白 / 深炭 #18181B）
    static var holoSecondaryGroupedBackground: Color { .holoToolSurface }

    /// 统一映射到 Holo 次级内嵌底（浅暖 / 深炭 #222226）
    static var holoTertiaryGroupedBackground: Color { .holoToolInset }

    /// 统一映射到 Holo 次级内嵌底（浅暖 / 深炭 #222226）
    static var holoSystemGray6: Color { .holoToolInset }

    /// 统一映射到 Holo 工具主底（浅米白 / 深黑 #0E0E10）
    static var holoSystemBackground: Color { .holoToolBackground }
}

// MARK: - 跨平台屏幕宽度

/// iOS 主屏宽度；macOS 取主屏可见区域宽度（个别卡片排版测量用）
func holoScreenWidth() -> CGFloat {
    #if canImport(UIKit)
    return UIScreen.main.bounds.width
    #else
    if let screen = NSScreen.main {
        return screen.visibleFrame.width
    }
    return 1280
    #endif
}

/// iOS 主屏高度；macOS 取主屏可见区域高度（个别卡片排版测量用）
func holoScreenHeight() -> CGFloat {
    #if canImport(UIKit)
    return UIScreen.main.bounds.height
    #else
    if let screen = NSScreen.main {
        return screen.visibleFrame.height
    }
    return 800
    #endif
}

// MARK: - 跨平台导航工具栏位

/// iOS 的导航栏左右位在 macOS 无直接对应。
/// macOS 注意（2026-10-27 实测）：.navigation 位在 sheet 的 toolbar 里不渲染
/// ToolbarItem——设置中心/转任务/主题确认等页左上按钮曾全部隐形。
/// .cancellationAction 是 macOS sheet 左上按钮的标准位，语义（关闭/返回）一致。
#if canImport(UIKit)
enum HoloToolbarPlacement {
    static let navLeading: ToolbarItemPlacement = .navigationBarLeading
    static let navTrailing: ToolbarItemPlacement = .navigationBarTrailing
    static let topBarLeading: ToolbarItemPlacement = .topBarLeading
    static let topBarTrailing: ToolbarItemPlacement = .topBarTrailing
}
#else
enum HoloToolbarPlacement {
    static let navLeading: ToolbarItemPlacement = .cancellationAction
    static let navTrailing: ToolbarItemPlacement = .primaryAction
    static let topBarLeading: ToolbarItemPlacement = .cancellationAction
    static let topBarTrailing: ToolbarItemPlacement = .primaryAction
}
#endif

// MARK: - 颜色系统

/// Holo 应用颜色系统
/// 基于 Figma 设计稿定义的品牌色和功能性颜色
extension Color {

    // MARK: - 品牌主色 (Primary Orange)
    /// 主色调 - 用于强调元素和主要交互
    static let holoPrimary = Color(red: 244/255, green: 109/255, blue: 56/255)  // #F46D38
    static let holoPrimaryLight = Color(red: 254/255, green: 215/255, blue: 170/255)  // #FED7AA
    static let holoPrimaryDark = Color(red: 234/255, green: 88/255, blue: 12/255)  // #EA580C

    // MARK: - 双模式徽标色 (支持 Dark Mode)
    /// 徽标/彩条类前景色：亮暗各一版，底色统一用自身低透明（两种模式都自然）。
    /// 禁止再手写「浅底 Color(red:) + 深字」的单模式组合——深色模式下不可读。
    /// 收藏星标金
    static let holoStarTint = Color.holoDynamic(light: HoloDynamicColor(red: 0.71, green: 0.33, blue: 0.04, alpha: 1),
                                                dark: HoloDynamicColor(red: 0.98, green: 0.75, blue: 0.15, alpha: 1))
    /// 追问徽标蓝
    static let holoFollowUpTint = Color.holoDynamic(light: HoloDynamicColor(red: 0.11, green: 0.31, blue: 0.85, alpha: 1),
                                                    dark: HoloDynamicColor(red: 0.58, green: 0.77, blue: 0.99, alpha: 1))
    /// 追问血统紫
    static let holoLineageTint = Color.holoDynamic(light: HoloDynamicColor(red: 0.36, green: 0.22, blue: 0.71, alpha: 1),
                                                   dark: HoloDynamicColor(red: 0.77, green: 0.71, blue: 0.99, alpha: 1))
    /// 想法「不参与 AI」盾牌淡金（2026-10-21 标签级 AI 排除：排除态标签/角标，亮=麦金 暗=亮金）
    static let holoAIShieldTint = Color.holoDynamic(light: HoloDynamicColor(red: 0.66, green: 0.45, blue: 0.24, alpha: 1),
                                                    dark: HoloDynamicColor(red: 0.91, green: 0.72, blue: 0.45, alpha: 1))

    /// 双模式色构造：语义色走 Asset Catalog，此工具用于少量品牌衍生色。
    nonisolated static func holoDynamic(light: HoloDynamicColor, dark: HoloDynamicColor) -> Color {
        #if canImport(UIKit)
        Color(UIColor { trait in
            trait.userInterfaceStyle == .dark ? dark : light
        })
        #else
        Color(NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? dark : light
        })
        #endif
    }
    
    // MARK: - 背景色 (支持 Dark Mode)
    /// 主背景色 - 米白色调 / 深色模式
    static let holoBackground = Color("Background")
    /// 卡片背景色
    static let holoCardBackground = Color("CardBackground")
    /// 嵌套卡片背景色：用于已经位于卡片容器内的次级信息块，避免深色模式下与父卡片融为一体
    static let holoNestedCardBackground = Color("NestedCardBackground")
    /// 册页纸色 - 记忆长廊日回放底色（米白纸感 / 暗纸）
    static let holoPaper = Color.holoDynamic(light: HoloDynamicColor(red: 0.980, green: 0.973, blue: 0.949, alpha: 1),
                                             dark: HoloDynamicColor(red: 0.106, green: 0.098, blue: 0.086, alpha: 1))
    /// 印章红棕 - 册页风照片计数印章
    static let holoSealRed = Color.holoDynamic(light: HoloDynamicColor(red: 0.702, green: 0.275, blue: 0.235, alpha: 1),
                                               dark: HoloDynamicColor(red: 0.780, green: 0.360, blue: 0.320, alpha: 1))
    
    // MARK: - 文字颜色 (支持 Dark Mode)
    /// 主文字颜色 - 深灰色 / 浅色模式
    static let holoTextPrimary = Color("TextPrimary")
    /// 次要文字颜色 - 中灰色
    static let holoTextSecondary = Color("TextSecondary")
    /// 占位符文字
    static let holoTextPlaceholder = Color("TextPlaceholder")
    
    // MARK: - 功能性颜色（2026-11-21 去 AI 味：对齐图表 V4「纸本调性」，告别 Tailwind 原色，明暗双值）
    /// 成功状态 · 苔绿（= holoChart3）
    static let holoSuccess = v4(0x4E8C64, 0x7DBF92)
    /// 成功状态深色（渐变收尾用）
    static let holoSuccessDark = v4(0x3D7350, 0x6AAE80)
    /// 成功状态浅色背景
    static let holoSuccessLight = v4(0xE4EEE7, 0x23332A)
    /// 成功状态文字级苔绿（与 ToolSuccess 同值，纸底/内嵌底对比 ≥4.5:1）
    static let holoSuccessText = v4(0x3A6E4D, 0x86C399)
    /// 错误/支出状态 · 印泥红（= holoChart4）
    static let holoError = v4(0xB84A3E, 0xE57A6E)
    /// 错误状态深色（渐变收尾 + 危险按钮实底；两种模式下白字对比度均 ≥5:1，深色档禁止调浅）
    static let holoErrorDark = v4(0xA8432F, 0xB84A3E)
    /// 错误状态浅色背景
    static let holoErrorLight = v4(0xF5E3DF, 0x3A2522)
    /// 信息提示 · 墨蓝（= holoChart1）
    static let holoInfo = v4(0x40546B, 0x8FA8C4)
    /// 装饰紫 · 藕紫（= holoChart5）
    static let holoPurple = v4(0x93799F, 0xB9A0C6)
    /// AI 专属色 · 靛灰（= holoChart9）。刻意不用紫色：「紫色 + 星星」是行业通用的 AI 符号，会让 Holo 显得模板化
    static let holoAI = v4(0x5B6488, 0x9CA4C4)
    
    // MARK: - 图表颜色（视觉 V4「纸本调性」，2026-11-15 东林拍板）
    // 原型契约：docs/design-prototypes/Holo图表视觉V4-纸本调性.html
    // 从品牌橙与 #FDFCF8 纸底推导的降饱和语义色；同屏最多两种语义色，其余退石灰。
    // 分类色板前六色刻意不含绿：绿只表达流入 / 达成。

    private static func v4(_ light: UInt32, _ dark: UInt32) -> Color {
        func make(_ hex: UInt32) -> HoloDynamicColor {
            HoloDynamicColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                             green: CGFloat((hex >> 8) & 0xFF) / 255,
                             blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color.holoDynamic(light: make(light), dark: make(dark))
    }

    static let holoChart1  = v4(0x40546B, 0x8FA8C4)   // 墨蓝（存量 / 测量 / 分类 2）
    static let holoChart2  = v4(0xDB6A3A, 0xF08A5B)   // 赭橙（流出 / 支出 / 分类 1）
    static let holoChart3  = v4(0x4E8C64, 0x7DBF92)   // 苔绿（流入 / 收入 / 达成）
    static let holoChart4  = v4(0xB84A3E, 0xE57A6E)   // 印泥红
    static let holoChart5  = v4(0x93799F, 0xB9A0C6)   // 藕紫（分类 4）
    static let holoChart6  = v4(0x5E9C98, 0x86C2BE)   // 青瓷（分类 5）
    static let holoChart7  = v4(0xC2847A, 0xD9A39A)   // 砖粉（分类 6）
    static let holoChart8  = v4(0xCF9F45, 0xE2B866)   // 麦金（分类 3）
    static let holoChart9  = v4(0x5B6488, 0x9CA4C4)   // 靛灰
    static let holoChart10 = v4(0x4A8294, 0x82B6C6)   // 湖青
    static let holoChart11 = v4(0xB55B6E, 0xD98B9B)   // 暗玫
    static let holoChart12 = v4(0x7E9653, 0xA8C07A)   // 橄榄

    /// 流入 / 收入 / 达成 · 苔绿
    static let holoChartInflow = holoChart3
    /// 流出 / 支出 · 赭橙（品牌橙同族）
    static let holoChartOutflow = holoChart2
    /// 余额 / 存量 / 测量值 · 墨蓝
    static let holoChartInk = holoChart1
    /// 其余 / 上期 / 非主角 · 石灰
    static let holoChartStone = v4(0xBDB5A8, 0x7A746C)

    // MARK: - 年鉴（2026-11-21 记忆长廊年鉴卡 / 年鉴分享图）
    /// 年鉴墨色：月度条、每日刻度（浅底暖墨 / 深底米白）；轨道与没记用它的低透明度
    static let holoAlmanacInk = v4(0x2F2B26, 0xECE7DD)

    // MARK: - 纸感墨阶与细线（2026-12-02 精简 P0 通用底座；对齐 R5 色板）
    /// 深墨：页面大数字 / 选中页签 / 开关开启底 / 暖墨按钮底（亮 #1C1916，暗 #F5F1E8）
    static let holoInkDeep = v4(0x1C1916, 0xF5F1E8)
    /// 文字级次要墨：元信息、日期、说明、行值（亮 #78726A 对纸底 4.63:1；暗 #8F897E 对暗底 5.55:1）
    static let holoInkSoft = v4(0x78726A, 0x8F897E)
    /// 装饰级淡墨：仅用于非文字（占位点、虚线、停用图形）；文字禁用
    static let holoInkFaint = v4(0x9E978D, 0x7F796F)
    /// 常规发丝线（暖墨 14% / 暖白 13%）
    static let holoRule = holoDynamic(
        light: HoloDynamicColor(red: 47 / 255, green: 43 / 255, blue: 38 / 255, alpha: 0.14),
        dark: HoloDynamicColor(red: 236 / 255, green: 231 / 255, blue: 221 / 255, alpha: 0.13)
    )
    /// 强发丝线（暖墨 36% / 暖白 30%）：账号条上线、整行页签线、分段外框
    static let holoRuleStrong = holoDynamic(
        light: HoloDynamicColor(red: 47 / 255, green: 43 / 255, blue: 38 / 255, alpha: 0.36),
        dark: HoloDynamicColor(red: 236 / 255, green: 231 / 255, blue: 221 / 255, alpha: 0.30)
    )
    /// 暖纸色：抽屉、展开区、宽屏设置左栏选中底（亮 #F6F2E9，暗 #1F1D1A）
    static let holoPaperWarm = v4(0xF6F2E9, 0x1F1D1A)
    /// 骨架块底色（亮 #F6F2E9，暗 #262420）
    static let holoSkeletonFill = v4(0xF6F2E9, 0x262420)
    /// 纸感开关关闭态轨道（暖墨 24% / 暖白 22%）
    static let holoToggleTrackOff = holoDynamic(
        light: HoloDynamicColor(red: 47 / 255, green: 43 / 255, blue: 38 / 255, alpha: 0.24),
        dark: HoloDynamicColor(red: 236 / 255, green: 231 / 255, blue: 221 / 255, alpha: 0.22)
    )
    /// 纸感开关关闭态拇指（亮 #FFFFFF，暗 #CFC9BD）
    static let holoToggleThumbOff = v4(0xFFFFFF, 0xCFC9BD)
    /// 盈亏月相盘色：无论浅色或深色模式，月球暗面恒为深炭微光、亮面恒为暖银月白（避免深色模式下明暗面反转成黑月）
    static let holoMoonShadowBase = v4(0x2A2724, 0x201D1A)
    static let holoMoonShadowEdge = v4(0x3B4654, 0x2C3440)
    static let holoMoonLitHighlight = v4(0xFFFDF8, 0xFAF5EA)
    static let holoMoonLitBody = v4(0xF3EAD8, 0xE6DBC6)
    static let holoMoonLitRim = v4(0xDEC9A6, 0xCBB592)
    /// 分享图纸面：固定浅色，不随深色模式（与想法分享图同规则）
    static let holoAlmanacPaper = v4(0xF4EFE4, 0xF4EFE4)
    /// 分享图纸面上的墨色与次要文字（固定）
    static let holoAlmanacPaperInk = v4(0x1F1C17, 0x1F1C17)
    static let holoAlmanacPaperMuted = v4(0x7A7064, 0x7A7064)
    /// 分类色板（赭橙 / 墨蓝 / 麦金 / 藕紫 / 青瓷 / 砖粉）；「其余」恒用 holoChartStone
    static let holoChartCategoryPalette: [Color] = [
        .holoChart2, .holoChart1, .holoChart8,
        .holoChart5, .holoChart6, .holoChart7
    ]

    /// 预定义调色板（前六色即 V4 分类色板，不含流入绿，避免分类与收入语义撞色）
    private static let chartPalette: [Color] = [
        .holoChart2, .holoChart1, .holoChart8, .holoChart5,
        .holoChart6, .holoChart7, .holoChart10, .holoChart9,
        .holoChart4, .holoChart11, .holoChart12, .holoChart3
    ]

    /// 生成指定数量的图表颜色（12 色内用预定义调色板，超出用黄金角度补充）
    static func holoChartColors(count: Int) -> [Color] {
        guard count > 0 else { return [] }
        if count <= chartPalette.count {
            return Array(chartPalette.prefix(count))
        }
        // 超出 12 色时，用黄金角度生成补充色
        return chartPalette + (chartPalette.count..<count).map { i in
            let hue = (Double(i) * 137.508).truncatingRemainder(dividingBy: 360) / 360
            return Color(hue: hue, saturation: 0.7, brightness: 0.85)
        }
    }

    // MARK: - 热力图色阶（Heatmap）

    /// 数量热力图使用雾蓝；暖橙与旧冷蓝保留供兼容。
    enum HoloHeatmapPalette {
        case mist   // 数量热力图：独立于品牌橙的雾蓝色阶
        case warm   // 活跃热力图（记忆），从背景色渐变到品牌橙
        case cool   // 记录热力图（月历），从背景色渐变到信息蓝
    }

    /// 热力图指定等级（0=空档，1...5=由浅到深）的色值。
    /// Light/Dark Mode 使用独立色阶，避免深色界面出现亮白色块。
    /// 这里是全 App 热力图色阶的唯一来源，禁止在组件里硬编码 hex。
    static func holoHeatmapColor(level: Int, palette: HoloHeatmapPalette, colorScheme: ColorScheme) -> Color {
        Color(hex: holoHeatmapHex(level: level, palette: palette, colorScheme: colorScheme))
    }

    /// 格子与徽章共用的前景规则：从黑白中选择对比度较高者，避免深底黑字或浅底白字。
    static func holoHeatmapForeground(level: Int, palette: HoloHeatmapPalette, colorScheme: ColorScheme) -> Color {
        let color = HoloDynamicColor(holoHeatmapColor(level: level, palette: palette, colorScheme: colorScheme))
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let linear = [red, green, blue].map { value in
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        return luminance > 0.1791287847 ? .black : .white
    }

    private static func holoHeatmapHex(level: Int, palette: HoloHeatmapPalette, colorScheme: ColorScheme) -> String {
        switch palette {
        case .mist:
            // 与已选 HTML 雾蓝方案保持一致；浅色逐档加深，深色逐档提亮。
            switch colorScheme {
            case .dark:
                switch level {
                case 0: return "#363638"
                case 1: return "#385064"
                case 2: return "#496D8B"
                case 3: return "#5E8BB2"
                case 4: return "#73ABDA"
                default: return "#A5C9E8"
                }
            default:
                switch level {
                case 0: return "#F0F0ED"
                case 1: return "#D5E3F1"
                case 2: return "#A4C2DC"
                case 3: return "#75A0C5"
                case 4: return "#4980AC"
                default: return "#335F83"
                }
            }
        case .warm:
            // 活跃热力图：0=背景底色，1...5 由浅到深的暖橙
            // 注：L1 必须与 L0 背景不同——“1 条记录起即有色”是月历设计前提（见 CalendarHeatmap 注释），
            // 且 CalendarHeatmapDarkModeStandaloneTests 断言五级色阶互不相同。
            switch colorScheme {
            case .dark:
                switch level {
                case 0:      return "#302925"
                case 1:      return "#3D2D26"
                case 2:      return "#4A3028"
                case 3:      return "#663A2C"
                case 4:      return "#84462F"
                default:     return "#A95634"
                }
            default:
                switch level {
                case 0:      return "#F5F2ED"
                case 1:      return "#FAE2DA"
                case 2:      return "#FFD6C7"
                case 3:      return "#FFB499"
                case 4:      return "#FF9B7A"
                default:     return "#FF8C66"
                }
            }
        case .cool:
            // 记录热力图：0=空档，1...5 由浅到深的冷蓝
            switch colorScheme {
            case .dark:
                switch level {
                case 0:      return "#25282D"
                case 1:      return "#283342"
                case 2:      return "#2B4055"
                case 3:      return "#2F4E68"
                default:     return "#345D7C"
                }
            default:
                switch level {
                case 0:      return "#F6F8FB"
                case 1:      return "#EAF2FF"
                case 2:      return "#D9ECFF"
                case 3:      return "#CFE7F7"
                default:     return "#C8DDF8"
                }
            }
        }
    }

    
    // MARK: - 卡片/按钮背景 (支持 Dark Mode)
    /// 毛玻璃背景色
    static let holoGlassBackground = Color("GlassBackground")
    /// 边框颜色
    static let holoBorder = Color("Border")
    /// 分隔线颜色
    static let holoDivider = Color("Divider")
    
    // MARK: - 分类颜色（纸本双模，与 HoloEntityPalette 对齐）
    /// 餐饮 - 赭橙
    static let holoCategoryDining = HoloEntityPalette.terracotta.color
    /// 交通 - 苔绿
    static let holoCategoryTransport = HoloEntityPalette.moss.color
    /// 购物 - 砖粉
    static let holoCategoryShopping = HoloEntityPalette.brickPink.color
    /// 咖啡 - 赭橙
    static let holoCategoryCoffee = HoloEntityPalette.terracotta.color
    /// 日用 - 橄榄
    static let holoCategoryGrocery = HoloEntityPalette.olive.color
    /// 公用事业 - 湖青
    static let holoCategoryUtilities = HoloEntityPalette.lake.color
    /// 娱乐 - 暗玫
    static let holoCategoryEntertain = HoloEntityPalette.plumRose.color
    /// 居住 - 墨蓝
    static let holoCategoryHousing = HoloEntityPalette.inkBlue.color
    /// 工资 - 苔绿
    static let holoCategorySalary = HoloEntityPalette.moss.color
    /// 奖金 - 青瓷
    static let holoCategoryBonus = HoloEntityPalette.celadon.color
}

// MARK: - 实体精选双模配色盘（2026-12-04 东林拍板）

/// 全 App 统一的实体（记账分类 / 账户 / 财务项目 / 任务清单 / 纪念日 / 习惯）精选 12 色纸本双模调色盘。
/// - 数据库仍存储 `lightHex` 字符串（零 Schema 变更、CloudKit 兼容）。
/// - 渲染层通过 `HoloEntityPalette.color(forHex:)` 解析：命中精选 12 色时自动返回日间/夜间双值动态色；
///   用户手动选择的其他历史或自定义 hex 原样保留，绝不覆盖。
/// - 系统默认预置条目（老数据存旧 Tailwind 高饱和色）在 `resolved*Color` 中平滑映射到新双模色，用户手选色不动。
nonisolated enum HoloEntityPalette {

    struct Swatch: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let lightHex: String
        let darkHex: String
        let lightRGB: UInt32
        let darkRGB: UInt32

        var color: Color {
            func make(_ rgb: UInt32) -> HoloDynamicColor {
                HoloDynamicColor(
                    red: CGFloat((rgb >> 16) & 0xFF) / 255,
                    green: CGFloat((rgb >> 8) & 0xFF) / 255,
                    blue: CGFloat(rgb & 0xFF) / 255,
                    alpha: 1
                )
            }
            return Color.holoDynamic(light: make(lightRGB), dark: make(darkRGB))
        }
    }

    // 12 个精选纸本双模色（按色环自然过渡，零荧光紫 / 零芭比粉 / 零电光蓝）
    static let terracotta = Swatch(id: "terracotta", name: String(localized: "赭橙"), lightHex: "#D96838", darkHex: "#F08A5B", lightRGB: 0xD96838, darkRGB: 0xF08A5B)
    static let wheat      = Swatch(id: "wheat",      name: String(localized: "麦金"), lightHex: "#C48A28", darkHex: "#E4BA66", lightRGB: 0xC48A28, darkRGB: 0xE4BA66)
    static let moss       = Swatch(id: "moss",       name: String(localized: "苔绿"), lightHex: "#4A8B62", darkHex: "#7EC295", lightRGB: 0x4A8B62, darkRGB: 0x7EC295)
    static let olive      = Swatch(id: "olive",      name: String(localized: "橄榄"), lightHex: "#6E8744", darkHex: "#A4BF78", lightRGB: 0x6E8744, darkRGB: 0xA4BF78)
    static let celadon    = Swatch(id: "celadon",    name: String(localized: "青瓷"), lightHex: "#3F8884", darkHex: "#7AC0BB", lightRGB: 0x3F8884, darkRGB: 0x7AC0BB)
    static let lake       = Swatch(id: "lake",       name: String(localized: "湖青"), lightHex: "#3B7D96", darkHex: "#79B6CC", lightRGB: 0x3B7D96, darkRGB: 0x79B6CC)
    static let inkBlue    = Swatch(id: "inkBlue",    name: String(localized: "墨蓝"), lightHex: "#40546B", darkHex: "#8FA8C4", lightRGB: 0x40546B, darkRGB: 0x8FA8C4)
    static let indigoGray = Swatch(id: "indigoGray", name: String(localized: "靛灰"), lightHex: "#5B6488", darkHex: "#9CA4C4", lightRGB: 0x5B6488, darkRGB: 0x9CA4C4)
    static let vermilion  = Swatch(id: "vermilion",  name: String(localized: "印泥红"), lightHex: "#B84A3E", darkHex: "#E57A6E", lightRGB: 0xB84A3E, darkRGB: 0xE57A6E)
    static let brickPink  = Swatch(id: "brickPink",  name: String(localized: "砖粉"), lightHex: "#C46E66", darkHex: "#E39890", lightRGB: 0xC46E66, darkRGB: 0xE39890)
    static let plumRose   = Swatch(id: "plumRose",   name: String(localized: "暗玫"), lightHex: "#A5536B", darkHex: "#D6889D", lightRGB: 0xA5536B, darkRGB: 0xD6889D)
    static let warmStone  = Swatch(id: "warmStone",  name: String(localized: "暖石"), lightHex: "#7A756E", darkHex: "#A8A29A", lightRGB: 0x7A756E, darkRGB: 0xA8A29A)

    /// 供所有调色盘统一展示的 12 色有序数组
    static let swatches: [Swatch] = [
        terracotta, wheat, moss, olive, celadon, lake,
        inkBlue, indigoGray, vermilion, brickPink, plumRose, warmStone
    ]

    /// 落库用 hex 列表（日间色值作为持久化标识）
    static let presetHexes: [String] = swatches.map(\.lightHex)

    /// 按归一化 hex 索引精选色（兼容 lightHex 与 darkHex）
    private static let swatchByNormalizedHex: [String: Swatch] = {
        var map: [String: Swatch] = [:]
        for swatch in swatches {
            map[swatch.lightHex.uppercased()] = swatch
            map[swatch.darkHex.uppercased()] = swatch
        }
        return map
    }()

    /// 旧版系统默认记账分类 hex → 新双模纸本色 hex 映射（仅对 isDefault / isSystem 分类生效，绝不碰用户自建分类）
    private static let legacyDefaultCategoryHexMap: [String: String] = [
        "#13A4EC": terracotta.lightHex, // 餐饮
        "#10B981": moss.lightHex,       // 交通
        "#F97316": brickPink.lightHex,  // 购物
        "#EC4899": plumRose.lightHex,   // 娱乐
        "#6366F1": inkBlue.lightHex,    // 居住（去紫）
        "#F43F5E": vermilion.lightHex,  // 医疗
        "#06B6D4": lake.lightHex,       // 学习
        "#F59E0B": wheat.lightHex,      // 人情 / 余额调整
        "#64748B": warmStone.lightHex,  // 其他支出
        "#94A3B8": warmStone.lightHex,  // 系统内置分类
        "#3B82F6": inkBlue.lightHex,    // 投资理财
        "#22C55E": moss.lightHex,       // 工资收入
        "#EF4444": vermilion.lightHex,  // 人情来往
        "#A855F7": celadon.lightHex,    // 其他收入（去紫）
    ]

    static func normalizedHex(_ hex: String) -> String {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.isEmpty { return "" }
        return trimmed.hasPrefix("#") ? trimmed : "#\(trimmed)"
    }

    static func swatch(forHex hex: String) -> Swatch? {
        swatchByNormalizedHex[normalizedHex(hex)]
    }

    /// 通用解析：命中精选 12 色返回日夜双值动态色；未命中原样保留用户自定义色
    static func color(forHex hex: String) -> Color {
        if let swatch = swatch(forHex: hex) {
            return swatch.color
        }
        return Color(hex: hex)
    }

    /// 解析记账分类持久化 hex：仅当为系统/默认预置分类且仍为旧默认色时升级为新双模色
    static func resolvedCategoryHex(_ hex: String, isDefaultOrSystem: Bool) -> String {
        let normalized = normalizedHex(hex)
        if isDefaultOrSystem, let mapped = legacyDefaultCategoryHexMap[normalized] {
            return mapped
        }
        return hex
    }

    /// 解析记账分类渲染色
    static func resolvedCategoryColor(hex: String, isDefaultOrSystem: Bool) -> Color {
        color(forHex: resolvedCategoryHex(hex, isDefaultOrSystem: isDefaultOrSystem))
    }

    /// 解析按类型自带默认色的实体（账户 / 纪念日）：仅当色值等于该类型的旧默认色或新默认色时走新双模色，手选色原样不动
    static func resolvedTypedEntityColor(hex: String, defaultHex: String, legacyDefaultHex: String) -> Color {
        let normalized = normalizedHex(hex)
        if normalized.isEmpty || normalized == normalizedHex(defaultHex) || normalized == normalizedHex(legacyDefaultHex) {
            return color(forHex: defaultHex)
        }
        return color(forHex: hex)
    }

    /// 判断实体当前颜色是否仍为该类型的系统默认色（兼容新旧两代默认色）
    static func isDefaultColor(_ hex: String, defaultHex: String, legacyDefaultHex: String) -> Bool {
        let normalized = normalizedHex(hex)
        return normalized.isEmpty || normalized == normalizedHex(defaultHex) || normalized == normalizedHex(legacyDefaultHex)
    }
}

// MARK: - 字体系统

/// Holo 应用字体系统
/// 统一管理字体大小和样式
extension Font {
    /// 主角数字（2026-11-21 去 AI 味）：页面上唯一的大数字（余额、净资产、倒数日、统计总数）用系统 New York 衬线体，
    /// 取代圆体带来的「工具感」。只用于 ≥28pt 的主角数字；小数字、输入框、正文保持系统无衬线。字重统一 semibold。
    static func holoHeroNumber(size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .serif)
    }

    /// 刊物衬线体（2026-11-24 高审美双轨排印）：复用随包思源宋体（HoloNoteSerif），
    /// 用于首页模板问候/标题、每周回顾个人周刊、引言与空态短句；支持系统动态字体缩放。
    static func holoEditorialSerif(size: CGFloat, bold: Bool = false) -> Font {
        let name = bold ? "HoloNoteSerif-Bold" : "HoloNoteSerif-Regular"
        return .custom(name, size: size, relativeTo: size >= 24 ? .title2 : .body)
    }

    /// 固定字号的刊物衬线体（随包思源宋体）：不随系统动态字体缩放，满足原型 1:1 固定 pt。
    /// HoloMac 不随包该字体文件，会自动回退系统字体，属预期。
    static func holoEditorialSerifFixed(size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "HoloNoteSerif-Bold" : "HoloNoteSerif-Regular", fixedSize: size)
    }

    /// 超大标题，用于金额显示；跟随系统动态字体缩放。
    static let holoAmount = Font.largeTitle.weight(.bold)
    
    /// 大标题，用于主要标题；跟随系统动态字体缩放。
    static let holoTitle = Font.title.weight(.bold)

    /// 次级标题别名：兼容任务实际用时弹窗的标题层级。
    static let holoTitle3 = Font.title3.weight(.semibold)
    
    /// 页面标题，用于页面头部；跟随系统动态字体缩放。
    static let holoHeading = Font.title3.weight(.semibold)

    /// 数值标题：兼容任务实际用时弹窗的时长显示。
    static let holoTitle2 = Font.title2.weight(.bold)
    
    /// 正文，用于主要内容；跟随系统动态字体缩放。
    static let holoBody = Font.body.weight(.medium)
    
    /// 辅助文字，用于说明文字；跟随系统动态字体缩放。
    static let holoCaption = Font.subheadline
    
    /// 小标签，用于按钮标签；跟随系统动态字体缩放。
    static let holoLabel = Font.caption.weight(.medium)
    
    /// 超小标签，用于底部导航标签；跟随系统动态字体缩放。
    static let holoTinyLabel = Font.caption2.weight(.medium)

    // MARK: 衬线字体（动效融合定稿 §3）
    /// 衬线标题：只用于聚光标题、任务回执、事簿记录行与 Matter 纸片标题。
    /// 正文、按钮、清单继续用系统无衬线；禁止扩散到普通页面标题。
    static let holoSerifTitle = Font.system(.title2, design: .serif).weight(.semibold)
    /// 衬线正文级：回执/记录行的任务标题
    static let holoSerifBody = Font.system(.subheadline, design: .serif).weight(.semibold)
}

// MARK: - 间距系统

/// Holo 应用间距常量
/// 保持界面的一致性和呼吸感
struct HoloSpacing {
    /// 超小间距 - 4pt
    static let xs: CGFloat = 4
    /// 小间距 - 8pt
    static let sm: CGFloat = 8
    /// 中等间距 - 16pt
    static let md: CGFloat = 16
    /// 大间距 - 24pt
    static let lg: CGFloat = 24
    /// 超大间距 - 32pt
    static let xl: CGFloat = 32
    /// 巨大间距 - 48pt
    static let xxl: CGFloat = 48
}

// MARK: - 圆角系统

/// Holo 应用圆角常量
struct HoloRadius {
    /// 小圆角 - 8pt，用于小元素
    static let sm: CGFloat = 8
    /// 中等圆角 - 12pt，用于按钮
    static let md: CGFloat = 12
    /// 大圆角 - 16pt，用于卡片
    static let lg: CGFloat = 16
    /// 超大圆角 - 24pt，用于弹窗
    static let xl: CGFloat = 24
    /// 习惯磁贴 - 20pt（温润纸感磁贴专用）
    static let tile: CGFloat = 20
    /// 圆形 - 用于头像等
    static let full: CGFloat = 9999
}

// MARK: - 阴影系统

/// Holo 应用阴影样式
struct HoloShadow {
    /// 主按钮阴影 - 橙色发光效果
    static func primaryGlow() -> some View {
        Color.holoPrimary.opacity(0.3)
    }
    
    /// 卡片阴影 - 轻微投影 (支持 Dark Mode)
    static let card = Color("Shadow")

    /// 按钮阴影 - 中等投影 (Dark Mode 下更明显)
    static let button = Color("Shadow")
    
    /// 浮动按钮阴影
    static let float = Color.holoPrimary.opacity(0.3)
}

// MARK: - 动画系统

/// 展示开关与设计系统共用，供主 App 和 Widget 编译；不参与业务保存。
nonisolated enum HoloMotionRollout {
    static let interactionKey = "holo.motion.interactionEnabled"
    static let recordKey = "holo.motion.recordFeedbackEnabled"
    static let completionKey = "holo.motion.completionFeedbackEnabled"
    static let replayKey = "holo.motion.replayEnabled"
}

/// Holo 应用动画 token。
///
/// 全 App 动画时长 / 弹簧参数的唯一来源。新增动画从这里取值，
/// 禁止在业务代码里裸写 `.easeInOut(duration: 0.15)`、`.spring(response: 0.3, ...)` 这类魔法数字。
/// 现有页面可渐进迁移到本 token；值与原习惯值一致，迁移不改变现有手感。
enum HoloAnimation {
    /// 按压只缩小内容，不改变布局或命中区域。
    static let pressScale: CGFloat = 0.98
    static let recordSettleDuration: TimeInterval = 0.4
    static let recordSettle: Animation = .easeOut(duration: recordSettleDuration)
    static let completionGlowDuration: TimeInterval = 0.6
    static let completionGlow: Animation = .easeOut(duration: completionGlowDuration)
    static let replayReveal: Animation = .easeOut(duration: 0.3)
    static let replayOffset: CGFloat = 6
    static let completionGlowExpansion: CGFloat = 0.025
    static let waitingPulse: Animation = .easeInOut(duration: 1.4).repeatForever(autoreverses: true)
    static let loadingRotation: Animation = .linear(duration: 0.9).repeatForever(autoreverses: false)
    /// 最晚一组在 300ms 开始，全部展开在 600ms 内完成。
    static func replayDelay(order: Int) -> TimeInterval {
        Double(min(max(order, 0), 3)) * 0.1
    }
    // MARK: 核心状态曲线（Apple 临界阻尼弹簧：跟手、可打断、继承初速、不回弹抢戏）
    /// 微交互——按压反馈、开关切换、高亮、悬停、计数微跳（最快最轻，高频操作不拖沓）
    static let quick: Animation = .spring(duration: 0.2, bounce: 0.0)
    /// 常规切换——展开/收起、淡入淡出、内容状态切换（默认首选）
    static let standard: Animation = .spring(duration: 0.28, bounce: 0.0)
    /// 较慢切换——导航高亮、侧栏展开/收起、板块过渡
    static let smooth: Animation = .spring(duration: 0.34, bounce: 0.0)
    /// 入场减速——列表行/卡片出现（起快收缓，可打断）
    static let enter: Animation = .spring(duration: 0.3, bounce: 0.0)

    // MARK: 弹性交互（轻微回弹，仅用于需要物理落定感的空间交互）
    /// 弹性交互——胶囊滑块、拖拽落位、卡片回弹
    static let snappy: Animation = .spring(duration: 0.32, bounce: 0.12)
    /// 沉稳弹性——滑动返回回弹、大块视图位移
    static let grounded: Animation = .spring(duration: 0.42, bounce: 0.05)

    // MARK: Reduce Motion 统一收口
    /// 尊重系统「减少动态效果」：开启时降级为指定兜底动画（默认 nil 直接切态，不产生位移）。
    static func resolved(
        _ animation: Animation,
        reduceMotion: Bool,
        fallback: Animation? = nil
    ) -> Animation? {
        reduceMotion ? fallback : animation
    }

    // MARK: B 活页归档（动效融合 G2）
    /// 收页回执整段时长：一次「升起微弹 → 上浮淡出」的自播关键帧，播完即隐
    /// （原型 receipt-in 0.75s 的转译；Reduce Motion 下改为静态显示同一时长）
    static let paperReceiptDuration: TimeInterval = 0.75
    /// 记录行/纸页行入场：轻微显现，不做表演
    static let paperSettle: Animation = .spring(response: 0.4, dampingFraction: 0.85)

    // MARK: 记忆长廊随机漫步「一束暖光」（2026-11-13 暖光规格 §4.2，时长真源在此）
    /// 主段：光晕从 0.74 缩放 / 0.18 亮度推进到终态（HTML 原型 --motion-duration 1.45s）
    static let warmLightMainDuration: TimeInterval = 1.45
    /// 抵达后合成层整体淡出（HTML .is-landing transition 0.21s ease-out）
    static let warmLightFadeDuration: TimeInterval = 0.21
    /// 系统「减少动态」主段（原型 prefers-reduced-motion 分支 850ms，光形固定终态）
    static let warmLightReducedMainDuration: TimeInterval = 0.85

    // MARK: 2026-11-23 审美七项
    /// 习惯灯点亮：灯芯放大到最亮的时长
    static let lampIgniteDuration: TimeInterval = 0.30
    /// 点亮瞬间的光晕从出现到完全消失
    static let lampHaloDuration: TimeInterval = 1.6
    /// 光晕亮到峰值（前 0.48 秒）、从峰值放大淡出（余下 1.12 秒）
    static let lampHaloRise: Animation = .easeOut(duration: 0.48)
    static let lampHaloFade: Animation = .easeOut(duration: lampHaloDuration - 0.48)
    /// 已点亮的灯芯「呼吸」一个周期
    static let lampBreathPeriod: TimeInterval = 3.6
    /// 光点从习惯行飞到页头「今日的灯」
    static let lightFlightDuration: TimeInterval = 0.7
    /// 光点在点亮后多久起飞（与灯芯最亮时刻对齐）
    nonisolated static let lightFlightDelay: TimeInterval = 0.25
    /// 页头灯落入后的轻跳时长（scale 1 → 1.7 → 1）
    static let lightLandDuration: TimeInterval = 0.7
    /// 页头灯落入后的轻跳
    static let lightLandPulse: Animation = .easeOut(duration: lightLandDuration)
    /// 轻跳的两段：放大（前 40% 时长）、回落（余下 60%）
    static let lightLandRise: Animation = .easeOut(duration: lightLandDuration * 0.4)
    static let lightLandFall: Animation = .easeOut(duration: lightLandDuration * 0.6)
    /// 任务完成墨线划过
    static let inkStrikeDuration: TimeInterval = 0.32
    /// 墨线划完后文字变淡
    static let inkStrikeSettle: Animation = .easeOut(duration: 0.2)
    /// 纸色随时段切换的淡入淡出
    static let paperCrossfade: Animation = .easeInOut(duration: 1.5)
    /// 关闭动效时的统一降级
    static let reducedFade: Animation = .easeOut(duration: 0.25)
}

// MARK: - Holo Plus 主题

/// Holo Plus 模块的统一主题 token。
/// 全 App 任何 Plus 相关页面的配色只从这里取，禁止再内联金色/橙色 hex。
/// 配色以品牌橙（holoPrimary #F46D38）为基调，深底卡片保留高级感的暖调深色。
enum HoloPlusTheme {
    // MARK: A2 肖像麦穗与原生角标
    static let emblemGoldGradient = LinearGradient(
        colors: [Color(hex: "#FFE7AE"), Color(hex: "#F2C063"), Color(hex: "#D8992B")],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let emblemSilverGradient = LinearGradient(
        colors: [Color(hex: "#C9BFB4"), Color(hex: "#8F857A")],
        startPoint: .top,
        endPoint: .bottom
    )
    static let emblemBadgeText = Color(hex: "#5C3A08")
    static let freeEmblemBackground = Color(hex: "#453D36").opacity(0.5)
    static let freeEmblemBorder = Color(hex: "#9A8E82").opacity(0.5)

    // MARK: 深色卡片底（状态卡 / 入口卡）
    /// 三段暖调深色渐变（去掉了原来的冷紫调，统一到橙系暖底）
    static let darkGradient = LinearGradient(
        colors: [
            Color(hex: "#1C1614"),  // 暖深褐
            Color(hex: "#2A1B15"),  // 深咖
            Color(hex: "#321E18")   // 焦糖暗调
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // MARK: 深底上的文字色
    /// 深底上的主文字 —— 暖白偏橙
    static let accentText = Color(hex: "#FFE8D5")
    /// 深底上的次要文字
    static let subtleText = Color(hex: "#F0C9A8").opacity(0.82)

    // MARK: 品牌橙元素（直接复用设计系统已有色）
    /// PLUS 徽章底色
    static let badgeBg = Color.holoPrimaryLight   // #FED7AA
    /// PLUS 徽章字色
    static let badgeText = Color.holoPrimaryDark   // #EA580C
    /// 右上角光晕
    static let glowColor = Color.holoPrimary.opacity(0.28)
    /// 深底卡片描边
    static let strokeColor = Color.holoPrimaryLight.opacity(0.45)

    // MARK: 浅底卡片（对比表 / 付费墙卡片）
    /// Plus 列高亮底色
    static let plusColumnTint = Color.holoPrimary.opacity(0.06)
    /// Plus 列数字色
    static let plusValueColor = Color.holoPrimary

    // MARK: 付费墙行动区
    /// 主购买按钮的橙色渐变（浅色底上使用，白字）
    static let ctaGradient = LinearGradient(
        colors: [Color.holoPrimary, Color.holoPrimaryDark],
        startPoint: .top,
        endPoint: .bottom
    )
    /// 深底卡片上的 Plus 金色字渐变
    static let wordmarkGradient = LinearGradient(
        colors: [
            Color(hex: "#FFF4E2"),  // 暖白
            Color(hex: "#F8C48F"),  // 浅金
            Color(hex: "#EFA35C")   // 蜜金
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// 方案卡选中态的浅橙底
    static let planSelectedTint = Color.holoPrimary.opacity(0.07)
}

// MARK: - B 活页归档纸面主题（动效融合 G2）

/// B「活页归档」的纸面语言 token（动效融合定稿 §3）。
/// 色值从已选 HTML 原型转译，浅/深模式分别定义；
/// 只用于任务完成表达（纸页行、事簿记录、回执、撤回 toast、纸页头），
/// 禁止扩散到无关页面；运动节奏见 `HoloAnimation.paperReceiptDuration`。
enum HoloTaskPaperTheme {
    // MARK: 纸页行（未完成任务卡）
    /// 纸页行底：暖纸白 / 深色暗纸
    static let rowBackground = Color.holoDynamic(
        light: HoloDynamicColor(red: 1.000, green: 0.992, blue: 0.969, alpha: 1),   // 原型 #FFFDF7
        dark:  HoloDynamicColor(red: 0.145, green: 0.129, blue: 0.114, alpha: 1))
    /// 纸页细边
    static let rowBorder = Color.holoDynamic(
        light: HoloDynamicColor(red: 0.882, green: 0.835, blue: 0.780, alpha: 1),   // 原型 #E1D5C7
        dark:  HoloDynamicColor(red: 0.263, green: 0.235, blue: 0.204, alpha: 1))

    // MARK: 今日事簿记录行（完成任务收页后的记录）
    /// 记录行底：牛皮纸浅 / 暗棕
    static let recordBackground = Color.holoDynamic(
        light: HoloDynamicColor(red: 0.969, green: 0.933, blue: 0.890, alpha: 1),   // 原型 #F7EEE3
        dark:  HoloDynamicColor(red: 0.180, green: 0.153, blue: 0.125, alpha: 1))
    /// 记录行左色条 + 印章描边的棕红
    static let recordStripe = Color.holoDynamic(
        light: HoloDynamicColor(red: 0.722, green: 0.396, blue: 0.271, alpha: 1),   // 原型 #B86545
        dark:  HoloDynamicColor(red: 0.784, green: 0.478, blue: 0.353, alpha: 1))

    // MARK: 完成回执（印章 + 衬线标题）
    /// 回执底：暖光纸
    static let receiptBackground = Color.holoDynamic(
        light: HoloDynamicColor(red: 1.000, green: 0.969, blue: 0.918, alpha: 1),   // 原型 #FFF7EA
        dark:  HoloDynamicColor(red: 0.196, green: 0.161, blue: 0.129, alpha: 1))
    /// 回执描边
    static let receiptBorder = Color.holoDynamic(
        light: HoloDynamicColor(red: 0.894, green: 0.784, blue: 0.659, alpha: 1),   // 原型 #E4C8A8
        dark:  HoloDynamicColor(red: 0.302, green: 0.247, blue: 0.192, alpha: 1))
    /// 印章字色（「成」）
    static let sealText = Color.holoDynamic(
        light: HoloDynamicColor(red: 0.718, green: 0.357, blue: 0.235, alpha: 1),   // 原型 #B75B3C
        dark:  HoloDynamicColor(red: 0.910, green: 0.608, blue: 0.471, alpha: 1))

    // MARK: 撤回 toast（深底横条）
    /// toast 底：深墨（两模式同走深底；深色模式提亮一档并靠描边分层）
    static let undoToastBackground = Color.holoDynamic(
        light: HoloDynamicColor(red: 0.188, green: 0.169, blue: 0.157, alpha: 1),   // 原型 #302B28
        dark:  HoloDynamicColor(red: 0.243, green: 0.220, blue: 0.196, alpha: 1))
    /// toast 主文字：暖白
    static let undoToastText = Color.holoDynamic(
        light: HoloDynamicColor(red: 1.000, green: 0.980, blue: 0.949, alpha: 1),
        dark:  HoloDynamicColor(red: 1.000, green: 0.980, blue: 0.949, alpha: 1))
    /// toast 撤回动作色：杏仁橙
    static let undoAction = Color(red: 1.000, green: 0.780, blue: 0.647)   // 原型 #FFC7A5

    // MARK: 纸页头（任务列表顶部）
    /// 纸页头渐变：暖光入纸白（深色模式走暗纸两级）
    static let headerGradient = LinearGradient(
        colors: [
            Color.holoDynamic(light: HoloDynamicColor(red: 1.000, green: 0.961, blue: 0.910, alpha: 1),   // #FFF5E8
                              dark:  HoloDynamicColor(red: 0.196, green: 0.169, blue: 0.137, alpha: 1)),
            Color.holoDynamic(light: HoloDynamicColor(red: 1.000, green: 0.992, blue: 0.973, alpha: 1),   // #FFFDF8
                              dark:  HoloDynamicColor(red: 0.149, green: 0.129, blue: 0.106, alpha: 1))
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // MARK: 形状
    /// 纸页不对称圆角：右上大、其余小，像一页翻起的纸（原型 8/18/9/9）
    static let rowShape = UnevenRoundedRectangle(
        topLeadingRadius: 8, bottomLeadingRadius: 9,
        bottomTrailingRadius: 9, topTrailingRadius: 18,
        style: .continuous
    )
    /// 回执用的小号纸页圆角（原型 8/18/9/9 同语言）
    static let receiptShape = UnevenRoundedRectangle(
        topLeadingRadius: 8, bottomLeadingRadius: 9,
        bottomTrailingRadius: 9, topTrailingRadius: 18,
        style: .continuous
    )
}

// MARK: - 计数徽章（视觉改版纪律④：全 App 唯一计数形态）

/// 「N 件 / N 步 / N 条」类数量计数的统一形态：嵌套提亮底 + 圆角 6 + 灰字。
/// 任何计数展示一律用它；禁止再自造橙数字、白字胶囊、方块徽章等旁支形态。
struct HoloCountBadge: View {
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(verbatim: "\(count)")
            .font(.system(size: 12, weight: .semibold))
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText(value: Double(count)))
            .foregroundColor(.holoToolTextSecondary)
            .padding(.horizontal, 6)
            .frame(minWidth: 20, minHeight: 20)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.holoNestedCardBackground)
            )
            .animation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion), value: count)
    }
}

/// 无布局位移的按压反馈，不添加手势，也不改变系统按钮的可访问性。
/// 定义在 DesignSystem.swift 以兼容主 App 与 Widget Extension 双 target。
struct HoloPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @AppStorage(HoloMotionRollout.interactionKey) private var enabled = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.5)
            .scaleEffect(configuration.isPressed && enabled && !reduceMotion ? HoloAnimation.pressScale : 1)
            // 减少动态效果时缩放已固定为 1，这里只剩透明度淡变——不位移，按下/松手不再硬闪
            .animation(enabled ? HoloAnimation.quick : nil, value: configuration.isPressed)
    }
}

/// 头部图标按钮的统一形态（视觉改版纪律⑤）：34pt 灰圆底 + 次级图标色。
/// 各模块头部（返回/搜索/更多/日历等）一律用它，替代裸图标与各写各的圆钮。
struct HoloHeaderIconBtn<Content: View>: View {
    let action: (() -> Void)?
    @ViewBuilder let content: Content

    init(action: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.action = action
        self.content = content()
    }

    var body: some View {
        Group {
            if let action {
                Button(action: action) { label }
                    .buttonStyle(HoloPressStyle())
            } else {
                label
            }
        }
    }

    private var label: some View {
        content
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(.holoTextSecondary)
            .frame(width: 34, height: 34)
            .background(Circle().fill(Color.holoNestedCardBackground))
            .contentShape(Circle())
    }
}

// MARK: - 卡片样式

/// Holo 标准卡片样式
/// 统一全 App 卡片外观：卡片底色 + 16pt 圆角 + 0.5pt 半透明描边 + 轻投影
/// 内容 padding 由调用方自行控制，本修饰符只管外观
struct HoloCardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color.holoCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
            .overlay {
                RoundedRectangle(cornerRadius: HoloRadius.lg)
                    .stroke(Color.holoDivider.opacity(0.4), lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(0.035), radius: 8, y: 3)
    }
}

/// Holo 嵌套卡片样式
///
/// 用于卡片容器内的次级卡片。嵌套层级必须使用独立表面色，
/// 否则深色模式下即使有轻微描边，也很难判断信息块的边界。
struct HoloNestedCardStyle: ViewModifier {
    let cornerRadius: CGFloat

    init(cornerRadius: CGFloat = HoloRadius.lg) {
        self.cornerRadius = cornerRadius
    }

    func body(content: Content) -> some View {
        content
            .background(Color.holoNestedCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Color.holoBorder.opacity(0.6), lineWidth: 0.75)
            }
            .shadow(color: HoloShadow.card.opacity(0.55), radius: 5, y: 2)
    }
}

extension View {
    /// 兼容存量页面的旧卡片外观（2026-11-24 起禁止新增；新页面默认无卡用 `HoloCardlessRow` + `HoloHairlineDivider`，仅独立实体用 `.holoSurface(.independent)`）
    func holoCard() -> some View {
        modifier(HoloCardStyle())
    }

    /// 兼容存量页面的嵌套卡片外观（2026-11-24 起禁止新增；由 `BuildScripts/aesthetic_guard.py` 冻结存量）
    func holoNestedCard(cornerRadius: CGFloat = HoloRadius.lg) -> some View {
        modifier(HoloNestedCardStyle(cornerRadius: cornerRadius))
    }
}

// MARK: - 弹层统一壳

/// Holo 弹层统一壳：品牌暖底铺满 + 隐藏 List/Form 系统灰底。
/// 一切 sheet / fullScreenCover 内容根部必须套用（见设计规范 §8.3），
/// 否则弹层会露出系统默认白/灰底——品牌色问题曾多次由此复发。
struct HoloSheetShellModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .frame(minWidth: 420, idealWidth: 520, minHeight: 360)
            .background(Color.holoBackground.ignoresSafeArea())
            .scrollContentBackground(.hidden)
            .presentationBackground(Color.holoBackground)
        #else
        // iOS 17 SwiftUI 缺陷（2026-12-12 线上 iOS 17.5.1 真机 0x8BADF00D 实锤）：
        // 若 `.presentationBackground` 等展示修饰器写在 `.unsavedChangesAlert` / `.holoBottomConfirm`
        // （`.overlay`）内层，UISheetPresentationController 过渡布局会触发 AttributeGraph 无限死循环。
        // iOS 17 下仅用 `.background(...ignoresSafeArea())` 铺底，不在外壳内挂 `.presentationBackground`。
        if #available(iOS 18.0, *) {
            content
                .background(Color.holoBackground.ignoresSafeArea())
                .scrollContentBackground(.hidden)
                .presentationBackground(Color.holoBackground)
        } else {
            content
                .background(Color.holoBackground.ignoresSafeArea())
                .scrollContentBackground(.hidden)
        }
        #endif
    }
}

/// 「高度跟内容走」弹层的纯高度解算逻辑（便于单元测试验证防循环与去抖动）
enum HoloContentFittedSheetLogic {
    /// 解算目标弹层高度。
    /// - 当 `measuresContent == false` 时只信任 `providedHeight`，即使为 `nil` 也绝不回退读 `measuredHeight`
    ///   （避免 `List` / `ScrollView` 在空态或首帧时误挂载几何监听导致 detent 反馈死循环）。
    static func resolveHeight(
        measuresContent: Bool,
        measuredHeight: CGFloat?,
        providedHeight: CGFloat?,
        topInset: CGFloat
    ) -> CGFloat? {
        let rawContent = measuresContent ? measuredHeight : providedHeight
        guard let rawContent, rawContent.isFinite, rawContent > 0 else { return nil }
        let total = ceil(rawContent + max(0, topInset))
        return total > 0 ? total : nil
    }

    /// 过滤不足 1pt 的亚像素抖动，防止布局微调反复改写 presentationDetents selection
    static func shouldApplyHeight(_ next: CGFloat?, lastApplied: CGFloat?) -> Bool {
        guard let next, next.isFinite, next > 0 else { return false }
        guard let lastApplied else { return true }
        return abs(next - lastApplied) >= 1
    }
}

/// 「高度跟内容走」弹层：把弹层开在「刚好装下内容」的那一档（最高到全屏）。
/// 内容高度两种来法：量内容本身；或 List 这类量不到内容的容器，由调用方算好传进来。
/// 内容在弹层开着时变高变矮（如选择态 → 确认态），弹层跟着变。
struct HoloContentFittedSheetModifier: ViewModifier {
    var topInset: CGFloat = 0
    /// 调用方直接给出内容高度；给了就不再量内容本身（nil = 还算不出来，先全屏）
    var providedHeight: CGFloat?
    /// 是否量内容本身的高度（List 等容器量到的是弹层高度，会自我循环，不能量）
    var measuresContent = true
    @State private var selection: PresentationDetent = .large
    @State private var measuredHeight: CGFloat?
    @State private var lastAppliedHeight: CGFloat?
    @State private var isKeyboardVisible = false

    private var height: CGFloat? {
        HoloContentFittedSheetLogic.resolveHeight(
            measuresContent: measuresContent,
            measuredHeight: measuredHeight,
            providedHeight: providedHeight,
            topInset: topInset
        )
    }

    func body(content: Content) -> some View {
        #if os(macOS)
        if #available(macOS 15.0, *) {
            content
                .frame(minWidth: 400, idealWidth: 460)
                .presentationSizing(.fitted)
        } else {
            content
                .frame(minWidth: 400, idealWidth: 460)
        }
        #else
        content
            .modifier(HoloContentHeightReader(isEnabled: measuresContent) { measuredHeight = $0 })
            .onChange(of: height, initial: true) { _, newHeight in
                // 同一高度（含亚像素抖动）不重复下发：用户手动拉到全屏后，不因无关重绘被拽回贴合档
                guard HoloContentFittedSheetLogic.shouldApplyHeight(newHeight, lastApplied: lastAppliedHeight),
                      let newHeight else { return }
                lastAppliedHeight = newHeight
                // 键盘开着时弹层保持全屏，否则贴合内容的小弹层会被键盘整个盖住
                if !isKeyboardVisible { selection = .height(newHeight) }
            }
            .onReceive(NotificationCenter.default.publisher(for: HoloKeyboardVisibility.willShow)) { _ in
                isKeyboardVisible = true
                selection = .large
            }
            .onReceive(NotificationCenter.default.publisher(for: HoloKeyboardVisibility.willHide)) { _ in
                isKeyboardVisible = false
                if let lastAppliedHeight { selection = .height(lastAppliedHeight) }
            }
            .presentationDetents(height.map { [.height($0), .large] } ?? [.large], selection: $selection)
        #endif
    }
}

/// 键盘弹出/收起通知（macOS 无软键盘，给永不触发的通知名）
enum HoloKeyboardVisibility {
    #if canImport(UIKit)
    static let willShow = UIResponder.keyboardWillShowNotification
    static let willHide = UIResponder.keyboardWillHideNotification
    #else
    static let willShow = Notification.Name("HoloKeyboardWillShowNever")
    static let willHide = Notification.Name("HoloKeyboardWillHideNever")
    #endif
}

private struct HoloContentHeightReader: ViewModifier {
    let isEnabled: Bool
    let onChange: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onChange($0) }
        } else {
            content
        }
    }
}

extension View {
    /// 弹层统一壳，sheet / fullScreenCover 内容根部套用。
    func holoSheetShell() -> some View {
        modifier(HoloSheetShellModifier())
    }

    /// 弹层高度跟着内容走（自动测量自然高度的内容，勿直接套在 List / ScrollView 自身）。
    /// - Parameter navigationBar: 内容上方有系统导航栏（标题 + 关闭按钮）时传 true，导航栏高度一并算进弹层
    func holoContentFittedSheet(navigationBar: Bool = false) -> some View {
        modifier(HoloContentFittedSheetModifier(
            topInset: navigationBar ? 44 : 0,
            providedHeight: nil,
            measuresContent: true
        ))
    }

    /// 弹层高度跟着外部算好的内容高度走（适用于 List 等量不到自身内容的容器）。
    /// 即使 `contentHeight` 暂为 `nil`，也绝不回退测量容器自身高度，彻底杜绝空列表反馈死循环。
    func holoContentFittedSheet(navigationBar: Bool = false, contentHeight: CGFloat?) -> some View {
        modifier(HoloContentFittedSheetModifier(
            topInset: navigationBar ? 44 : 0,
            providedHeight: contentHeight,
            measuresContent: false
        ))
    }

    /// 表单/分组列表统一底面：隐藏系统灰底 + 铺满品牌深浅背景（搭配 Section/Row 的 `.listRowBackground(Color.holoToolSurface)` 使用，杜绝深色模式系统灰行）
    func holoFormSurface() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Color.holoToolBackground.ignoresSafeArea())
    }

    #if os(macOS)
    /// macOS 弹窗统一桌面外壳：兜底最小宽高防塌陷 + 统一去默认灰底按钮
    func holoMacSheetContainer(
        minWidth: CGFloat = 460,
        idealWidth: CGFloat = 520,
        minHeight: CGFloat = 420,
        idealHeight: CGFloat = 560
    ) -> some View {
        self
            .frame(minWidth: minWidth, idealWidth: idealWidth, minHeight: minHeight, idealHeight: idealHeight)
            .buttonStyle(.plain)
    }
    #endif
}

// MARK: - 颜色混合

extension Color {
    /// 与另一颜色按比例混合：`fraction` 为 0 得到原色，为 1 得到另一颜色。
    /// 用于在既有 token / 习惯色上派生深浅（如习惯灯的中心提亮），不新增色值。
    func holoMixed(with other: Color, fraction: Double) -> Color {
        let t = min(max(fraction, 0), 1)
        #if canImport(UIKit)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        guard HoloDynamicColor(self).getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              HoloDynamicColor(other).getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else {
            return self
        }
        #else
        guard let from = HoloDynamicColor(self).usingColorSpace(.deviceRGB),
              let to = HoloDynamicColor(other).usingColorSpace(.deviceRGB) else {
            return self
        }
        let r1 = from.redComponent, g1 = from.greenComponent, b1 = from.blueComponent, a1 = from.alphaComponent
        let r2 = to.redComponent, g2 = to.greenComponent, b2 = to.blueComponent, a2 = to.alphaComponent
        #endif
        return Color(red: r1 + (r2 - r1) * t,
                     green: g1 + (g2 - g1) * t,
                     blue: b1 + (b2 - b1) * t,
                     opacity: a1 + (a2 - a1) * t)
    }
}


// MARK: - 习惯磁贴配色

extension Color {
    /// 习惯磁贴未完成态的淡底浓度（习惯色叠在卡底上：浅色 8% / 深色 16%）
    static func habitTileTintOpacity(_ scheme: ColorScheme) -> Double {
        scheme == .dark ? 0.16 : 0.08
    }

    /// 习惯磁贴未完成态的描边浓度
    static func habitTileBorderOpacity(_ scheme: ColorScheme) -> Double {
        scheme == .dark ? 0.30 : 0.16
    }

    /// 习惯色 → 完成磁贴底色（暖化钳制，2026-10-06 温润纸感方案）：
    /// 压饱和、压亮度保证白字可读（≥3:1），**色相不动**（色彩语义是用户数据，
    /// 用户的绿色不能变橙）。存量任意旧色一并治理；深色模式把亮度钳进可见区间。
    static func holoHabitSurface(_ base: Color, scheme: ColorScheme) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        #if canImport(UIKit)
        guard HoloDynamicColor(base).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return base
        }
        #else
        // NSColor.getHue 不返回成功标记（UIColor 才有）；转换失败时保持基色
        guard let rgbBase = HoloDynamicColor(base).usingColorSpace(.deviceRGB) else {
            return base
        }
        _ = rgbBase.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        #endif
        if scheme == .dark {
            let clamped = min(max(brightness, 0.60), 0.88)
            return Color(hue: hue, saturation: min(saturation, 0.70), brightness: clamped, opacity: alpha)
        }
        return Color(hue: hue, saturation: min(saturation, 0.75), brightness: min(brightness, 0.82), opacity: alpha)
    }
}


// MARK: - V2 工具界面（与首页品牌光球隔离）

extension Color {
    static let holoToolBackground = Color("ToolBackground")
    static let holoToolSurface = Color("ToolSurface")
    static let holoToolInset = Color("ToolInset")
    static let holoToolText = Color("ToolText")
    static let holoToolTextSecondary = Color("ToolTextSecondary")
    static let holoToolBorder = Color("ToolBorder")
    static let holoToolAction = Color("ToolAction")
    static let holoToolOnAction = Color("ToolOnAction")
    /// 业务文字/图标状态色：亮暗分别取可读档，不改用户数据和图表系列颜色。
    static let holoToolWarning = Color("ToolWarning")
    static let holoToolSuccess = Color("ToolSuccess")
    static let holoToolError = Color("ToolError")
    static let holoToolInfo = Color("ToolInfo")
    static let holoToolAI = Color("ToolAI")
}

extension HoloSpacing {
    static let page: CGFloat = 20
}

/// 按内容角色缩放文字；图标仍使用自己的尺寸，金额不靠缩小字号适配。
enum HoloTextRole {
    case pageTitle, sectionTitle, body, supporting, metadata, amount

    var size: CGFloat {
        switch self {
        case .pageTitle: return 28
        case .sectionTitle: return 20
        case .body: return 17
        case .supporting: return 15
        case .metadata: return 13
        case .amount: return 32
        }
    }

    var relativeTo: Font.TextStyle {
        switch self {
        case .pageTitle: return .title
        case .sectionTitle: return .title3
        case .body: return .body
        case .supporting: return .subheadline
        case .metadata: return .caption
        case .amount: return .largeTitle
        }
    }

    var weight: Font.Weight {
        switch self {
        case .pageTitle, .sectionTitle: return .semibold
        case .amount: return .medium
        default: return .regular
        }
    }
}

struct HoloTextStyle: ViewModifier {
    let role: HoloTextRole
    @ScaledMetric private var pointSize: CGFloat

    init(role: HoloTextRole) {
        self.role = role
        _pointSize = ScaledMetric(wrappedValue: role.size, relativeTo: role.relativeTo)
    }

    func body(content: Content) -> some View {
        // 2026-11-21：金额角色用衬线（与 Font.holoHeroNumber 同口径）；注释小字加 0.2pt 字距提升精致感，幅度刻意小以免紧凑行被挤换行
        content
            .font(.system(size: pointSize, weight: role.weight, design: role == .amount ? .serif : .default))
            .tracking(role == .metadata ? 0.2 : 0)
    }
}

/// 连续内容不包卡片；独立操作用轻描边；只有真正悬浮的容器才使用阴影。
enum HoloSurfaceRole {
    case continuous, independent, floating
}

struct HoloSurfaceStyle: ViewModifier {
    let role: HoloSurfaceRole

    @ViewBuilder
    func body(content: Content) -> some View {
        switch role {
        case .continuous:
            content
        case .independent:
            content
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: HoloRadius.lg, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                }
        case .floating:
            content
                .background(Color.holoToolSurface)
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.xl, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: HoloRadius.xl, style: .continuous)
                        .strokeBorder(Color.holoToolBorder, lineWidth: 0.5)
                }
                .shadow(color: HoloShadow.card, radius: 8, y: 3)
        }
    }
}

enum HoloActionRole {
    case primary, secondary, destructive
}

/// 只负责外观和按压反馈，不附加保存、重试或触觉等业务副作用。
struct HoloActionStyle: ButtonStyle {
    @AppStorage(HoloMotionRollout.interactionKey) private var motionEnabled = true
    let role: HoloActionRole
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .holoText(.body)
            .fontWeight(.medium)
            .padding(.horizontal, HoloSpacing.md)
            .frame(minHeight: 44)
            .foregroundStyle(foreground)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                    .strokeBorder(role == .secondary ? Color.holoToolBorder : Color.clear, lineWidth: 0.5)
            }
            .opacity(isEnabled && configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed && motionEnabled && !reduceMotion ? HoloAnimation.pressScale : 1)
            // 同 HoloPressStyle：减少动态效果时只保留透明度淡变
            .animation(motionEnabled ? HoloAnimation.quick : nil, value: configuration.isPressed)
    }

    private var foreground: Color {
        if !isEnabled { return .holoToolTextSecondary }
        return role == .secondary ? .holoToolText : (role == .destructive ? .white : .holoToolOnAction)
    }

    private var background: Color {
        if !isEnabled { return .holoToolInset }
        switch role {
        case .primary: return .holoToolAction
        case .secondary: return .holoToolSurface
        case .destructive: return .holoErrorDark
        }
    }
}

/// 局部状态由调用方提供真实文案和恢复动作，不自行制造进度或成功状态。
struct HoloInlineState: View {
    enum Kind { case loading, empty, failure }
    let kind: Kind
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HStack(alignment: .top, spacing: HoloSpacing.sm) {
                Group {
                    if kind == .loading {
                        ProgressView().tint(Color.holoToolAction)
                    } else {
                        Image(systemName: kind == .failure ? "exclamationmark.circle" : "tray")
                            .foregroundStyle(kind == .failure ? Color.holoToolError : Color.holoToolTextSecondary)
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            .accessibilityHidden(true)
                    }
                }
                .transition(.opacity)
                Text(message)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(HoloActionStyle(role: .secondary))
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(HoloAnimation.resolved(HoloAnimation.standard, reduceMotion: reduceMotion), value: kind)
        .accessibilityElement(children: .contain)
    }
}

extension View {
    func holoText(_ role: HoloTextRole) -> some View {
        modifier(HoloTextStyle(role: role))
    }

    func holoSurface(_ role: HoloSurfaceRole = .independent) -> some View {
        modifier(HoloSurfaceStyle(role: role))
    }
}

// MARK: - 想法主题纸排版尺寸

/// 主题纸的局部排版尺寸；不改变全 App 的导航和字体。
enum ThoughtPaperMetrics {
    static let inset: CGFloat = HoloSpacing.lg
    static let foldRail: CGFloat = 24
    static let foldInset: CGFloat = 44
    static let corner: CGFloat = HoloSpacing.xs
    static let bodySize: CGFloat = 17
    static let titleSize: CGFloat = 24
    static let calendarSize: CGFloat = 68
    static let photoHeight: CGFloat = 176
    static let previewPhotoHeight: CGFloat = 144
    static let compactPhotoHeight: CGFloat = 92
    static let metadataSize: CGFloat = 12
    static let guideStep: CGFloat = 32
    static let lineSpacing: CGFloat = 7
}
