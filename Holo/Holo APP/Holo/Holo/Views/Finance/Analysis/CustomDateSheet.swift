//
//  CustomDateSheet.swift
//  Holo
//
// 自定义起止日期日历（统计分析页时间筛选条里的「自定义」入口）。
// 统一走 HoloSheetScaffold 弹层底座（2026-12-01 对齐全 App 弹层与纸本规范）：
// 点两次自动完成：选开始 → 自动进入选结束 → 自动应用；底部保留贴底「完成」主按钮兜底。
// 日历头部 «/» 支持按年快跳，跨年不用逐月翻。
//

import SwiftUI

struct CustomDateSheet: View {
    @Environment(\.dismiss) var dismiss
    @Binding var startDate: Date
    @Binding var endDate: Date
    var onConfirm: (Date, Date) -> Void

    @State private var tempStartDate: Date
    @State private var tempEndDate: Date
    @State private var editingDate: EditingDate = .start
    /// 防止 dismiss 过程中重复触发应用
    @State private var hasApplied: Bool = false

    init(
        startDate: Binding<Date>,
        endDate: Binding<Date>,
        onConfirm: @escaping (Date, Date) -> Void
    ) {
        self._startDate = startDate
        self._endDate = endDate
        self.onConfirm = onConfirm
        _tempStartDate = State(initialValue: startDate.wrappedValue)
        _tempEndDate = State(initialValue: endDate.wrappedValue)
    }

    enum EditingDate {
        case start
        case end
    }

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "自定义起止日期"),
            onClose: { dismiss() },
            primaryTitle: String(localized: "完成"),
            primaryAction: { applyAndDismiss() },
            footerShowsDivider: false
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    phaseHint
                    dateRangeDisplay
                    HoloHairlineDivider()
                    datePickerSection
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, HoloSpacing.md)
                .padding(.bottom, HoloSpacing.lg)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .presentationDetents([.large])
    }

    // MARK: - 阶段提示

    private var phaseHint: some View {
        Text(editingDate == .start
             ? String(localized: "① 点击日历选择开始日期")
             : String(localized: "② 点击日历选择结束日期"))
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.holoPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 日期范围显示

    private var dateRangeDisplay: some View {
        HStack(spacing: HoloSpacing.sm) {
            DateDisplayCard(
                title: String(localized: "开始"),
                date: tempStartDate,
                isSelected: editingDate == .start
            ) {
                guard !hasApplied else { return }
                withAnimation(HoloAnimation.standard) {
                    editingDate = .start
                }
            }

            Image(systemName: "arrow.right")
                .holoIconSize(.xs, weight: .medium)
                .foregroundColor(.holoToolTextSecondary)

            DateDisplayCard(
                title: String(localized: "结束"),
                date: tempEndDate,
                isSelected: editingDate == .end
            ) {
                guard !hasApplied else { return }
                withAnimation(HoloAnimation.standard) {
                    editingDate = .end
                }
            }
        }
    }

    // MARK: - 日期选择器（范围月历）

    private var datePickerSection: some View {
        DateRangeCalendar(
            start: tempStartDate,
            end: tempEndDate
        ) { day in
            handleSelect(day)
        }
    }

    // MARK: - 选择处理

    /// 点击日历某一天：开始阶段 → 记录并自动进入结束阶段；结束阶段 → 记录并自动应用
    private func handleSelect(_ day: Date) {
        guard !hasApplied else { return }
        if editingDate == .start {
            tempStartDate = day
            withAnimation(HoloAnimation.standard) {
                editingDate = .end
            }
        } else {
            tempEndDate = day
            applyAndDismiss()
        }
    }

    // MARK: - 应用

    /// 应用所选范围并关闭：保证 start ≤ end，转成开区间 [start, end+1day)
    private func applyAndDismiss() {
        guard !hasApplied else { return }
        hasApplied = true

        var s = tempStartDate
        var e = tempEndDate
        if e < s { swap(&s, &e) }

        let calendar = Calendar.current
        let startDay = calendar.startOfDay(for: s)
        guard let endDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: e)) else {
            hasApplied = false
            return
        }

        onConfirm(startDay, endDay)
        dismiss()
    }
}

// MARK: - Date Display Card

/// 开始/结束日期槽位（对齐纸本轻描边语言）
struct DateDisplayCard: View {
    let title: String
    let date: Date
    var isSelected: Bool = false
    var onTap: (() -> Void)? = nil

    var body: some View {
        Button {
            onTap?()
        } label: {
            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundColor(isSelected ? .holoPrimary : .holoToolTextSecondary)

                Text(formatDate(date))
                    .font(.system(size: 14.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(.holoToolText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.holoPrimary.opacity(0.07) : Color.holoToolSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.holoPrimary.opacity(0.75) : Color.holoToolBorder,
                        lineWidth: isSelected ? 1 : 0.5
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func formatDate(_ date: Date) -> String {
        let df = DateFormatter()
        df.setLocalizedDateFormatFromTemplate("yMMMd")
        return df.string(from: date)
    }
}

// MARK: - Preview

#Preview {
    CustomDateSheet(
        startDate: .constant(Date().addingDays(-7)),
        endDate: .constant(Date())
    ) { _, _ in }
}
