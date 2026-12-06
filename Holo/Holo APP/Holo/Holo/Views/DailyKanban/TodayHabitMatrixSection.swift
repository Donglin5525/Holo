//
//  TodayHabitMatrixSection.swift
//  Holo
//
//  新版「今天」全量日常习惯方阵 + 就地数值步进/录入抽屉。
//  严格遵循反 AI 味规范：不使用圆体数字、不加裸阴影、不用旧白卡。
//

import SwiftUI

struct TodayHabitMatrixSection: View {
    let routine: HoloTodayRoutineSummary
    let isWide: Bool
    let onToggleCheckIn: (HoloTodayHabitRow) -> Void
    let onSelectNumeric: (HoloTodayHabitRow) -> Void
    let onOpenHabits: () -> Void

    private var columns: [GridItem] {
        let count = isWide ? 4 : 3
        return Array(repeating: GridItem(.flexible(), spacing: HoloSpacing.xs + 2), count: count)
    }

    private var detailText: String {
        if routine.habitTotal > 0 {
            return "\(routine.habitCompleted)/\(routine.habitTotal)"
        }
        return "\(routine.allHabitRows.count)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HoloSectionHeader("日常习惯", detail: detailText, showTopDivider: true)

            if routine.allHabitRows.isEmpty {
                HoloCardlessRow(showsDivider: false) {
                    HStack {
                        Text("还没有设置日常习惯")
                            .holoText(.supporting)
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Spacer()
                        Button("去设置") { onOpenHabits() }
                            .buttonStyle(.holoGhostInk)
                    }
                }
            } else {
                LazyVGrid(columns: columns, spacing: HoloSpacing.xs + 2) {
                    ForEach(routine.allHabitRows) { row in
                        habitTile(row)
                    }
                }

                HStack {
                    Spacer()
                    Button("管理全部习惯") { onOpenHabits() }
                        .buttonStyle(.holoGhostInk)
                }
            }
        }
    }

    private func habitTile(_ row: HoloTodayHabitRow) -> some View {
        let filledBackground: Color = (row.isDone && !row.isNegative)
            ? Color.holoToolInset
            : Color.holoToolSurface
        let borderColor: Color = (row.isDone && !row.isNegative)
            ? Color.holoRuleStrong
            : Color.holoToolBorder

        return Button {
            if row.isMeasurable {
                onSelectNumeric(row)
            } else {
                onToggleCheckIn(row)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Image(systemName: statusIconName(for: row))
                        .holoIconSize(.sm, weight: .medium)
                        .foregroundStyle(statusIconColor(for: row))
                    Spacer(minLength: 4)
                    if row.isNegative {
                        Text("减")
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                }

                Spacer(minLength: 4)

                Text(row.name)
                    .holoText(.supporting)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)

                Text(statusLabel(for: row))
                    .holoText(.metadata)
                    .monospacedDigit()
                    .foregroundStyle(row.isDone ? Color.holoToolText : Color.holoToolTextSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, HoloSpacing.sm + 2)
            .padding(.vertical, HoloSpacing.sm + 2)
            .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
            .background(filledBackground)
            .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            }
            .contentShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("today-habit-tile-\(row.id.uuidString)")
    }

    private func statusIconName(for row: HoloTodayHabitRow) -> String {
        if row.isMeasurable {
            return row.isDone ? "checkmark.circle.fill" : "plus.circle"
        }
        if row.isNegative {
            return row.isDone ? "minus.circle.fill" : "minus.circle"
        }
        return row.isDone ? "checkmark.circle.fill" : "circle"
    }

    private func statusIconColor(for row: HoloTodayHabitRow) -> Color {
        if row.isNegative && row.isDone {
            return Color.holoToolWarning
        }
        if row.isDone {
            return Color.holoToolAction
        }
        return Color.holoToolTextSecondary
    }

    private func statusLabel(for row: HoloTodayHabitRow) -> String {
        if row.isMeasurable {
            if let text = row.progressText, !text.isEmpty {
                return text
            }
            return "记一笔"
        }
        return row.isDone ? "已记" : "待记"
    }
}

// MARK: - 数值习惯就地录入抽屉

struct TodayNumericInputSheet: View {
    let row: HoloTodayHabitRow
    let onSave: (Double) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var inputText: String = ""
    @State private var stepValue: Double = 0
    @FocusState private var isFieldFocused: Bool

    private var stepIncrement: Double {
        row.isMeasurement ? 0.1 : 1.0
    }

    private var quickSteps: [Double] {
        row.isMeasurement ? [-0.2, -0.1, 0.1, 0.2] : [1, 5, 10, 20]
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: HoloSpacing.lg) {
                VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                    Text(row.name)
                        .holoText(.sectionTitle)
                        .foregroundStyle(Color.holoToolText)
                    Text(row.isMeasurement ? "记录当前数值（直接覆盖当日最新测算）" : "记录本次新增数量（自动累计到今日）")
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolTextSecondary)
                }

                HStack(spacing: HoloSpacing.md) {
                    Button {
                        adjustStep(by: -stepIncrement)
                    } label: {
                        Image(systemName: "minus")
                            .holoIconSize(.md, weight: .semibold)
                            .frame(width: 44, height: 44)
                            .background(Color.holoToolSurface)
                            .clipShape(Circle())
                            .overlay { Circle().strokeBorder(Color.holoToolBorder, lineWidth: 0.75) }
                    }
                    .buttonStyle(.plain)

                    TextField("0", text: $inputText)
                        .focused($isFieldFocused)
                        .font(.system(size: 32, weight: .semibold))
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        #if canImport(UIKit)
                        .keyboardType(.decimalPad)
                        #endif
                        .padding(.vertical, HoloSpacing.sm + 4)
                        .frame(maxWidth: .infinity)
                        .background(Color.holoToolSurface)
                        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                                .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                        }

                    Button {
                        adjustStep(by: stepIncrement)
                    } label: {
                        Image(systemName: "plus")
                            .holoIconSize(.md, weight: .semibold)
                            .frame(width: 44, height: 44)
                            .background(Color.holoToolSurface)
                            .clipShape(Circle())
                            .overlay { Circle().strokeBorder(Color.holoToolBorder, lineWidth: 0.75) }
                    }
                    .buttonStyle(.plain)
                }

                if let unit = row.unitText, !unit.isEmpty {
                    Text("单位：\(unit)")
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolTextSecondary)
                }

                HStack(spacing: HoloSpacing.xs) {
                    ForEach(quickSteps, id: \.self) { delta in
                        Button(delta > 0 ? "+\(formattedDelta(delta))" : formattedDelta(delta)) {
                            adjustStep(by: delta)
                        }
                        .buttonStyle(.holoSecondary)
                    }
                }

                Spacer()

                Button("保存记录") {
                    if let val = Double(inputText.trimmingCharacters(in: .whitespacesAndNewlines)), val >= 0 {
                        onSave(val)
                        dismiss()
                    }
                }
                .buttonStyle(.holoPrimaryFullWidth)
                .disabled(Double(inputText.trimmingCharacters(in: .whitespacesAndNewlines)) == nil)
            }
            .padding(HoloSpacing.lg)
            .background(Color.holoToolBackground.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if row.isMeasurement, let current = row.todayValue {
                    stepValue = current
                    inputText = formattedNumber(current)
                } else {
                    stepValue = row.isMeasurement ? 0 : 1
                    inputText = row.isMeasurement ? "" : "1"
                }
                isFieldFocused = true
            }
        }
        .presentationDetents([.medium])
    }

    private func adjustStep(by delta: Double) {
        let base = Double(inputText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? stepValue
        let next = max(0, ((base + delta) * 100).rounded() / 100)
        stepValue = next
        inputText = formattedNumber(next)
    }

    private func formattedNumber(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.005 {
            return "\(Int(value.rounded()))"
        }
        return String(format: "%.1f", value)
    }

    private func formattedDelta(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.005 {
            return "\(Int(value.rounded()))"
        }
        return String(format: "%.1f", value)
    }
}
