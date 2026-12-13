//
//  HoloSidebarView.swift
//  Holo
//
//  iPadOS 纸本工作台 v3 侧边栏（docs/_common/plans/2026-12-03-Holo-iPadOS完整适配方案.md）
//  - 严格遵守 12 月纸本高审美红线：一页一橙（暖墨选中底 + 左侧 2.5pt 朱砂竖条，底部唯一实色朱砂 CTA，零裸阴影）
//  - 支持常驻全宽（224pt）、窄条（60pt）及竖屏/分屏毛玻璃滑出抽屉（244pt）三种形态
//

import SwiftUI
import Combine
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// MARK: - 侧边栏目的地

/// 侧边栏条目。模块类条目直接映射常驻栈 ActiveScreen；
/// 个人 / 设置在 HomeView 侧以页面层（非弹窗）呈现。
enum HoloSidebarDestination: String, CaseIterable, Identifiable, Equatable {
    case today
    case thoughts
    case finance
    case tasks
    case habits
    case memoryGallery
    case health
    case ai
    case profile
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return String(localized: "今天")
        case .thoughts: return String(localized: "想法")
        case .finance: return String(localized: "财务")
        case .tasks: return String(localized: "任务")
        case .habits: return String(localized: "习惯")
        case .memoryGallery: return String(localized: "记忆长廊")
        case .health: return String(localized: "健康")
        case .ai: return String(localized: "AI 对话")
        case .profile: return String(localized: "个人")
        case .settings: return String(localized: "设置")
        }
    }

    var icon: String {
        switch self {
        case .today: return "sun.max"
        case .thoughts: return "lightbulb"
        case .finance: return "yensign.circle"
        case .tasks: return "checkmark.circle"
        case .habits: return "arrow.2.squarepath"
        case .memoryGallery: return "book"
        case .health: return "heart"
        case .ai: return "smallcircle.filled.circle"
        case .profile: return "person"
        case .settings: return "gearshape"
        }
    }

    /// 底部快速记录 CTA 的上下文标签
    var quickCaptureTitle: String {
        switch self {
        case .finance: return String(localized: "记一笔")
        case .thoughts: return String(localized: "写一条想法")
        case .tasks: return String(localized: "新建任务")
        case .habits: return String(localized: "新建习惯")
        default: return String(localized: "快速记录")
        }
    }

    /// 主导航区条目（分隔线之上）
    /// macOS 无 Apple HealthKit，按东林拍板（2026-12-04 D2）直接移除健康入口。
    static let mainItems: [HoloSidebarDestination] = {
        #if os(macOS)
        [.today, .thoughts, .finance, .tasks, .habits, .memoryGallery, .ai]
        #else
        [.today, .thoughts, .finance, .tasks, .habits, .memoryGallery, .health, .ai]
        #endif
    }()

    /// 次级区条目（分隔线之下）
    static let secondaryItems: [HoloSidebarDestination] = [.profile, .settings]

    /// 当前平台可见的全部侧边栏目的地（主导航 + 次级区）
    static var platformCases: [HoloSidebarDestination] {
        mainItems + secondaryItems
    }

    /// 是否映射到常驻模块栈
    var activeScreen: ActiveScreen? {
        switch self {
        case .thoughts: return .thoughts
        case .finance: return .finance
        case .tasks: return .tasks
        case .habits: return .habits
        case .memoryGallery: return .memoryGallery
        case .health: return .health
        case .ai: return .ai
        case .today, .profile, .settings: return nil
        }
    }

    /// 由常驻模块反查侧边栏条目
    static func destination(for screen: ActiveScreen) -> HoloSidebarDestination {
        HoloSidebarDestination(rawValue: screen.rawValue) ?? .today
    }
}

// MARK: - 侧边栏上下文状态

/// 子模块向侧边栏同步当前上下文（如任务模块切到「纪念日」页签时，左下角快捷按钮文案跟随切换）。
@MainActor
final class HoloSidebarContext: ObservableObject {
    static let shared = HoloSidebarContext()
    @Published var isTaskAnniversaryTabActive: Bool = false
    private init() {}
}

// MARK: - 侧边栏视图

struct HoloSidebarView: View {

    /// 当前选中的目的地（由 ContentView 持有）
    @Binding var selection: HoloSidebarDestination

    /// 侧边栏形态：常驻全宽、窄条、或浮层抽屉
    var visibility: HoloLayoutPolicy.SidebarVisibility = .persistent

    /// 是否作为浮层抽屉展示（竖屏/分屏下宽度 244pt，选中条目后自动收回）
    var isDrawerOverlay: Bool = false

    /// 形态切换 / 关闭抽屉回调
    var onToggleVisibility: (() -> Void)? = nil

    /// 顶部「搜索或跳转… ⌘K」动作
    var onOpenCommandPalette: (() -> Void)? = nil

    /// 选中目的地后的附加回调（用于抽屉态自动收回）
    var onDidSelectDestination: (() -> Void)? = nil

    /// 底部「快速记录」动作（⌘N 同款语义）
    let onQuickCapture: () -> Void

    @Namespace private var sidebarSelectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    #if os(macOS)
    @Environment(\.controlActiveState) private var controlActiveState
    #endif
    @ObservedObject private var sidebarContext = HoloSidebarContext.shared

    /// 当前底部快捷按钮文案：在任务模块的「纪念日」页签下跟随切为「新建纪念日」
    private var resolvedQuickCaptureTitle: String {
        if selection == .tasks && sidebarContext.isTaskAnniversaryTabActive {
            return String(localized: "新建纪念日")
        }
        return selection.quickCaptureTitle
    }

    /// 底部快捷按钮是否处于不可点/失焦态（深浅色下统一退为中性灰，避免深色模式下仍呈亮橙）
    private var isQuickCaptureDimmed: Bool {
        #if os(macOS)
        return !isEnabled || controlActiveState == .inactive
        #else
        return !isEnabled
        #endif
    }

    private var isRail: Bool { visibility == .rail && !isDrawerOverlay }

    private var panelWidth: CGFloat {
        if isDrawerOverlay { return 244 }
        return isRail ? HoloLayoutPolicy.sidebarRailWidth : HoloAdaptiveLayout.sidebarWidth
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            // 隐藏系统标题栏后，为左上角红黄绿窗口按钮预留呼吸区并支持拖拽窗口
            HoloMacWindowDragArea()
                .frame(height: HoloMacHeaderMetrics.sidebarTrafficLightInset)
            #endif

            if isRail {
                railHeader
            } else {
                brandHeader
                    .padding(.horizontal, HoloSpacing.md)
                    #if os(macOS)
                    .padding(.top, 6)
                    #else
                    .padding(.top, 18)
                    #endif
                    .padding(.bottom, 10)
            }

            if let onOpenCommandPalette {
                commandPaletteTrigger(action: onOpenCommandPalette)
                    .padding(.horizontal, isRail ? 10 : 12)
                    .padding(.bottom, railCompactPadding ? 6 : 10)
            }

            ScrollView(showsIndicators: false) {
                VStack(spacing: 2) {
                    ForEach(HoloSidebarDestination.mainItems) { item in
                        sidebarRow(item)
                    }

                    HoloHairlineDivider()
                        .padding(.vertical, railCompactPadding ? 6 : 10)
                        .padding(.horizontal, isRail ? 10 : 10)

                    ForEach(HoloSidebarDestination.secondaryItems) { item in
                        sidebarRow(item)
                    }
                }
                .padding(.horizontal, isRail ? 8 : 10)
            }

            HoloHairlineDivider()

            quickCaptureButton
                .padding(.horizontal, isRail ? 10 : 12)
                .padding(.top, railCompactPadding ? 8 : 10)
                .padding(.bottom, railCompactPadding ? 10 : 14)
        }
        .frame(width: panelWidth)
        .frame(maxHeight: .infinity)
        .background(Self.sidebarBackground.ignoresSafeArea())
        .animation(HoloAnimation.resolved(HoloAnimation.smooth, reduceMotion: reduceMotion), value: visibility)
    }

    // MARK: - 子视图

    /// macOS 图标窄条在 900×520 最小窗口下需要更紧凑的垂直节奏，避免底部「个人 / 设置」被挤出可视区
    private var railCompactPadding: Bool {
        #if os(macOS)
        return isRail
        #else
        return false
        #endif
    }

    /// 窄条品牌区：展开按钮
    private var railHeader: some View {
        VStack(spacing: railCompactPadding ? 6 : 10) {
            Circle()
                .fill(Color.holoToolAction)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)

            if let onToggleVisibility {
                Button(action: onToggleVisibility) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(width: 36, height: railCompactPadding ? 30 : 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoloPressStyle())
                .holoHover()
                #if os(macOS)
                .help(String(localized: "展开侧边栏 (⌘⌥S)"))
                #endif
                .accessibilityLabel(String(localized: "展开侧边栏"))
            }
        }
        .padding(.top, railCompactPadding ? 10 : 18)
        .padding(.bottom, railCompactPadding ? 6 : 8)
    }

    /// 品牌区：衬线 Holo + 朱砂圆点 + 右上角收起按钮（iPadOS 标准位）
    private var brandHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("Holo")
                        .font(.holoEditorialSerif(size: 21, bold: true))
                        .foregroundColor(.holoToolText)
                        .tracking(0.3)

                    Circle()
                        .fill(Color.holoToolAction)
                        .frame(width: 6, height: 6)
                        .offset(y: -2)
                }

                Text(Self.dateLine)
                    .font(.system(size: 11))
                    .foregroundColor(.holoToolTextSecondary)
            }

            Spacer(minLength: 0)

            if let onToggleVisibility {
                Button(action: onToggleVisibility) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoloPressStyle())
                .holoHover()
                #if os(macOS)
                .help(String(localized: "收起为图标条 (⌘⌥S)"))
                #endif
                .accessibilityLabel(String(localized: "收起侧边栏"))
            }
        }
    }

    /// 顶部 ⌘K 命令面板入口
    private func commandPaletteTrigger(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if isRail {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.holoToolTextSecondary)
                        .frame(width: 38, height: 34)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.holoToolTextSecondary)

                        Text(String(localized: "搜索或跳转…"))
                            .font(.system(size: 12))
                            .foregroundColor(.holoToolTextSecondary)
                            .lineLimit(1)

                        Spacer(minLength: 0)

                        Text("⌘K")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.holoToolTextSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .stroke(Color.holoToolBorder, lineWidth: 0.5)
                            )
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                    .fill(Color.holoToolBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                    .stroke(Color.holoToolBorder, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .holoHover()
        #if os(macOS)
        .help(String(localized: "搜索或跳转 (⌘K)"))
        #endif
        .accessibilityLabel(String(localized: "打开快速命令面板"))
    }

    /// 单行导航条目：暖墨选中底 + 左侧 2.5pt 朱砂竖条（落实「一页一橙」）
    private func sidebarRow(_ item: HoloSidebarDestination) -> some View {
        let isSelected = selection == item
        return Button {
            if selection != item {
                withAnimation(HoloAnimation.resolved(HoloAnimation.snappy, reduceMotion: reduceMotion)) {
                    selection = item
                }
            }
            onDidSelectDestination?()
        } label: {
            Group {
                if isRail {
                    Image(systemName: item.icon)
                        .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                        .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                        .frame(width: 40, height: railCompactPadding ? 34 : 40)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon)
                            .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                            .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                            .frame(width: 20)

                        Text(item.title)
                            .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                            .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)

                        Spacer(minLength: 0)

                        // macOS：侧边栏不逐行标注快捷键（「前往」菜单里看得到；
                        // Finder / Mail / Obsidian 的侧栏同例），避免每行都挂一枚灰色小标签
                        #if !os(macOS)
                        if let number = item.shortcutNumber {
                            Text("⌘\(number)")
                                .font(.system(size: 10))
                                .foregroundColor(.holoTextPlaceholder)
                        } else if item == .settings {
                            Text("⌘,")
                                .font(.system(size: 10))
                                .foregroundColor(.holoTextPlaceholder)
                        }
                        #endif
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
            }
            .background {
                if isSelected {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: HoloRadius.sm, style: .continuous)
                            .fill(Color.holoToolText.opacity(0.08))
                        Capsule()
                            .fill(Color.holoToolAction)
                            .frame(width: 2.5, height: 18)
                            .padding(.leading, 1)
                    }
                    .matchedGeometryEffect(id: "sidebarSelection", in: sidebarSelectionNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .holoHover()
        #if os(macOS)
        .help(Self.tooltipText(for: item))
        #endif
        .accessibilityLabel(item.title)
        .accessibilityIdentifier("sidebar.\(item.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .modifier(SidebarMoonPhaseTargetModifier(enabled: item == .settings && !isDrawerOverlay))
    }

    /// 底部唯一朱砂锚点：实色无阴影，按当前模块展示语义文案；不可点/窗口失焦时退为中性灰
    private var quickCaptureButton: some View {
        let title = resolvedQuickCaptureTitle
        let dimmed = isQuickCaptureDimmed
        let fillColor = dimmed ? Color.holoToolText.opacity(0.14) : Color.holoToolAction
        let foregroundColor = dimmed ? Color.holoToolTextSecondary : Color.holoToolOnAction

        return Button {
            onDidSelectDestination?()
            onQuickCapture()
        } label: {
            Group {
                if isRail {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(foregroundColor)
                        .frame(width: 40, height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                                .fill(fillColor)
                        )
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                        Text(title)
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("⌘N")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(foregroundColor.opacity(0.18))
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    }
                    .foregroundColor(foregroundColor)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                            .fill(fillColor)
                    )
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .holoHover()
        #if os(macOS)
        .help("\(title) (⌘N)")
        #endif
        .accessibilityLabel(title)
        .accessibilityIdentifier("sidebar.quickCapture")
    }

    // MARK: - 辅助

    /// 侧边栏纸底色：比主纸底微深一档，克制分层
    static let sidebarBackground: Color = {
        #if canImport(UIKit)
        return Color(UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.078, green: 0.078, blue: 0.090, alpha: 1)
                : UIColor(red: 0.973, green: 0.957, blue: 0.925, alpha: 1)
        })
        #else
        return Color(NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
                ? NSColor(red: 0.078, green: 0.078, blue: 0.090, alpha: 1)
                : NSColor(red: 0.973, green: 0.957, blue: 0.925, alpha: 1)
        })
        #endif
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEE"
        return formatter
    }()

    private static var dateLine: String {
        dateFormatter.string(from: Date())
    }

    #if os(macOS)
    private static func tooltipText(for item: HoloSidebarDestination) -> String {
        if let number = item.shortcutNumber {
            return "\(item.title) (⌘\(number))"
        }
        if item == .settings {
            return "\(item.title) (⌘,)"
        }
        return item.title
    }
    #endif
}

// MARK: - 快捷键序号

extension HoloSidebarDestination {

    /// 侧边栏 Cmd 直跳序号（iPadOS ⌘1…⌘9；macOS 去掉健康后按视觉序 ⌘1…⌘8；设置走 ⌘,）
    var shortcutNumber: Int? {
        #if os(macOS)
        switch self {
        case .today: return 1
        case .thoughts: return 2
        case .finance: return 3
        case .tasks: return 4
        case .habits: return 5
        case .memoryGallery: return 6
        case .health: return nil
        case .ai: return 7
        case .profile: return 8
        case .settings: return nil
        }
        #else
        switch self {
        case .today: return 1
        case .thoughts: return 2
        case .finance: return 3
        case .tasks: return 4
        case .habits: return 5
        case .memoryGallery: return 6
        case .health: return 7
        case .ai: return 8
        case .profile: return 9
        case .settings: return nil
        }
        #endif
    }

    /// 由序号反查
    static func destination(shortcutNumber number: Int) -> HoloSidebarDestination? {
        platformCases.first { $0.shortcutNumber == number }
    }
}

private struct SidebarMoonPhaseTargetModifier: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.moonPhaseCoachTarget(HomeMoonPhaseCoachTargetID.ipadSidebarSettings)
        } else {
            content
        }
    }
}
