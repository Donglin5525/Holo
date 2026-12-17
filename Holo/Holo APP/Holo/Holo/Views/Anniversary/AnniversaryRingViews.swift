//
//  AnniversaryRingViews.swift
//  Holo
//
//  纪念日「年轮」视图：圆环标记 / 同心年轮图 / 逐年的话列表。
//  同一个橙色圆环贯穿整段仪式：开场印章的外沿 → 年轮里最新的一圈。
//

import SwiftUI

// MARK: - 年轮快照（视图只持值类型，不持托管对象，避免跨端同步删除后访问已失效对象）

nonisolated struct AnniversaryRingSnapshot: Identifiable, Equatable {
    let id: UUID
    let cycleIndex: Int
    let text: String
    let photoData: Data?
    let updatedAt: Date

    init(_ ring: AnniversaryRing) {
        id = ring.id
        cycleIndex = Int(ring.cycleIndex)
        text = ring.text
        photoData = ring.photoData
        updatedAt = ring.updatedAt
    }
}

// MARK: - 圆环标记

/// 橙色圆环（只画弧，不带文字）。progress 0...1
struct AnniversaryRingMark: View {
    var progress: CGFloat = 1
    var lineWidth: CGFloat = 3

    var body: some View {
        Circle()
            .trim(from: 0, to: progress)
            .stroke(Color.holoPrimary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(-90))
    }
}

// MARK: - 同心年轮图

/// 中心是起点，向外一圈一年。已写的圈是细实线，当前圈朱砂色并在落笔时画一遍（还没写则是一圈虚线邀请）。
struct AnniversaryRingsDiagram: View {

    /// 已过的周年总数（要画几圈）
    let totalCycles: Int
    /// 写过话的圈序
    let writtenCycles: Set<Int>
    /// 当前可写的圈序（朱砂色那一圈）
    let currentCycle: Int?
    var size: CGFloat = 180

    @State private var currentProgress: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let maxVisibleRings = 12

    /// 只画写过的圈和当前这一圈；没写的过往年份留白（58 年的生日不该满屏空圈）
    private var visibleCycles: [Int] {
        guard totalCycles >= 1 else { return [] }
        var cycles = writtenCycles
        if let currentCycle { cycles.insert(currentCycle) }
        return Array(cycles.sorted().suffix(Self.maxVisibleRings))
    }

    /// 第 i 圈（0 起）的直径；最外一圈留出「下一圈」的虚线位
    private func diameter(slot: Int, slots: Int) -> CGFloat {
        let inner: CGFloat = 20
        let outer = size - 14
        guard slots > 0 else { return inner }
        return inner + (outer - inner) * CGFloat(slot + 1) / CGFloat(slots + 1)
    }

    var body: some View {
        let cycles = visibleCycles
        ZStack {
            // 下一圈的占位（点状）
            Circle()
                .stroke(Color.holoToolBorder, style: StrokeStyle(lineWidth: 1, dash: [2, 5]))
                .frame(width: size - 4, height: size - 4)

            ForEach(Array(cycles.enumerated()), id: \.element) { slot, cycle in
                let d = diameter(slot: slot, slots: cycles.count)
                if cycle == currentCycle && writtenCycles.contains(cycle) {
                    AnniversaryRingMark(progress: currentProgress, lineWidth: 2)
                        .frame(width: d, height: d)
                } else if writtenCycles.contains(cycle) {
                    Circle()
                        .stroke(Color.holoToolTextSecondary.opacity(0.55), lineWidth: 1)
                        .frame(width: d, height: d)
                } else {
                    Circle()
                        .stroke(Color.holoToolBorder, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                        .frame(width: d, height: d)
                }
            }

            Circle()
                .fill(Color.holoAlmanacInk)
                .frame(width: 10, height: 10)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "年轮，共 \(totalCycles) 圈，写过 \(writtenCycles.count) 圈"))
        .onAppear { drawCurrent() }
        .onChange(of: writtenCycles) { _, _ in drawCurrent() }
    }

    private func drawCurrent() {
        guard let currentCycle, writtenCycles.contains(currentCycle) else {
            currentProgress = 0
            return
        }
        if reduceMotion {
            currentProgress = 1
        } else {
            currentProgress = 0
            withAnimation(AnniversaryRitualMotion.ringDraw) { currentProgress = 1 }
        }
    }
}

// MARK: - 年轮区块（图 + 逐年的话）

struct AnniversaryRingsSection: View {

    let startYear: Int
    let rings: [AnniversaryRingSnapshot]
    let totalCycles: Int
    let currentCycle: Int?
    /// 起点那一句（Anniversary.note）
    let startNote: String?
    var onTapCycle: (Int) -> Void

    private var writtenCycles: Set<Int> { Set(rings.filter { $0.cycleIndex >= 1 }.map(\.cycleIndex)) }

    /// 近的在前；当前圈没写时在最前面放一个待写位
    private var rows: [RingRowItem] {
        var result = rings.filter { $0.cycleIndex >= 1 }
            .sorted { $0.cycleIndex > $1.cycleIndex }
            .map { RingRowItem.written($0) }
        if let currentCycle, !writtenCycles.contains(currentCycle) {
            result.insert(.pending(currentCycle), at: 0)
        }
        return result
    }

    private enum RingRowItem: Identifiable {
        case written(AnniversaryRingSnapshot)
        case pending(Int)
        var id: String {
            switch self {
            case .written(let r): return r.id.uuidString
            case .pending(let c): return "pending-\(c)"
            }
        }
    }

    /// 没有任何可显示的内容时整块不出现：日子还没到（没有哪一圈可写）、也没写过、也没有起点那一句
    private var hasContent: Bool {
        totalCycles >= 1 || !rows.isEmpty || startNote?.isEmpty == false
    }

    var body: some View {
        if hasContent {
            VStack(alignment: .leading, spacing: 0) {
                Text(String(localized: "年 轮"))
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(2.2)
                    .foregroundColor(.holoToolTextSecondary)

                if totalCycles >= 1 {
                    HStack {
                        Spacer()
                        AnniversaryRingsDiagram(
                            totalCycles: totalCycles,
                            writtenCycles: writtenCycles,
                            currentCycle: currentCycle)
                        Spacer()
                    }
                    .padding(.vertical, HoloSpacing.lg)
                }

                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        rowView(row)
                        HoloHairlineDivider()
                    }
                    if let startNote, !startNote.isEmpty {
                        startRow(startNote)
                        HoloHairlineDivider()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: RingRowItem) -> some View {
        switch row {
        case .written(let ring):
            Button { onTapCycle(ring.cycleIndex) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    cycleLabel(ring.cycleIndex, highlight: ring.cycleIndex == currentCycle)
                    VStack(alignment: .leading, spacing: 8) {
                        if !ring.text.isEmpty {
                            Text(ring.text)
                                .font(.holoEditorialSerif(size: 15))
                                .lineSpacing(4)
                                .foregroundColor(.holoToolText)
                                .multilineTextAlignment(.leading)
                        }
                        #if canImport(UIKit)
                        if let data = ring.photoData, let image = UIImage(data: data) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(maxWidth: .infinity)
                                .frame(height: 120)
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        }
                        #endif
                    }
                    Spacer(minLength: 0)
                    yearLabel(ring.cycleIndex)
                }
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        case .pending(let cycle):
            Button { onTapCycle(cycle) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    cycleLabel(cycle, highlight: true)
                    Text(String(localized: "写下这一圈"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.holoToolText)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(Color.holoToolText.opacity(0.35)).frame(height: 1).offset(y: 3)
                        }
                    Spacer(minLength: 0)
                    yearLabel(cycle)
                }
                .padding(.vertical, 14)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func startRow(_ note: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(String(localized: "起"))
                .font(.holoEditorialSerif(size: 20))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 30, alignment: .leading)
            Text(note)
                .font(.holoEditorialSerif(size: 15))
                .lineSpacing(4)
                .foregroundColor(.holoToolTextSecondary)
            Spacer(minLength: 0)
            Text(String(startYear))
                .font(.system(size: 10.5))
                .tracking(1)
                .foregroundColor(.holoToolTextSecondary)
        }
        .padding(.vertical, 14)
    }

    private func cycleLabel(_ cycle: Int, highlight: Bool) -> some View {
        Text("\(cycle)")
            .font(.holoEditorialSerif(size: 22))
            .foregroundColor(highlight ? .holoPrimary : .holoToolText)
            .frame(width: 30, alignment: .leading)
    }

    private func yearLabel(_ cycle: Int) -> some View {
        Text(String(startYear + cycle))
            .font(.system(size: 10.5))
            .tracking(1)
            .foregroundColor(.holoToolTextSecondary)
    }
}
