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
        Array(repeating: GridItem(.flexible(), spacing: HoloSpacing.sm), count: isWide ? 4 : 2)
    }

    /// 正向习惯：进度条与「还差 N 个」只数它们；反向（少做型）习惯没有「打卡完成」语义，单独成行。
    private var positive: [HoloTodayHabitRow] { routine.allHabitRows.filter { !$0.isNegative } }
    private var pending: [HoloTodayHabitRow] { positive.filter { !$0.isDone } }
    private var done: [HoloTodayHabitRow] { positive.filter(\.isDone) }
    private var negative: [HoloTodayHabitRow] { routine.allHabitRows.filter(\.isNegative) }

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HoloSectionHeader("日常", showTopDivider: true) {
                Button("全部习惯") { onOpenHabits() }
                    .buttonStyle(.holoGhostInk)
            }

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
                if !positive.isEmpty {
                    progressHeader
                    if !pending.isEmpty {
                        LazyVGrid(columns: columns, spacing: HoloSpacing.sm) {
                            ForEach(pending) { pendingTile($0) }
                        }
                    }
                    if !done.isEmpty { doneRow }
                }
                if !negative.isEmpty { controlRow }
            }
        }
        .animation(HoloAnimation.quick, value: pending.map(\.id))
    }

    // MARK: - 进度

    private var progressHeader: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs + 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(pending.isEmpty ? "今天的日常都完成了" : "还差 \(pending.count) 个")
                    .holoText(.sectionTitle)
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Text("\(done.count)/\(positive.count)")
                    .holoText(.metadata)
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            HStack(spacing: 3) {
                ForEach(Array(positive.enumerated()), id: \.element.id) { index, _ in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(index < done.count ? Color.holoPrimary : Color.holoToolBorder)
                        .frame(height: 8)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("日常完成 \(done.count) / \(positive.count)")
        }
    }

    // MARK: - 没做的：放大成方块

    private func pendingTile(_ row: HoloTodayHabitRow) -> some View {
        Button {
            row.isMeasurable ? onSelectNumeric(row) : onToggleCheckIn(row)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(row.name)
                    .holoText(.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 2)
                HStack(spacing: 4) {
                    Image(systemName: row.isMeasurable ? "plus.circle" : "circle")
                        .holoIconSize(.sm, weight: .regular)
                    Text(pendingLabel(row))
                        .holoText(.metadata)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(HoloSpacing.sm + 4)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
            .overlay {
                RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                    .strokeBorder(Color.holoToolText, lineWidth: 1.25)
            }
            .contentShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("today-habit-tile-\(row.id.uuidString)")
    }

    private func pendingLabel(_ row: HoloTodayHabitRow) -> String {
        if row.isMeasurable {
            if let text = row.progressText, !text.isEmpty { return text }
            return "记一笔"
        }
        return "点一下打卡"
    }

    // MARK: - 做完的：折叠成一行

    private var doneRow: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            Text("已完成")
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
            FlowChips(items: done.map(\.id)) { id in
                if let row = done.first(where: { $0.id == id }) {
                    Button {
                        row.isMeasurable ? onSelectNumeric(row) : onToggleCheckIn(row)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.holoPrimary)
                            Text(doneLabel(row))
                                .holoText(.metadata)
                                .foregroundStyle(Color.holoToolText)
                        }
                        .padding(.horizontal, HoloSpacing.sm + 2)
                        .padding(.vertical, 6)
                        .background(Color.holoToolInset, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("today-habit-tile-\(row.id.uuidString)")
                }
            }
        }
    }

    private func doneLabel(_ row: HoloTodayHabitRow) -> String {
        if row.isMeasurable, let text = row.progressText, !text.isEmpty { return "\(row.name) \(text)" }
        return row.name
    }

    // MARK: - 反向习惯：今天要控制

    private var controlRow: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.xs) {
            Text("今天要控制")
                .holoText(.metadata)
                .foregroundStyle(Color.holoToolTextSecondary)
            FlowChips(items: negative.map(\.id)) { id in
                if let row = negative.first(where: { $0.id == id }) {
                    Button {
                        row.isMeasurable ? onSelectNumeric(row) : onToggleCheckIn(row)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "minus.circle")
                                .holoIconSize(.xs, weight: .regular)
                            Text(controlLabel(row))
                                .holoText(.metadata)
                        }
                        .foregroundStyle(Color.holoToolText)
                        .padding(.horizontal, HoloSpacing.sm + 2)
                        .padding(.vertical, 6)
                        .overlay { Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.75) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("today-habit-tile-\(row.id.uuidString)")
                }
            }
        }
    }

    private func controlLabel(_ row: HoloTodayHabitRow) -> String {
        if let text = row.progressText, !text.isEmpty { return "\(row.name) \(text)" }
        return row.name
    }
}

/// 自动换行的胶囊流（不依赖 Layout 协议以外的私有 API）。
private struct FlowChips<Content: View>: View {
    let items: [UUID]
    @ViewBuilder let content: (UUID) -> Content

    var body: some View {
        HabitChipFlowLayout(spacing: HoloSpacing.xs + 2) {
            ForEach(items, id: \.self) { content($0) }
        }
    }
}

private struct HabitChipFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxW: CGFloat = 0
        for v in subviews {
            let size = v.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { y += rowH + spacing; x = 0; rowH = 0 }
            x += size.width + spacing
            rowH = max(rowH, size.height)
            maxW = max(maxW, x - spacing)
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let size = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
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
