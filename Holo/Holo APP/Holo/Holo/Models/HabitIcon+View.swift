//
//  HabitIcon+View.swift
//  Holo
//
//  习惯图标统一渲染协议
//  集中处理 emoji、统一线性资产、存量 SF Symbol 映射桥与兜底线描符号的渲染分支
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// MARK: - 协议定义

protocol HabitIconRenderable {
    var icon: String { get }
    var isCustomIcon: Bool { get }
}

// MARK: - 统一渲染方法

extension HabitIconRenderable {
    /// 256×256 线性矢量资产画布自带约 18% 留白，适度放大保证习惯行/磁贴中的视觉尺寸协调
    private static var assetScaleRatio: CGFloat { 1.12 }

    @ViewBuilder
    func iconImage(size: CGFloat) -> some View {
        if EmojiCatalog.isEmojiIcon(icon) {
            // 用户手选的 emoji 图标：彩色文本渲染，不跟随习惯色；复合 emoji 允许按框等比微缩避免左右裁切
            Text(icon)
                .font(.system(size: size))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .allowsTightening(true)
        } else if let assetName = resolvedAssetName {
            let scaled = size * Self.assetScaleRatio
            Image(assetName)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: scaled, height: scaled)
        } else {
            Image(systemName: outlineSystemSymbolName(for: icon))
                .font(.system(size: size, weight: .regular))
        }
    }

    private var resolvedAssetName: String? {
        if UnifiedIconCatalog.isAssetIcon(icon) || isCustomIcon {
            return icon
        }
        return UnifiedIconCatalog.linearAssetName(forSFSymbol: icon)
    }

    private func outlineSystemSymbolName(for name: String) -> String {
        guard name.hasSuffix(".fill") else { return name }
        let candidate = String(name.dropLast(".fill".count))
        #if canImport(UIKit)
        return UIImage(systemName: candidate) != nil ? candidate : name
        #else
        return NSImage(systemSymbolName: candidate, accessibilityDescription: nil) != nil ? candidate : name
        #endif
    }
}

// MARK: - 协议实现

extension Habit: HabitIconRenderable {}
