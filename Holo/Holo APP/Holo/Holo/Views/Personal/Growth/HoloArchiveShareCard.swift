//
//  HoloArchiveShareCard.swift
//  Holo
//
//  「我的积累 · 案头书案」同源分享卡与分享弹层。
//  固定浅色暖纸 4:5 海报，支持「案头这一册 / 整排书架」双构图，
//  默认隐藏原文、零排名、零人格标签，页脚用人话写清 Holo 定位。
//

import SwiftUI

enum HoloArchiveShareStyle: String, CaseIterable, Identifiable {
    case desk   // 案头这一册（叠页手账）
    case shelf  // 整排书架（历年年卷 或 全年月册）

    var id: String { rawValue }
    var title: String {
        switch self {
        case .desk:  return String(localized: "案头这一册")
        case .shelf: return String(localized: "整排书架")
        }
    }
}

// MARK: - 4:5 暖纸分享卡本体

struct HoloArchiveShareCard: View {
    let snapshot: HoloArchiveSnapshot
    let scope: HoloArchiveScope
    let takenIndex: Int?
    let style: HoloArchiveShareStyle

    /// 画布 360×450pt，3x 导出 1080×1350（信息流黄金 4:5 比例）
    static let canvasSize = CGSize(width: 360, height: 450)
    private static let paperBg = Color(red: 0.984, green: 0.973, blue: 0.953)
    private static let stageBg = Color(red: 0.957, green: 0.933, blue: 0.890)
    private static let inkPrimary = Color(red: 0.114, green: 0.106, blue: 0.094)
    private static let inkSecondary = Color(red: 0.329, green: 0.302, blue: 0.267)
    private static let inkMuted = Color(red: 0.553, green: 0.518, blue: 0.471)
    private static let borderLine = Color(red: 0.114, green: 0.106, blue: 0.094).opacity(0.08)

    private var isLifetime: Bool {
        if case .lifetime = scope { return true }
        return false
    }

    private var activeYearVolume: HoloArchiveYearVolume? {
        switch scope {
        case .lifetime:
            let idx = takenIndex ?? max(0, snapshot.years.count - 1)
            return idx < snapshot.years.count ? snapshot.years[idx] : snapshot.years.last
        case .year(let y):
            return snapshot.yearVolume(y) ?? snapshot.years.last
        }
    }

    private var activeMonthVolume: HoloArchiveMonthVolume? {
        guard !isLifetime, let yVol = activeYearVolume else { return nil }
        let idx = takenIndex ?? max(0, yVol.months.count - 1)
        return idx < yVol.months.count ? yVol.months[idx] : yVol.months.last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection
            Spacer(minLength: 10)
            visualStage
            Spacer(minLength: 10)
            footerSection
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 20)
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height, alignment: .topLeading)
        .background(Self.paperBg)
        .environment(\.colorScheme, .light)
    }

    // MARK: - 顶部数字与刊头

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: kickerText)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .tracking(1.4)
                    .foregroundStyle(Self.inkMuted)
                Spacer()
                Text(rightMetaText)
                    .font(.holoEditorialSerif(size: 13, bold: false))
                    .foregroundStyle(Self.inkSecondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(verbatim: "\(heroNumber)")
                    .font(.holoHeroNumber(size: 38))
                    .foregroundStyle(Self.inkPrimary)
                Text(heroUnit)
                    .font(.holoEditorialSerif(size: 15, bold: false))
                    .foregroundStyle(Self.inkSecondary)
            }

            Text(subLineText)
                .font(.system(size: 12))
                .foregroundStyle(Self.inkMuted)
                .lineLimit(1)
        }
    }

    private var kickerText: String {
        switch style {
        case .shelf:
            if isLifetime { return "HOLO · LIFETIME ARCHIVE" }
            let y = activeYearVolume?.year ?? Calendar.current.component(.year, from: Date())
            return "HOLO · \(y) BOOKSHELF"
        case .desk:
            return isLifetime ? "HOLO · ANNUAL VOLUME" : "HOLO · MONTHLY VOLUME"
        }
    }

    private var rightMetaText: String {
        switch style {
        case .shelf:
            if isLifetime {
                return String(localized: "已装订 \(snapshot.years.count) 卷年刊")
            }
            let count = activeYearVolume?.months.count ?? 0
            return String(localized: "已装订 \(count) 册")
        case .desk:
            if isLifetime, let y = activeYearVolume?.year {
                return String(localized: "\(String(y)) 年度卷")
            }
            if let mo = activeMonthVolume {
                return String(localized: "\(String(mo.year)) 年 \(mo.month) 月")
            }
            return ""
        }
    }

    private var heroNumber: Int {
        switch style {
        case .shelf:
            return isLifetime ? snapshot.lifetimeDays : (activeYearVolume?.recordedDays ?? 0)
        case .desk:
            return isLifetime ? (activeYearVolume?.recordedDays ?? 0) : (activeMonthVolume?.recordedDays ?? 0)
        }
    }

    private var heroUnit: String {
        switch style {
        case .shelf:
            return isLifetime ? String(localized: "天累计") : String(localized: "天记录")
        case .desk:
            return String(localized: "页手账")
        }
    }

    private var subLineText: String {
        switch style {
        case .shelf:
            if isLifetime {
                return String(localized: "共 \(snapshot.lifetimeTotalRecords.formatted()) 条记录 · 一年年长成一排书")
            }
            let total = activeYearVolume?.totalRecords ?? 0
            return String(localized: "共 \(total.formatted()) 条记录 · 一年慢慢长成一排书")
        case .desk:
            if isLifetime, let v = activeYearVolume {
                return String(localized: "记账 \(v.transactionCount) 笔 · 打卡 \(v.habitCheckInDays) 天 · 完成 \(v.completedTaskCount) 项")
            }
            if let mo = activeMonthVolume {
                return String(localized: "记账 \(mo.transactionCount) 笔 · 打卡 \(mo.habitCheckInDays) 天 · 完成 \(mo.completedTaskCount) 项")
            }
            return ""
        }
    }

    // MARK: - 中央主物件（实体书架 或 实体叠页手账）

    private var visualStage: some View {
        VStack(spacing: 12) {
            if style == .shelf {
                shelfVisual
            } else {
                deskVisual
            }
            Text("默认隐藏原文 · 只展示记录厚度")
                .font(.system(size: 10.5))
                .foregroundStyle(Self.inkMuted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 205)
        .background(
            LinearGradient(colors: [Self.stageBg, Self.paperBg], startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Self.borderLine, lineWidth: 0.8)
        )
    }

    private var shelfVisual: some View {
        VStack(spacing: 0) {
            if isLifetime {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(snapshot.years.suffix(4)) { vol in
                        let pal = HoloArchiveVisual.palette(for: vol.spine)
                        let w = CGFloat(min(64, max(40, 34 + Int(Double(vol.recordedDays) * 0.1))))
                        let h = CGFloat(min(84, max(58, 54 + Int(Double(vol.recordedDays) * 0.09))))
                        ZStack {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(pal.cover)
                            VStack(spacing: 0) {
                                pal.obi.frame(height: 3.5).padding(.top, 6)
                                Spacer()
                                Text(verbatim: String(vol.year))
                                    .font(.holoEditorialSerif(size: 11.5, bold: true))
                                    .foregroundStyle(pal.text)
                                Spacer()
                                Text(verbatim: "\(vol.recordedDays)天")
                                    .font(.system(size: 8.5, design: .monospaced))
                                    .foregroundStyle(pal.text.opacity(0.8))
                                    .padding(.bottom, 5)
                            }
                        }
                        .frame(width: w, height: h)
                    }
                }
                .padding(.top, 8)
            } else if let yVol = activeYearVolume {
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(yVol.months) { mo in
                        let pal = HoloArchiveVisual.palette(for: mo.spine)
                        let w = CGFloat(min(21, max(15, 13 + Int(Double(mo.recordedDays) * 0.28))))
                        let h = CGFloat(min(78, max(48, 42 + mo.recordedDays)))
                        ZStack {
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(pal.cover)
                            VStack(spacing: 0) {
                                pal.obi.frame(height: 4).padding(.top, 5)
                                Spacer()
                                Text(verbatim: "\(mo.month)")
                                    .font(.system(size: 8, design: .monospaced))
                                    .foregroundStyle(pal.text.opacity(0.9))
                                    .padding(.bottom, 4)
                            }
                        }
                        .frame(width: w, height: h)
                    }
                }
                .padding(.top, 8)
            }

            HoloArchiveVisual.woodBoard(isDark: false)
                .frame(height: 6)
                .clipShape(Capsule())
        }
    }

    private var deskVisual: some View {
        let days = isLifetime ? (activeYearVolume?.recordedDays ?? 3) : (activeMonthVolume?.recordedDays ?? 3)
        let spine = isLifetime ? (activeYearVolume?.spine ?? .thought) : (activeMonthVolume?.spine ?? .thought)
        let pal = HoloArchiveVisual.palette(for: spine)
        let slices = HoloArchiveVisual.sliceCount(days: days, isYearVolume: isLifetime)
        let leftTitle: String = {
            if isLifetime, let y = activeYearVolume?.year {
                return String(localized: "\(String(y)) · 年度合订卷")
            }
            if let mo = activeMonthVolume {
                return String(localized: "\(String(mo.year)) · 第 \(String(format: "%02d", mo.month)) 册")
            }
            return "Holo"
        }()

        return VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(pal.cover)
                pal.obi.frame(width: 9)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 5))
                HStack {
                    Text(leftTitle)
                        .font(.holoEditorialSerif(size: 11.5, bold: false))
                        .foregroundStyle(pal.text)
                    Spacer()
                    Text(verbatim: "\(days) 页")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(pal.text.opacity(0.85))
                }
                .padding(.leading, 18)
                .padding(.trailing, 11)
            }
            .frame(height: 30)

            ZStack(alignment: .leading) {
                VStack(spacing: 1) {
                    ForEach(0..<slices, id: \.self) { idx in
                        ZStack(alignment: .trailing) {
                            Rectangle()
                                .fill(HoloArchiveVisual.pageTint(index: idx, total: slices, isDark: false))
                                .frame(height: 3)
                            if idx == 1 || idx == slices / 2 {
                                UnevenRoundedRectangle(bottomTrailingRadius: 2, topTrailingRadius: 2)
                                    .fill(idx == 1 ? HoloArchiveVisual.vermilion : HoloArchiveVisual.moss)
                                    .frame(width: 7, height: 4.5)
                                    .offset(x: 7)
                            }
                        }
                    }
                }
                .padding(.leading, 10)
                .padding(.vertical, 2)
                .background(Color(red: 0.910, green: 0.875, blue: 0.812))

                UnevenRoundedRectangle(bottomLeadingRadius: 4)
                    .fill(pal.obi)
                    .frame(width: 10)
                    .padding(.bottom, -3.5)
            }

            UnevenRoundedRectangle(bottomTrailingRadius: 3)
                .fill(pal.cover.opacity(0.9))
                .frame(height: 3.5)
                .padding(.leading, 9)
        }
        .padding(.horizontal, 16)
    }

    // MARK: - 底部品牌落款（说人话，一眼看懂 Holo 是做什么的）

    private var footerSection: some View {
        VStack(spacing: 12) {
            Rectangle().fill(Self.borderLine).frame(height: 0.8)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Holo")
                        .font(.holoEditorialSerif(size: 15, bold: true))
                        .foregroundStyle(Self.inkPrimary)
                    Text("记账 · 想法 · 习惯 · 任务")
                        .font(.system(size: 11))
                        .foregroundStyle(Self.inkMuted)
                }
                Spacer()
                Text(verbatim: "HOLO")
                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(HoloArchiveVisual.vermilion)
                    .frame(width: 34, height: 34)
                    .overlay(Circle().stroke(HoloArchiveVisual.vermilion.opacity(0.85), lineWidth: 1.2))
                    .rotationEffect(.degrees(-10))
            }
        }
    }
}

// MARK: - 分享弹层（支持切换构图 + 系统分享）

struct HoloArchiveShareSheet: View {
    let snapshot: HoloArchiveSnapshot
    let scope: HoloArchiveScope
    let takenIndex: Int?

    @State private var style: HoloArchiveShareStyle = .desk
    @Environment(\.dismiss) private var dismiss

    private var renderedImage: Image {
        let card = HoloArchiveShareCard(
            snapshot: snapshot,
            scope: scope,
            takenIndex: takenIndex,
            style: style
        )
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        #if canImport(UIKit)
        return renderer.uiImage.map { Image(uiImage: $0) } ?? Image(systemName: "photo")
        #else
        return renderer.nsImage.map { Image(nsImage: $0) } ?? Image(systemName: "photo")
        #endif
    }

    var body: some View {
        HoloSheetScaffold(title: String(localized: "分享我的积累"), onClose: { dismiss() }) {
            VStack(spacing: 16) {
                Picker("分享样式", selection: $style) {
                    ForEach(HoloArchiveShareStyle.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 8)

                let previewImage = renderedImage
                previewImage
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.holoToolBorder, lineWidth: 0.8)
                    )
                    .padding(.horizontal, HoloSpacing.xl)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .bottom) {
                        ShareLink(
                            item: previewImage,
                            preview: SharePreview(String(localized: "Holo 我的积累"), image: previewImage)
                        ) {
                            Label(String(localized: "分享这张卡片"), systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(HoloActionStyle(role: .primary))
                        .padding(.horizontal, HoloSpacing.page)
                        .padding(.vertical, 12)
                    }
            }
        }
    }
}
