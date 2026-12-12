//
//  HoloPaperMetrics.swift
//  Holo
//
//  纸感组件的全部固定尺寸（2026-12-02 精简通用底座）。
//  数值逐条取自原型 R2 / R5（px → pt 1:1），业务页禁止再写同义魔法数字。
//

import SwiftUI

/// 纸感组件固定尺寸。行高、线宽、圆角、控件尺寸的唯一定义处。
enum HoloPaperMetrics {
    static let hitTarget: CGFloat = 44              // 所有可点控件最小热区
    static let navBarHeight: CGFloat = 44           // 原型 .nav
    static let navIconSize: CGFloat = 18            // 线性图标 18pt，线宽 1.5 → SF weight .light
    static let navIconGap: CGFloat = 18             // 右侧图标之间的视觉间距
    static let hairline: CGFloat = 0.5              // 发丝线
    static let underlineThickness: CGFloat = 1.5    // 页签选中下划线
    static let propertyRowHeight: CGFloat = 52      // R2 .prow
    static let propertyRowTwoLineHeight: CGFloat = 62
    static let compactRowHeight: CGFloat = 48       // R5 .rw
    static let categoryDotSize: CGFloat = 7
    static let stampRadius: CGFloat = 3
    static let fullWidthButtonRadius: CGFloat = 10  // R5 .btn
    static let smallButtonHeight: CGFloat = 34
    static let regularButtonHeight: CGFloat = 46    // R5 .btn regular
    static let sheetCornerRadius: CGFloat = 20      // R1/R5 抽屉
    static let dialogCornerRadius: CGFloat = 14     // R5 .alertb
    static let toggleWidth: CGFloat = 46
    static let toggleHeight: CGFloat = 28
    static let toggleThumb: CGFloat = 24
    static let stepperButton: CGFloat = 30
    static let stepperGap: CGFloat = 14             // R2 .step 两钮夹数字的间距
    static let skeletonPulse: Double = 1.6          // 秒
}
