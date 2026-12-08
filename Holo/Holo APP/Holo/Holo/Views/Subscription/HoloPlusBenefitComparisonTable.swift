//
//  HoloPlusBenefitComparisonTable.swift
//  Holo
//
//  Holo Plus 权益对比表（精简 8 项，对齐 2026-12-07 统一积分制确认版）。
//  全 App 免费 vs Plus 档位差异的唯一展示来源：
//  会员中心内嵌本表，付费墙通过「查看全部 8 项权益对比」打开 HoloPlusComparisonView。
//  严禁在表内或说明里罗列单次动作积分标价（1/2/3/40）。
//
//  设计原则（2026-11-24 反 AI 味编辑感）：纸底无卡、0.5pt 细线分层、无装饰图标堆砌、日夜自适应。
//

import SwiftUI

// MARK: - 权益数据模型

/// 一项权益在免费版 / Plus 版两侧的取值。
struct HoloPlusBenefit: Identifiable {
    /// 单元格取值：具体文字，或功能开关（全解锁 / —）。
    enum Value: Equatable {
        case text(String)
        case feature(Bool)
    }

    let id = UUID()
    let icon: String
    let name: String
    var detail: String? = nil
    let freeValue: Value
    let plusValue: Value
}

/// 权益分组（兼容既有调用方；当前收敛为 1 组 8 项核心差异）。
struct HoloPlusBenefitGroup: Identifiable {
    let id: String
    let title: String
    let items: [HoloPlusBenefit]
}

enum HoloPlusBenefits {
    /// 精简后的 8 项核心差异（与实际门禁及后端统一月度积分池 1:1 对齐）。
    static let all: [HoloPlusBenefit] = [
        .init(
            icon: "circle.grid.2x2",
            name: String(localized: "AI 积分额度"),
            freeValue: .text(String(localized: "60 / 月")),
            plusValue: .text(String(localized: "1,000 / 月"))
        ),
        .init(
            icon: "timer",
            name: String(localized: "单条语音时长"),
            freeValue: .text(String(localized: "60 秒")),
            plusValue: .text(String(localized: "5 分钟"))
        ),
        .init(
            icon: "doc.text.magnifyingglass",
            name: String(localized: "账单智能导入"),
            detail: String(localized: "批量导入微信、支付宝与银行账单文件"),
            freeValue: .feature(false),
            plusValue: .feature(true)
        ),
        .init(
            icon: "dot.radiowaves.left.and.right",
            name: String(localized: "「一个发现」"),
            freeValue: .text(String(localized: "1 件 / 周")),
            plusValue: .text(String(localized: "最多 5 件 / 周"))
        ),
        .init(
            icon: "clock.arrow.circlepath",
            name: String(localized: "AI 记忆跨度"),
            freeValue: .text(String(localized: "近 30 天")),
            plusValue: .text(String(localized: "全部历史"))
        ),
        .init(
            icon: "creditcard",
            name: String(localized: "财务进阶工具"),
            freeValue: .text(String(localized: "提醒限 3 张卡")),
            plusValue: .text(String(localized: "全解锁"))
        ),
        .init(
            icon: "square.grid.2x2",
            name: String(localized: "4 类桌面小组件"),
            freeValue: .feature(false),
            plusValue: .text(String(localized: "全解锁"))
        ),
        .init(
            icon: "arrow.uturn.backward.circle",
            name: String(localized: "习惯连胜保护"),
            freeValue: .text(String(localized: "限次补签")),
            plusValue: .text(String(localized: "暂停 + 无限补签"))
        ),
    ]

    /// 兼容既有的 groups 访问
    static let groups: [HoloPlusBenefitGroup] = [
        HoloPlusBenefitGroup(
            id: "core",
            title: String(localized: "核心权益"),
            items: all
        ),
    ]
}

// MARK: - 对比表视图

/// 免费 vs Plus 三列对比表。纸底无卡、0.5pt 细线分隔，只读展示不含购买逻辑。
struct HoloPlusBenefitComparisonTable: View {
    /// 高亮「当前方案」所在列，nil 表示不标记。
    var currentTierHighlight: Tier? = nil

    enum Tier {
        case free
        case plus
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow
            HoloHairlineDivider()

            ForEach(HoloPlusBenefits.all) { benefit in
                benefitRow(benefit)
                HoloHairlineDivider()
            }
        }
    }

    // MARK: 表头

    private var headerRow: some View {
        HStack(spacing: 0) {
            Text("权益项")
                .font(.system(size: 12))
                .foregroundStyle(Color.holoToolTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            tierHeader(title: String(localized: "免费版"), tier: .free)
                .frame(width: 92)

            tierHeader(title: "Plus", tier: .plus)
                .frame(width: 96, alignment: .trailing)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func tierHeader(title: String, tier: Tier) -> some View {
        HStack(spacing: 4) {
            if tier == .plus && currentTierHighlight == .plus {
                Text("当前")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.holoToolOnAction)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.holoToolAction, in: Capsule())
            }

            Text(title)
                .font(.system(size: 12, weight: tier == .plus ? .semibold : .regular))
                .foregroundStyle(tier == .plus ? Color.holoToolAction : Color.holoToolTextSecondary)

            if tier == .free && currentTierHighlight == .free {
                Text("当前")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.holoToolInset, in: Capsule())
            }
        }
    }

    // MARK: 数据行

    private func benefitRow(_ benefit: HoloPlusBenefit) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(benefit.name)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color.holoToolText)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail = benefit.detail {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, benefit.detail == nil ? 0 : 4)

            valueCell(benefit.freeValue, isPlus: false)
                .frame(width: 92)

            valueCell(benefit.plusValue, isPlus: true)
                .frame(width: 96, alignment: .trailing)
        }
        .frame(minHeight: 40)
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func valueCell(_ value: HoloPlusBenefit.Value, isPlus: Bool) -> some View {
        switch value {
        case .text(let text):
            Text(text)
                .font(.system(size: 12.5, weight: isPlus ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(
                    isPlus
                        ? Color.holoToolAction
                        : (currentTierHighlight == .free ? Color.holoToolText : Color.holoToolTextSecondary)
                )
                .multilineTextAlignment(isPlus ? .trailing : .center)
                .fixedSize(horizontal: false, vertical: true)
        case .feature(let enabled):
            if enabled {
                Text("解锁")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.holoToolAction)
            } else {
                Text("—")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.6))
            }
        }
    }
}

// MARK: - 完整对比页（付费墙二级弹层）

/// 纯展示的 8 项权益对比页，由付费墙「查看全部 8 项权益对比」打开；只含原则说明，无单次扣分价目表。
struct HoloPlusComparisonView: View {
    @ObservedObject private var entitlementState = HoloEntitlementState.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    HoloPlusBenefitComparisonTable(
                        currentTierHighlight: entitlementState.isPlusActive ? .plus : .free
                    )

                    #if os(macOS)
                    Text("积分每月 1 日自动重置；识别失败以及后台自动整理均不扣分。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                    #else
                    Text("积分每月 1 日自动重置；识别失败、重复截图以及后台自动整理均不扣分。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                    #endif

                    Text("日常手动记账、待办、想法与习惯打卡永久免费，你的个人记录始终归你所有。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, HoloSpacing.md)
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            .navigationTitle("免费版与 Plus 权益对比")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: HoloToolbarPlacement.topBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.holoToolAction)
                }
            }
        }
    }
}
