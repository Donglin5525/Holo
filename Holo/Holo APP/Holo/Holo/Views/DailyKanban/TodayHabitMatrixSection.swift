//
//  TodayHabitMatrixSection.swift
//  Holo
//
//  「今天」降噪日常区块（2026-12-07 方向 A · 纸本主舞台）+ 就地数值步进/录入抽屉。
//  - 去掉大标题「还差 N 个」与 8pt 粗分段条，改为单行「日常 x/y」+ 2pt 发丝进度轨；
//  - 未做习惯去掉 1.25pt 粗黑边框，改为无描边暖沙小瓷砖；已完成折成极淡细描边胶囊；
//  - 反向习惯收为紧凑低噪音提示行，不抢主体视线。
//

import SwiftUI

struct TodayHabitMatrixSection: View {
    let routine: HoloTodayRoutineSummary
    let isWide: Bool
    let onToggleCheckIn: (HoloTodayHabitRow) -> Void
    let onSelectNumeric: (HoloTodayHabitRow) -> Void
    let onOpenHabits: () -> Void

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: isWide ? 4 : 2)
    }

    /// 正向习惯：进度条与计数只数它们；反向（少做型）习惯没有「打卡完成」语义，单独收在底部轻提示。
    private var positive: [HoloTodayHabitRow] { routine.allHabitRows.filter { !$0.isNegative } }
    private var pending: [HoloTodayHabitRow] { positive.filter { !$0.isDone } }
    private var done: [HoloTodayHabitRow] { positive.filter(\.isDone) }
    private var negative: [HoloTodayHabitRow] { routine.allHabitRows.filter(\.isNegative) }

    private var progressFraction: Double {
        guard !positive.isEmpty else { return 0 }
        return Double(done.count) / Double(positive.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader

            if routine.allHabitRows.isEmpty {
                HStack {
                    Text("还没有设置日常习惯")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    Button("去设置") { onOpenHabits() }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .buttonStyle(.plain)
                }
                .padding(.vertical, 6)
            } else {
                if !positive.isEmpty {
                    HoloHairlineProgressTrack(
                        progress: progressFraction,
                        tint: Color.holoToolText,
                        height: 2
                    )
                    .padding(.bottom, 2)

                    if pending.isEmpty {
                        Text("今天的日常已全部完成")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.holoSuccessText)
                            .padding(.vertical, 4)
                    } else {
                        LazyVGrid(columns: columns, spacing: 8) {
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

    // MARK: - 头部

    private var sectionHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("日常")
                    .font(.system(size: 12.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Color.holoToolTextSecondary)
                if !positive.isEmpty {
                    Text("\(done.count)/\(positive.count)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolText)
                }
            }
            Spacer()
            Button("全部习惯 ›") { onOpenHabits() }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.holoToolTextSecondary)
                .buttonStyle(.plain)
        }
    }

    // MARK: - 未做习惯：轻量暖沙瓷砖（无粗黑边框）

    private func pendingTile(_ row: HoloTodayHabitRow) -> some View {
        Button {
            row.isMeasurable ? onSelectNumeric(row) : onToggleCheckIn(row)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 2)

                Text(pendingLabel(row))
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
            .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("today-habit-tile-\(row.id.uuidString)")
    }

    private func pendingLabel(_ row: HoloTodayHabitRow) -> String {
        if row.isMeasurable {
            if let text = row.progressText, !text.isEmpty { return "\(text) · 点此记录" }
            return "点此记录"
        }
        #if os(macOS)
        return "点击打卡"
        #else
        return "轻点打卡"
        #endif
    }

    // MARK: - 已完成：透明细描边轻胶囊

    private var doneRow: some View {
        HStack(alignment: .top, spacing: 6) {
            Text("已完成")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.holoToolTextSecondary)
                .fixedSize()
                .padding(.top, 5)

            FlowChips(items: done.map(\.id)) { id in
                if let row = done.first(where: { $0.id == id }) {
                    Button {
                        row.isMeasurable ? onSelectNumeric(row) : onToggleCheckIn(row)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.holoToolAction)
                            Text(doneLabel(row))
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .foregroundStyle(Color.holoToolTextSecondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .overlay {
                            Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("today-habit-tile-\(row.id.uuidString)")
                }
            }
        }
        .padding(.top, 2)
    }

    private func doneLabel(_ row: HoloTodayHabitRow) -> String {
        if row.isMeasurable, let text = row.progressText, !text.isEmpty { return "\(row.name) \(text)" }
        return row.name
    }

    // MARK: - 反向习惯：低噪音提示行

    private var controlRow: some View {
        FlowChips(items: negative.map(\.id)) { id in
            if let row = negative.first(where: { $0.id == id }) {
                Button {
                    row.isMeasurable ? onSelectNumeric(row) : onToggleCheckIn(row)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "minus.circle")
                            .holoIconSize(.xs, weight: .regular)
                        Text("今日留意：\(controlLabel(row))")
                            .font(.system(size: 11.5))
                    }
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("today-habit-tile-\(row.id.uuidString)")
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
        HabitChipFlowLayout(spacing: 6) {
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
            let fitted = v.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            let size = CGSize(width: min(fitted.width, width), height: fitted.height)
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
            let fitted = v.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let size = CGSize(width: min(fitted.width, bounds.width), height: fitted.height)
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
                        .onSubmit {
                            if let val = Double(inputText.trimmingCharacters(in: .whitespacesAndNewlines)), val >= 0 {
                                onSave(val)
                                dismiss()
                            }
                        }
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
        // 内容会超出现在的高度：补全屏档，底部不再被切掉
        .presentationDetents([.medium, .large])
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
