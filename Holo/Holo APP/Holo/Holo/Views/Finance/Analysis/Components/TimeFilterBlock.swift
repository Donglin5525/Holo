//
//  TimeFilterBlock.swift
//  Holo
//
//  统计分析页顶部内联时间筛选条（2026-12-01 升级对齐 1.2 无卡纸本语言）：
//  点顶部日期胶囊在本条内联展开，不弹抽屉、不遮挡数据区；
//  「周 / 季度 / 月 / 年 / 自定义」统一为同一条五档灰轨白块分段控件，
//  点预设档位立即生效并收起，点「自定义」收起本条并打开自定义起止日历弹层。
//

import SwiftUI

struct TimeFilterBlock: View {
    @ObservedObject var state: FinanceAnalysisState
    /// 点档位/口径后收起本条
    var onSelection: () -> Void
    /// 打开自定义起止日历弹层
    var onCustomTap: () -> Void

    private static let options: [TimeRange] = [.week, .month, .quarter, .year, .custom]

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            // 五档统一灰轨白块分段：与页面内「支出/收入」「饼图/比例条」同款组件语言
            HStack(spacing: 1) {
                ForEach(Self.options) { range in
                    rangeSegment(range)
                }
            }
            .padding(2.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.holoToolInset)
            )

            if state.timeRange == .year && state.yearBasisSwitchAvailable {
                yearBasisRow
            }
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, HoloSpacing.xs)
        .padding(.bottom, HoloSpacing.sm)
        .background(Color.holoToolBackground)
        .overlay(alignment: .bottom) {
            HoloHairlineDivider()
        }
    }

    /// 档位分段按钮：预设档位点选即生效并收起；「自定义」同样高亮选中态并拉起日历弹层
    private func rangeSegment(_ range: TimeRange) -> some View {
        let isSelected = state.timeRange == range
        return Button {
            onSelection()
            if range == .custom {
                onCustomTap()
            } else {
                state.setTimeRange(range)
            }
        } label: {
            Text(range.displayName)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(isSelected ? Color.holoToolSurface : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(isSelected ? Color.holoToolBorder : .clear, lineWidth: 0.5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    /// 年档口径行（自然年/记账年，仅起始日≠1 时出现）：同款灰轨白块分段
    private var yearBasisRow: some View {
        HStack(spacing: HoloSpacing.sm) {
            Text("年度口径")
                .font(.system(size: 11.5))
                .foregroundColor(.holoToolTextSecondary)

            Spacer(minLength: HoloSpacing.xs)

            HStack(spacing: 1) {
                ForEach(FinanceYearBasis.allCases) { basis in
                    let isSelected = state.yearBasis == basis
                    Button {
                        onSelection()
                        state.setYearBasis(basis)
                    } label: {
                        Text(basis.displayName)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .foregroundColor(isSelected ? .holoToolText : .holoToolTextSecondary)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected ? Color.holoToolSurface : .clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(isSelected ? Color.holoToolBorder : .clear, lineWidth: 0.5)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.holoToolInset)
            )
        }
    }
}
