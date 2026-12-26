//
//  HoloArchiveDeskSection.swift
//  Holo
//
//  「我的积累 · 案头书案」核心交互组件：
//  上方壁龛书架（累计至今显示年度合订卷，单年显示 12 册月度手账），
//  取下原位留淡朱砂虚线空位，下方亚麻书案平放同色同腰封实体叠页手账，
//  支持手指划过书口拨页抽看真实记忆便签。
//

import SwiftUI

// MARK: - 书脊与书签视觉色盘（严格遵循暖纸基调，零裸系统灰）

enum HoloArchiveVisual {
    struct SpinePalette {
        let cover: Color
        let text: Color
        let obi: Color
    }

    static let vermilion = Color(red: 0.875, green: 0.325, blue: 0.169)  // #DF532B
    static let moss      = Color(red: 0.298, green: 0.459, blue: 0.361)  // #4C755C
    static let indigo    = Color(red: 0.278, green: 0.369, blue: 0.459)  // #475E75
    static let gold      = Color(red: 0.714, green: 0.561, blue: 0.322)  // #B68F52
    static let charcoal  = Color(red: 0.180, green: 0.165, blue: 0.145)  // #2E2A25

    static func palette(for style: HoloArchiveSpineStyle) -> SpinePalette {
        switch style {
        case .expense:
            return SpinePalette(
                cover: charcoal,
                text: Color(red: 0.965, green: 0.945, blue: 0.910),
                obi: vermilion
            )
        case .thought:
            return SpinePalette(
                cover: Color(red: 0.761, green: 0.318, blue: 0.188),
                text: Color(red: 1.0, green: 0.973, blue: 0.949),
                obi: Color(red: 0.169, green: 0.153, blue: 0.137)
            )
        case .habit:
            return SpinePalette(
                cover: Color(red: 0.310, green: 0.416, blue: 0.341),
                text: Color(red: 0.957, green: 0.969, blue: 0.957),
                obi: Color(red: 0.851, green: 0.808, blue: 0.737)
            )
        case .task:
            return SpinePalette(
                cover: indigo,
                text: Color(red: 0.949, green: 0.965, blue: 0.980),
                obi: Color(red: 0.784, green: 0.698, blue: 0.545)
            )
        case .balanced:
            return SpinePalette(
                cover: Color(red: 0.902, green: 0.867, blue: 0.816),
                text: Color(red: 0.169, green: 0.153, blue: 0.137),
                obi: moss
            )
        }
    }

    static func accentColor(_ accent: HoloArchiveTabAccent) -> Color {
        switch accent {
        case .vermilion: return vermilion
        case .moss:      return moss
        case .gold:      return gold
        case .indigo:    return indigo
        }
    }

    static func sliceCount(days: Int, isYearVolume: Bool) -> Int {
        if isYearVolume {
            return min(22, max(4, Int((Double(days) / 13.0).rounded())))
        }
        return min(20, max(3, Int((Double(days) * 0.72).rounded())))
    }

    static func pageTint(index: Int, total: Int, isDark: Bool) -> Color {
        let ratio = Double(index) / Double(max(1, total - 1))
        if isDark {
            let r = 0.24 - ratio * 0.04
            let g = 0.22 - ratio * 0.045
            let b = 0.19 - ratio * 0.05
            return Color(red: r, green: g, blue: b)
        }
        let r = (250.0 - ratio * 13.0) / 255.0
        let g = (245.0 - ratio * 17.0) / 255.0
        let b = (236.0 - ratio * 23.0) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    static func nicheBackground(isDark: Bool) -> LinearGradient {
        if isDark {
            return LinearGradient(
                colors: [Color(red: 0.13, green: 0.12, blue: 0.11), Color(red: 0.16, green: 0.15, blue: 0.135)],
                startPoint: .top, endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color(red: 0.937, green: 0.906, blue: 0.855), Color(red: 0.969, green: 0.949, blue: 0.914)],
            startPoint: .top, endPoint: .bottom
        )
    }

    static func deskBackground(isDark: Bool) -> LinearGradient {
        if isDark {
            return LinearGradient(
                colors: [Color(red: 0.15, green: 0.14, blue: 0.125), Color(red: 0.12, green: 0.115, blue: 0.105)],
                startPoint: .top, endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color(red: 0.965, green: 0.941, blue: 0.902), Color(red: 0.984, green: 0.973, blue: 0.953)],
            startPoint: .top, endPoint: .bottom
        )
    }

    static func woodBoard(isDark: Bool) -> LinearGradient {
        if isDark {
            return LinearGradient(
                colors: [Color(red: 0.28, green: 0.25, blue: 0.21), Color(red: 0.20, green: 0.175, blue: 0.145)],
                startPoint: .top, endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color(red: 0.898, green: 0.855, blue: 0.784), Color(red: 0.757, green: 0.686, blue: 0.576)],
            startPoint: .top, endPoint: .bottom
        )
    }
}

// MARK: - 书架 × 案头一体化舞台

struct HoloArchiveDeskSection: View {
    let snapshot: HoloArchiveSnapshot
    let scope: HoloArchiveScope
    @Binding var takenIndex: Int?
    @Binding var activePageIndex: Int?
    let onDrillToYear: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isDark: Bool { colorScheme == .dark }

    private var isLifetime: Bool {
        if case .lifetime = scope { return true }
        return false
    }

    private var currentYearVolume: HoloArchiveYearVolume? {
        switch scope {
        case .lifetime:
            return nil
        case .year(let y):
            return snapshot.yearVolume(y) ?? snapshot.years.last
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            shelfNiche
            woodLedge
            deskSurface
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.holoToolBorder, lineWidth: 0.8)
        )
    }

    // MARK: - 上半部：书架壁龛

    private var shelfNiche: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(shelfTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                Spacer()
                Text(takenIndex == nil
                     ? String(localized: "点任意一册取到案头")
                     : String(localized: "点空位放回 · 点他册切换"))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.8))
            }

            if isLifetime {
                yearBookshelfRow
            } else if let yearVol = currentYearVolume {
                monthBookshelfRow(yearVol)
            }
        }
        .padding(.top, 14)
        .padding(.horizontal, 14)
        .padding(.bottom, 0)
        .background(HoloArchiveVisual.nicheBackground(isDark: isDark))
    }

    private var shelfTitle: String {
        switch scope {
        case .lifetime:
            return String(localized: "历年合订书架")
        case .year(let y):
            return String(localized: "\(String(y)) 全年书架")
        }
    }

    private var yearBookshelfRow: some View {
        let vols = snapshot.years
        let nextYear = (vols.last?.year ?? Calendar.current.component(.year, from: Date())) + 1
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(Array(vols.enumerated()), id: \.element.id) { idx, vol in
                    let w = CGFloat(min(74, max(44, 36 + Int(Double(vol.recordedDays) * 0.13))))
                    let h = CGFloat(min(76, max(58, 54 + Int(Double(vol.recordedDays) * 0.08))))
                    if takenIndex == idx {
                        takenSlot(label: String(vol.year), width: w, height: h)
                    } else {
                        yearBookSpine(vol: vol, width: w, height: h) {
                            selectBook(idx)
                        }
                    }
                }
                futureSlot(label: String(nextYear), width: 48, height: 62)
            }
            .padding(.horizontal, 4)
            .padding(.top, 8)
            .frame(minHeight: 84, alignment: .bottom)
        }
    }

    private func monthBookshelfRow(_ yearVol: HoloArchiveYearVolume) -> some View {
        let months = yearVol.months
        let lastMonth = months.last?.month ?? 0
        let futureCount = min(2, max(0, 12 - months.count))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(months.enumerated()), id: \.element.id) { idx, mo in
                    let w = CGFloat(min(26, max(19, 15 + Int(Double(mo.recordedDays) * 0.36))))
                    let h = CGFloat(min(68, max(46, 40 + mo.recordedDays)))
                    if takenIndex == idx {
                        takenSlot(label: "\(mo.month)", width: w, height: h)
                    } else {
                        monthBookSpine(mo: mo, width: w, height: h) {
                            selectBook(idx)
                        }
                    }
                }
                ForEach(0..<futureCount, id: \.self) { offset in
                    let nextM = ((lastMonth + offset) % 12) + 1
                    futureSlot(label: "\(nextM)", width: 18, height: 50)
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 8)
            .frame(minHeight: 78, alignment: .bottom)
        }
    }

    private func yearBookSpine(vol: HoloArchiveYearVolume, width: CGFloat, height: CGFloat, onTap: @escaping () -> Void) -> some View {
        let pal = HoloArchiveVisual.palette(for: vol.spine)
        return Button(action: onTap) {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(pal.cover)
                VStack(spacing: 0) {
                    pal.obi.frame(height: 4).padding(.top, 7)
                    Spacer(minLength: 4)
                    Text(verbatim: String(vol.year))
                        .font(.holoEditorialSerif(size: 12, bold: true))
                        .foregroundStyle(pal.text)
                    Spacer(minLength: 4)
                    pal.obi.opacity(0.45).frame(height: 2)
                    Text(verbatim: "\(vol.recordedDays)天")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(pal.text.opacity(0.8))
                        .padding(.vertical, 4)
                }
            }
            .frame(width: width, height: height)
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(Color.black.opacity(0.14), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "\(String(vol.year)) 年卷，记录 \(vol.recordedDays) 天"))
    }

    private func monthBookSpine(mo: HoloArchiveMonthVolume, width: CGFloat, height: CGFloat, onTap: @escaping () -> Void) -> some View {
        let pal = HoloArchiveVisual.palette(for: mo.spine)
        return Button(action: onTap) {
            ZStack {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(pal.cover)
                VStack(spacing: 0) {
                    pal.obi.frame(height: 4.5).padding(.top, 6)
                    Spacer()
                    Text(verbatim: "\(mo.month)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(pal.text.opacity(0.92))
                        .padding(.bottom, 4)
                }
            }
            .frame(width: width, height: height)
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .stroke(Color.black.opacity(0.14), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "\(mo.month) 月册，记录 \(mo.recordedDays) 天"))
    }

    private func takenSlot(label: String, width: CGFloat, height: CGFloat) -> some View {
        Button {
            withAnimation(HoloAnimation.resolved(.snappy(duration: 0.28), reduceMotion: reduceMotion)) {
                takenIndex = nil
            }
        } label: {
            VStack(spacing: 4) {
                Spacer()
                Circle()
                    .fill(HoloArchiveVisual.vermilion)
                    .frame(width: 4, height: 4)
                Text(verbatim: label)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HoloArchiveVisual.vermilion)
                    .padding(.bottom, 5)
            }
            .frame(width: width, height: height)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(HoloArchiveVisual.vermilion.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .stroke(HoloArchiveVisual.vermilion.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5]))
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "点此放回书架"))
    }

    private func futureSlot(label: String, width: CGFloat, height: CGFloat) -> some View {
        VStack {
            Spacer()
            Text(verbatim: label)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(Color.holoToolTextSecondary.opacity(0.55))
                .padding(.bottom, 5)
        }
        .frame(width: width, height: height)
        .overlay(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .stroke(Color.holoToolBorder.opacity(0.75), style: StrokeStyle(lineWidth: 0.9, dash: [3, 2.5]))
        )
        .accessibilityHidden(true)
    }

    private var woodLedge: some View {
        HoloArchiveVisual.woodBoard(isDark: isDark)
            .frame(height: 8)
            .overlay(alignment: .top) {
                Color.white.opacity(isDark ? 0.08 : 0.45).frame(height: 1)
            }
    }

    // MARK: - 下半部：温润亚麻书案 + 实体平放手账

    private var deskSurface: some View {
        VStack(spacing: 0) {
            if let idx = takenIndex {
                if isLifetime, idx < snapshot.years.count {
                    let vol = snapshot.years[idx]
                    HoloArchiveNotebookBody(
                        title: String(localized: "\(String(vol.year)) 年卷"),
                        subtitle: String(localized: "\(vol.recordedDays) 页 · 含 \(vol.months.count) 册月度手账"),
                        coverLeft: String(localized: "\(String(vol.year)) · 年度合订卷"),
                        coverRight: String(localized: "\(vol.recordedDays) 天"),
                        badgeText: vol.badgeText,
                        days: vol.recordedDays,
                        isYearVolume: true,
                        spine: vol.spine,
                        highlights: vol.highlights,
                        bills: vol.transactionCount,
                        habits: vol.habitCheckInDays,
                        tasks: vol.completedTaskCount,
                        activePageIndex: $activePageIndex,
                        onPutBack: {
                            withAnimation(HoloAnimation.resolved(.snappy(duration: 0.28), reduceMotion: reduceMotion)) {
                                takenIndex = nil
                            }
                        },
                        onDrillToYear: { onDrillToYear(vol.year) }
                    )
                } else if let yearVol = currentYearVolume, idx < yearVol.months.count {
                    let mo = yearVol.months[idx]
                    let wordPart = mo.wordCount > 0 ? String(localized: " · 约 \(mo.wordCount.formatted()) 字") : ""
                    HoloArchiveNotebookBody(
                        title: String(localized: "\(mo.month) 月手账"),
                        subtitle: String(localized: "\(mo.recordedDays) 页\(wordPart)"),
                        coverLeft: String(localized: "\(String(mo.year)) · 第 \(String(format: "%02d", mo.month)) 册"),
                        coverRight: String(localized: "\(mo.recordedDays) 天"),
                        badgeText: mo.badgeText,
                        days: mo.recordedDays,
                        isYearVolume: false,
                        spine: mo.spine,
                        highlights: mo.highlights,
                        bills: mo.transactionCount,
                        habits: mo.habitCheckInDays,
                        tasks: mo.completedTaskCount,
                        activePageIndex: $activePageIndex,
                        onPutBack: {
                            withAnimation(HoloAnimation.resolved(.snappy(duration: 0.28), reduceMotion: reduceMotion)) {
                                takenIndex = nil
                            }
                        },
                        onDrillToYear: nil
                    )
                }
            } else {
                VStack(spacing: 6) {
                    Text(isLifetime ? String(localized: "历年合订卷都已归位书架") : String(localized: "所有月册都已归位书架"))
                        .font(.holoEditorialSerif(size: 15, bold: true))
                        .foregroundStyle(Color.holoToolText)
                    Text(isLifetime
                         ? String(localized: "点击上方书架里的任意一卷，就能取下来平放在案头，细看那一年的厚度。")
                         : String(localized: "点击上方书架里的任意一册，就能取下来平放在案头，细看这个月叠起的厚度。"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 28)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(HoloArchiveVisual.deskBackground(isDark: isDark))
    }

    private func selectBook(_ idx: Int) {
        withAnimation(HoloAnimation.resolved(.snappy(duration: 0.28), reduceMotion: reduceMotion)) {
            takenIndex = idx
            activePageIndex = nil
        }
    }
}

// MARK: - 实体平放叠页手账（支持手指拨页 + 书签抽看）

private struct HoloArchiveNotebookBody: View {
    let title: String
    let subtitle: String
    let coverLeft: String
    let coverRight: String
    let badgeText: String
    let days: Int
    let isYearVolume: Bool
    let spine: HoloArchiveSpineStyle
    let highlights: [HoloArchivePageHighlight]
    let bills: Int
    let habits: Int
    let tasks: Int
    @Binding var activePageIndex: Int?
    let onPutBack: () -> Void
    let onDrillToYear: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    private var isDark: Bool { colorScheme == .dark }
    private var palette: HoloArchiveVisual.SpinePalette { HoloArchiveVisual.palette(for: spine) }
    private var sliceCount: Int { HoloArchiveVisual.sliceCount(days: days, isYearVolume: isYearVolume) }

    private var highlightByIndex: [Int: HoloArchivePageHighlight] {
        var map: [Int: HoloArchivePageHighlight] = [:]
        for item in highlights {
            let idx = min(sliceCount - 1, max(0, Int((item.position * Double(max(1, sliceCount - 1))).rounded())))
            if map[idx] == nil { map[idx] = item }
        }
        return map
    }

    private var resolvedActiveIndex: Int {
        if let idx = activePageIndex, idx >= 0, idx < sliceCount {
            return idx
        }
        return highlightByIndex.keys.sorted().first ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            topBar
            physicalBook
            scrubHint
            slipCard
        }
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.holoEditorialSerif(size: 17, bold: true))
                    .foregroundStyle(Color.holoToolText)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                if let onDrillToYear {
                    Button(action: onDrillToYear) {
                        Text("翻看各月 →")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HoloArchiveVisual.vermilion)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(HoloArchiveVisual.vermilion.opacity(0.11), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Button(action: onPutBack) {
                    Text("放回 ↑")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var physicalBook: some View {
        let totalPagesHeight = CGFloat(sliceCount) * 5.0 + 4.0
        return VStack(spacing: 0) {
            // 硬壳顶封
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(palette.cover)
                HStack(spacing: 0) {
                    palette.obi.frame(width: 11)
                    Rectangle()
                        .fill(Color.black.opacity(0.22))
                        .frame(width: 1.5)
                    Spacer()
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                HStack {
                    Text(coverLeft)
                        .font(.holoEditorialSerif(size: 12.5, bold: false))
                        .foregroundStyle(palette.text)
                    Spacer()
                    Text(coverRight)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.text.opacity(0.86))
                }
                .padding(.leading, 20)
                .padding(.trailing, 12)
            }
            .frame(height: 34)

            // 左侧包布圆脊 + 右侧叠页切面
            ZStack(alignment: .leading) {
                VStack(spacing: 1.5) {
                    ForEach(0..<sliceCount, id: \.self) { idx in
                        pageSliceRow(index: idx)
                    }
                }
                .padding(.leading, 12)
                .padding(.vertical, 2)
                .background(isDark ? Color(red: 0.18, green: 0.165, blue: 0.145) : Color(red: 0.910, green: 0.875, blue: 0.812))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = min(max(value.location.y / max(1, totalPagesHeight), 0), 0.999)
                            let target = min(sliceCount - 1, max(0, Int(ratio * Double(sliceCount))))
                            if activePageIndex != target {
                                activePageIndex = target
                            }
                        }
                )

                // 左侧包布书脊覆盖到底部封底
                UnevenRoundedRectangle(bottomLeadingRadius: 6)
                    .fill(palette.obi)
                    .frame(width: 11)
                    .padding(.bottom, -4)
            }

            // 封底硬壳
            UnevenRoundedRectangle(bottomTrailingRadius: 4)
                .fill(palette.cover.opacity(0.9))
                .frame(height: 4)
                .padding(.leading, 10)
        }
        .padding(.horizontal, 12)
    }

    private func pageSliceRow(index: Int) -> some View {
        let isActive = index == resolvedActiveIndex
        let isNear = abs(index - resolvedActiveIndex) == 1
        let hit = highlightByIndex[index]
        let xOffset: CGFloat = isActive ? 13 : (isNear ? 4 : 0)

        return ZStack(alignment: .trailing) {
            RoundedRectangle(cornerRadius: 1)
                .fill(isActive
                      ? (isDark ? Color(red: 0.34, green: 0.31, blue: 0.27) : Color(red: 1.0, green: 0.992, blue: 0.976))
                      : HoloArchiveVisual.pageTint(index: index, total: sliceCount, isDark: isDark))
                .frame(height: 3.5)
                .overlay(alignment: .bottom) {
                    Color.black.opacity(isDark ? 0.25 : 0.06).frame(height: 0.5)
                }

            if let hit {
                UnevenRoundedRectangle(bottomTrailingRadius: 2.5, topTrailingRadius: 2.5)
                    .fill(HoloArchiveVisual.accentColor(hit.accent))
                    .frame(width: 10, height: 5.5)
                    .offset(x: 10)
            }
        }
        .offset(x: xOffset)
        .animation(.interactiveSpring(response: 0.22, dampingFraction: 0.8), value: resolvedActiveIndex)
    }

    private var scrubHint: some View {
        HStack {
            Text("滑过纸页或点书签抽看")
            Spacer()
            Text(badgeText)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
        .padding(.horizontal, 4)
    }

    private var slipCard: some View {
        let hit = highlightByIndex[resolvedActiveIndex]
        let pageNo = max(1, days - Int((Double(resolvedActiveIndex) / Double(max(1, sliceCount - 1)) * Double(max(0, days - 1))).rounded()))
        let dotColor = hit.map { HoloArchiveVisual.accentColor($0.accent) } ?? palette.obi
        let dateText = hit?.dateLabel ?? String(localized: "第 \(pageNo) 页")
        let tagText = hit?.tagLabel ?? (isYearVolume ? String(localized: "年度日常页") : String(localized: "日常留痕"))
        let bodyText = hit?.excerpt ?? String(localized: "正是这 \(days) 个平常日子的随手一记，把整本手账一页页叠出了现在的厚度。")

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                    Text(dateText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
                Spacer()
                Text(tagText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(dotColor)
            }

            Text(bodyText)
                .font(.system(size: 13))
                .lineSpacing(3)
                .foregroundStyle(Color.holoToolText)
                .fixedSize(horizontal: false, vertical: true)

            Rectangle()
                .fill(Color.holoToolBorder.opacity(0.7))
                .frame(height: 0.5)
                .padding(.top, 2)

            HStack(spacing: 12) {
                Text(String(localized: "记账 \(bills) 笔"))
                Text(String(localized: "打卡 \(habits) 天"))
                Text(String(localized: "完成 \(tasks) 项"))
            }
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(Color.holoToolTextSecondary)
        }
        .padding(12)
        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.holoToolBorder, lineWidth: 0.7)
        )
    }
}
