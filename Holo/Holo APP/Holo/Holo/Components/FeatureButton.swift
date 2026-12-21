//
//  FeatureButton.swift
//  Holo
//
//  功能入口按钮组件
//  用于首页五角形布局的功能快捷入口（任务、财务、健康、观点、习惯）
//

import SwiftUI

/// 功能入口按钮配置
/// - 遵循 Identifiable 以支持 ForEach 遍历和拖拽排序
/// - 遵循 Equatable 以支持数组查找和比较
struct FeatureButtonConfig: Identifiable, Equatable {
    let id: String             // 唯一标识符，用于拖拽排序和持久化
    let icon: String           // SF Symbol 图标名称
    let title: String          // 显示标题
    let color: Color           // 图标颜色（预留扩展）
    
    /// Equatable 实现：基于 id 判断相等
    static func == (lhs: FeatureButtonConfig, rhs: FeatureButtonConfig) -> Bool {
        lhs.id == rhs.id
    }
}

/// 功能入口按钮内容视图（不含交互）
/// 用于支持外部自定义手势（如长按拖拽）
struct FeatureButtonContent: View {
    
    // MARK: - Properties
    
    /// 按钮配置
    let config: FeatureButtonConfig

    @ObservedObject private var homeTemplate = HomeTemplateManager.shared
    
    // MARK: - Body
    
    var body: some View {
        if homeTemplate.currentStyle.isEditorial {
            editorialBody
        } else {
            VStack(spacing: 4) {
                // 图标容器
                iconContainer
                
                // 标题文字
                titleText
            }
        }
    }

    /// 刊物/星象模板入口：去 56×56 厚重白方块，改用极轻透微渐变圆晕 + 细线图标 + 衬线标签
    private var editorialBody: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.holoCardBackground.opacity(0.75),
                                Color.holoPaper.opacity(0.32)
                            ],
                            center: UnitPoint(x: 0.35, y: 0.3),
                            startRadius: 2,
                            endRadius: 28
                        )
                    )
                    .frame(width: 48, height: 48)
                    .overlay(
                        Circle()
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        Color.holoAlmanacInk.opacity(0.18),
                                        Color.holoAlmanacInk.opacity(0.05)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.65
                            )
                    )
                    .shadow(color: Color.holoAlmanacInk.opacity(0.04), radius: 6, x: 0, y: 2)

                Image(systemName: config.icon)
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(Color.holoAlmanacInk.opacity(0.88))
            }

            Text(config.title)
                .font(.holoEditorialSerif(size: 12, bold: false))
                .kerning(1.0)
                .foregroundStyle(Color.holoAlmanacInk.opacity(0.78))
                .lineLimit(1)
        }
        .frame(minWidth: 52, minHeight: 68)
    }
    
    // MARK: - 子视图
    
    /// 图标容器
    private var iconContainer: some View {
        ZStack {
            // 系统毛玻璃底板，自动适配深浅模式
            RoundedRectangle(cornerRadius: HoloRadius.lg)
                .fill(Color.holoToolSurface.opacity(0.85))
                .frame(width: 56, height: 56)

            // 图标 — 自适应色，深色模式浅色、浅色模式深色
            Image(systemName: config.icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(.holoToolText)
        }

    }
    
    /// 标题文字
    private var titleText: some View {
        Text(config.title)
            .font(.holoLabel)
            .foregroundColor(.holoToolTextSecondary)
            .lineLimit(1)
    }
}

/// 功能入口按钮（带点击交互）
/// 设计特点：
/// - 毛玻璃背景
/// - 圆角矩形按钮
/// - 图标 + 文字标签
/// - 阴影效果
struct FeatureButton: View {
    
    // MARK: - Properties
    
    /// 按钮配置
    let config: FeatureButtonConfig
    
    /// 点击回调
    let action: () -> Void
    
    // MARK: - Body
    
    var body: some View {
        Button(action: action) {
            FeatureButtonContent(config: config)
        }
        .buttonStyle(HoloPressStyle())
    }
}

// MARK: - 预设配置

extension FeatureButtonConfig {
    /// 任务按钮配置
    static let task = FeatureButtonConfig(
        id: "task",
        icon: "checklist",
        title: String(localized: "任务"),
        color: .holoPrimary
    )
    
    /// 财务按钮配置
    static let finance = FeatureButtonConfig(
        id: "finance",
        icon: "wallet.pass",
        title: String(localized: "财务"),
        color: .holoSuccess
    )
    
    /// 健康按钮配置
    static let health = FeatureButtonConfig(
        id: "health",
        icon: "heart.fill",
        title: String(localized: "健康"),
        color: .holoInfo
    )
    
    /// 想法模块按钮配置（术语统一：全 App 一个名字）
    static let thoughts = FeatureButtonConfig(
        id: "thoughts",
        icon: "lightbulb.fill",
        title: String(localized: "想法"),
        color: .holoPurple
    )
    
    /// 习惯按钮配置 - 圆形打勾图标，与 SVG 设计风格一致
    static let habit = FeatureButtonConfig(
        id: "habit",
        icon: "checkmark.circle",
        title: String(localized: "习惯"),
        color: .holoInfo
    )

    /// 默认的五个功能按钮配置（按五角形布局顺序）
    static let defaultItems: [FeatureButtonConfig] = [
        .task, .finance, .habit, .health, .thoughts
    ]
}

// MARK: - Preview

#Preview {
    ZStack {
        Color.holoBackground
            .ignoresSafeArea()
        
        HStack(spacing: 40) {
            FeatureButton(config: .task) {
            }
            
            FeatureButton(config: .finance) {
            }
        }
    }
}