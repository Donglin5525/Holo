// 我的积累：个人页与长廊共用的成长总览。
// 2026-11-23 审美七项 P4：主标题/区块标题改思源宋体（holoEditorialSerif），
// metadata 行换刊头（HoloIssueKicker）+ 0.5pt 细线；数字保持 New York 衬线。
import SwiftUI

struct HoloGrowthView: View {
    @ObservedObject var service: HoloGrowthService = .shared
    @StateObject private var archiveStore: HoloArchiveStore
    @State private var scope: HoloArchiveScope = .lifetime
    @State private var takenIndex: Int?
    @State private var activePageIndex: Int?
    @State private var showRules = false
    @State private var showShare = false
    @State private var selectedEvent: HoloGrowthMilestone?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // P6 纸色随时间变化：导航栏底色要与页面同一张纸
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(HoloPaperSettings.daylightKey) private var daylightPaperEnabled = true
    private let showsBackButton: Bool
    let onOpenModule: @MainActor @Sendable (DeepLinkTarget) -> Void

    init(
        service: HoloGrowthService? = nil,
        archiveStore: HoloArchiveStore? = nil,
        showsBackButton: Bool = true,
        onOpenModule: @escaping @MainActor @Sendable (DeepLinkTarget) -> Void = { DeepLinkState.shared.navigate(to: $0) }
    ) {
        self.service = service ?? .shared
        _archiveStore = StateObject(wrappedValue: archiveStore ?? HoloArchiveStore())
        self.showsBackButton = showsBackButton
        self.onOpenModule = onOpenModule
    }

    private var activePaperColor: Color {
        HoloDaylightPaperBackground.currentPaper(
            isDark: colorScheme == .dark,
            isEnabled: daylightPaperEnabled
        )
    }

    private var currentYearNumber: Int {
        Calendar.current.component(.year, from: Date())
    }

    var body: some View {
        VStack(spacing: 0) {
            HoloPageHeader(
                title: String(localized: "我的积累"),
                style: .compact,
                onBack: showsBackButton ? { dismiss() } : nil,
                topInset: 8,
                backgroundColor: activePaperColor
            ) {
                HStack(spacing: 8) {
                    if let archive = archiveStore.snapshot, archive.lifetimeDays > 0 {
                        Button {
                            showShare = true
                        } label: {
                            Text("分享")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color.holoToolText)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.holoToolInset, in: Capsule())
                                .overlay(Capsule().stroke(Color.holoToolBorder, lineWidth: 0.7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("growth.share")
                    }
                    HoloIconButton(systemName: "info.circle", title: "积累统计说明", showsSurface: true) {
                        showRules = true
                    }
                }
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    if service.snapshot == nil || service.isDownloading || service.errorMessage != nil {
                        HoloGrowthStatusView(service: service)
                    }

                    if let archive = archiveStore.snapshot {
                        if archive.lifetimeDays == 0 {
                            emptyArchiveView
                        } else {
                            scopeBar(archive)
                            masthead(archive)
                            HoloArchiveDeskSection(
                                snapshot: archive,
                                scope: scope,
                                takenIndex: $takenIndex,
                                activePageIndex: $activePageIndex,
                                onDrillToYear: { year in
                                    switchScope(to: .year(year), archive: archive)
                                }
                            )
                            moduleSummaryCard(archive)
                            topicsCard(archive)
                            pauseReturnCard(archive)
                            if !service.milestones.isEmpty {
                                milestoneStrip
                            }
                        }

                        Button { showRules = true } label: {
                            Text("根据本机记录统计 · 查看口径")
                                .holoText(.metadata)
                                .foregroundStyle(Color.holoToolTextSecondary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                    } else if archiveStore.isLoading {
                        ProgressView("正在整理你的书架")
                            .holoText(.supporting)
                            .frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .holoContentColumn(paintsBackground: false)
            }
            .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .holoDaylightPaper()
        #if canImport(UIKit)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .swipeBackToDismiss(isEnabled: showsBackButton, ignoreNavigationStack: true) { dismiss() }
        .sheet(isPresented: $showRules) { HoloGrowthRulesView(service: service) }
        .sheet(item: $selectedEvent) { event in
            NavigationStack { HoloGrowthMilestoneView(event: event, service: service) }
        }
        .sheet(isPresented: $showShare) {
            if let archive = archiveStore.snapshot {
                HoloArchiveShareSheet(
                    snapshot: archive,
                    scope: scope,
                    takenIndex: takenIndex
                )
            }
        }
        .task {
            await archiveStore.load()
            syncInitialSelection()
        }
        .task {
            await service.refresh()
        }
        .refreshable {
            await service.refresh()
            await archiveStore.load()
            syncInitialSelection()
        }
        .accessibilityIdentifier("growth.overview")
    }

    // MARK: - 时间尺度切换与默认选书

    private func syncInitialSelection() {
        guard let archive = archiveStore.snapshot, !archive.years.isEmpty else {
            takenIndex = nil
            return
        }
        switch scope {
        case .lifetime:
            if takenIndex == nil || (takenIndex ?? 0) >= archive.years.count {
                takenIndex = archive.years.count - 1
            }
        case .year(let y):
            if let yVol = archive.yearVolume(y) {
                if takenIndex == nil || (takenIndex ?? 0) >= yVol.months.count {
                    takenIndex = max(0, yVol.months.count - 1)
                }
            } else {
                scope = .lifetime
                takenIndex = archive.years.count - 1
            }
        }
    }

    private func switchScope(to newScope: HoloArchiveScope, archive: HoloArchiveSnapshot) {
        withAnimation(HoloAnimation.resolved(.snappy(duration: 0.28), reduceMotion: reduceMotion)) {
            scope = newScope
            activePageIndex = nil
            switch newScope {
            case .lifetime:
                takenIndex = archive.years.isEmpty ? nil : archive.years.count - 1
            case .year(let y):
                if let yVol = archive.yearVolume(y), !yVol.months.isEmpty {
                    takenIndex = yVol.months.count - 1
                } else {
                    takenIndex = nil
                }
            }
        }
    }

    private func scopeBar(_ archive: HoloArchiveSnapshot) -> some View {
        let yearsDesc = archive.years.reversed()
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                scopeButton(title: String(localized: "累计至今"), target: .lifetime, archive: archive)
                ForEach(Array(yearsDesc)) { yVol in
                    let title = yVol.year == currentYearNumber
                        ? String(localized: "今年 · \(String(yVol.year))")
                        : String(localized: "\(String(yVol.year)) 年")
                    scopeButton(title: title, target: .year(yVol.year), archive: archive)
                }
            }
            .padding(3)
        }
        .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.holoToolBorder, lineWidth: 0.6)
        )
    }

    private func scopeButton(title: String, target: HoloArchiveScope, archive: HoloArchiveSnapshot) -> some View {
        let isSelected = scope == target
        return Button {
            switchScope(to: target, archive: archive)
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.holoToolText : Color.holoToolTextSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isSelected ? Color.holoToolSurface : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 刊头大数字

    private func masthead(_ archive: HoloArchiveSnapshot) -> some View {
        let kicker: String
        let days: Int
        let pill: String
        let sub: String

        switch scope {
        case .lifetime:
            let startText = archive.firstRecordDate.map { date -> String in
                let c = Calendar.current.dateComponents([.year, .month], from: date)
                return String(format: "%04d.%02d 起", c.year ?? currentYearNumber, c.month ?? 1)
            } ?? ""
            kicker = startText.isEmpty ? String(localized: "累计至今") : String(localized: "累计至今 · \(startText)")
            days = archive.lifetimeDays
            pill = String(localized: "已装订 \(archive.years.count) 卷年刊")
            if let idx = takenIndex, idx < archive.years.count {
                sub = String(localized: "正在翻阅 \(String(archive.years[idx].year)) 卷")
            } else {
                sub = String(localized: "全部年卷在架")
            }
        case .year(let y):
            let yVol = archive.yearVolume(y) ?? archive.years.last
            kicker = String(localized: "\(String(y)) 年度藏书")
            days = yVol?.recordedDays ?? 0
            pill = String(localized: "已装订 \(yVol?.months.count ?? 0) / 12 册")
            if let yVol, let idx = takenIndex, idx < yVol.months.count {
                sub = String(localized: "正在翻阅 \(yVol.months[idx].month) 月册")
            } else {
                sub = String(localized: "全年书册在架")
            }
        }

        return HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kicker)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoToolTextSecondary)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(verbatim: days.formatted())
                        .font(.holoHeroNumber(size: 38))
                        .foregroundStyle(Color.holoToolText)
                        .contentTransition(.numericText())
                    Text("天")
                        .font(.holoEditorialSerif(size: 15, bold: false))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(pill)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.holoToolInset, in: Capsule())
                Text(sub)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoToolTextSecondary.opacity(0.85))
            }
        }
        .padding(.horizontal, 2)
    }

    // MARK: - 四模块统计

    private func moduleSummaryCard(_ archive: HoloArchiveSnapshot) -> some View {
        let title: String
        let total: Int
        let tx: Int
        let thoughts: Int
        let habits: Int
        let tasks: Int

        switch scope {
        case .lifetime:
            title = String(localized: "累计都在记什么")
            total = archive.lifetimeTotalRecords
            tx = archive.lifetimeTransactionCount
            thoughts = archive.lifetimeThoughtCount
            habits = archive.lifetimeHabitDays
            tasks = archive.lifetimeTaskCount
        case .year(let y):
            let yVol = archive.yearVolume(y)
            title = String(localized: "\(String(y)) 年都在记什么")
            total = yVol?.totalRecords ?? 0
            tx = yVol?.transactionCount ?? 0
            thoughts = yVol?.thoughtCount ?? 0
            habits = yVol?.habitCheckInDays ?? 0
            tasks = yVol?.completedTaskCount ?? 0
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.holoEditorialSerif(size: 15, bold: true))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                Text(String(localized: "共 \(total.formatted()) 条记录"))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoToolTextSecondary)
            }
            HStack(spacing: 8) {
                moduleCell(value: tx, label: String(localized: "记账笔"), color: HoloArchiveVisual.charcoal)
                moduleCell(value: thoughts, label: String(localized: "想法条"), color: HoloArchiveVisual.vermilion)
                moduleCell(value: habits, label: String(localized: "打卡天"), color: HoloArchiveVisual.moss)
                moduleCell(value: tasks, label: String(localized: "完成项"), color: HoloArchiveVisual.indigo)
            }
        }
        .padding(16)
        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.holoToolBorder, lineWidth: 0.7)
        )
    }

    private func moduleCell(value: Int, label: String, color: Color) -> some View {
        VStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(verbatim: value.formatted())
                .font(.holoHeroNumber(size: 17))
                .foregroundStyle(Color.holoToolText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.holoToolTextSecondary)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background(Color.holoToolInset.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 常写的话题（本地标签）

    @ViewBuilder
    private func topicsCard(_ archive: HoloArchiveSnapshot) -> some View {
        let resolved: ([HoloArchiveTopicCount], String) = {
            switch scope {
            case .lifetime:
                return (archive.lifetimeTopics, String(localized: "累计至今 · 本地标签"))
            case .year(let y):
                return (archive.yearVolume(y)?.topics ?? [], String(localized: "\(String(y)) 年 · 本地标签"))
            }
        }()
        let topics = resolved.0
        let meta = resolved.1

        if !topics.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("常写的话题")
                        .font(.holoEditorialSerif(size: 15, bold: true))
                        .foregroundStyle(Color.holoToolText)
                    Spacer()
                    Text(meta)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoToolTextSecondary)
                }

                HoloArchiveFlowLayout(spacing: 8) {
                    ForEach(Array(topics.enumerated()), id: \.element.id) { idx, topic in
                        let isTop = idx < 2
                        HStack(spacing: 5) {
                            Text("#\(topic.name)")
                                .font(.system(size: 12.5))
                            Text(verbatim: "\(topic.count)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(isTop ? HoloArchiveVisual.vermilion : Color.holoToolTextSecondary)
                        }
                        .foregroundStyle(isTop ? HoloArchiveVisual.vermilion : Color.holoToolText)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(isTop ? HoloArchiveVisual.vermilion.opacity(0.10) : Color.holoToolInset.opacity(0.7))
                        )
                        .overlay(
                            Capsule()
                                .stroke(isTop ? HoloArchiveVisual.vermilion.opacity(0.24) : Color.holoToolBorder, lineWidth: 0.7)
                        )
                    }
                }
            }
            .padding(16)
            .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.holoToolBorder, lineWidth: 0.7)
            )
        }
    }

    // MARK: - 停顿与回归

    private func pauseReturnCard(_ archive: HoloArchiveSnapshot) -> some View {
        let title: String
        let detail: String

        switch scope {
        case .lifetime:
            if archive.lifetimeDays <= 7 {
                title = String(localized: "刚刚翻开第一册")
                detail = String(localized: "已经留下 \(archive.lifetimeDays) 天的痕迹，手账正在一页页变厚。")
            } else if archive.lifetimePauseCount == 0 {
                title = String(localized: "累计走过 \(archive.lifetimeDays) 个记录日")
                detail = String(localized: "记录节奏一直很稳，没有长时间中断过。")
            } else {
                title = String(localized: "累计断过 \(archive.lifetimePauseCount) 次，\(archive.lifetimePauseCount) 次都回来了")
                detail = String(localized: "最长空过 \(archive.lifetimeLongestGapDays) 天，哪怕隔了一阵没打开，翻开下一页依然接着写。")
            }
        case .year(let y):
            let yVol = archive.yearVolume(y)
            let pauses = yVol?.pauseCount ?? 0
            let longest = yVol?.longestGapDays ?? 0
            let days = yVol?.recordedDays ?? 0
            if days <= 7 {
                title = String(localized: "\(String(y)) 年刚刚起笔")
                detail = String(localized: "前 \(days) 天都留下了痕迹，这一册手账已经起头。")
            } else if pauses == 0 {
                title = String(localized: "\(String(y)) 年一共记了 \(days) 天")
                detail = String(localized: "节奏很稳，没有长时间断档。")
            } else {
                title = String(localized: "\(String(y)) 年断过 \(pauses) 次，\(pauses) 次都回来了")
                detail = String(localized: "最长隔了 \(longest) 天，之后依然顺手接上了记录。")
            }
        }

        return VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.holoEditorialSerif(size: 14.5, bold: true))
                .foregroundStyle(Color.holoToolText)
            Text(detail)
                .font(.system(size: 12.5))
                .lineSpacing(3)
                .foregroundStyle(Color.holoToolTextSecondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.holoToolInset.opacity(0.75), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.holoToolBorder, lineWidth: 0.6)
        )
    }

    // MARK: - 走过的里程碑（保留既有能力零损耗）

    private var milestoneStrip: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("走过的里程碑")
                    .font(.holoEditorialSerif(size: 15, bold: true))
                    .foregroundStyle(Color.holoToolText)
                Spacer()
                if service.milestones.count > 3 {
                    NavigationLink { HoloGrowthHistoryView(service: service) } label: {
                        Text("查看全部")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            ForEach(Array(service.milestones.prefix(3))) { event in
                Button { selectedEvent = event } label: {
                    HoloGrowthMilestoneRow(event: event)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.holoToolBorder, lineWidth: 0.7)
        )
    }

    // MARK: - 零记录静谧空态（不放写入 CTA，保持藏书室调性）

    private var emptyArchiveView: some View {
        VStack(spacing: 14) {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(1...4, id: \.self) { idx in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(Color.holoToolBorder, style: StrokeStyle(lineWidth: 1, dash: [3, 2.5]))
                        .frame(width: 24, height: CGFloat(46 + idx * 5))
                }
            }
            .padding(.top, 12)
            HoloArchiveVisual.woodBoard(isDark: colorScheme == .dark)
                .frame(width: 180, height: 6)
                .clipShape(Capsule())

            Text("书架已经备好，等你翻开第一页")
                .font(.holoEditorialSerif(size: 17, bold: true))
                .foregroundStyle(Color.holoToolText)
                .padding(.top, 4)

            Text("日常记下的一笔账、一条想法、一次打卡或完成的待办，都会在这里自动装订成册。")
                .font(.system(size: 13))
                .foregroundStyle(Color.holoToolTextSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
        }
        .padding(.vertical, 36)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .background(Color.holoToolSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.holoToolBorder, lineWidth: 0.7)
        )
    }
}

// MARK: - 轻量自动换行流式布局（用于常写的话题）

private struct HoloArchiveFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct HoloGrowthHero: View {
    let days: Int
    var isSyncing = false
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 64
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // P4 刊头：替代原 metadata 行「日子里的小小积累」
            issueKicker
            if days == 0 {
                Text(isSyncing ? "正在接收你的记录" : "从第一笔开始积累")
                    .font(.holoEditorialSerif(size: HoloGrowthSerifMetrics.heroTitle, bold: true))
                    .lineSpacing(2)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("记录了").font(.holoEditorialSerif(size: HoloGrowthSerifMetrics.heroTitle, bold: true))
                        Text(days.formatted()).font(.system(size: numberSize, weight: .regular, design: .serif)).contentTransition(.numericText())
                        Text("天").font(.holoEditorialSerif(size: HoloGrowthSerifMetrics.heroUnit, bold: true))
                    }
                    Text("累计记录 \(days) 天")
                        .font(.holoEditorialSerif(size: HoloGrowthSerifMetrics.heroTitle, bold: true))
                        .lineSpacing(2)
                }
            }
            Text(days == 0 ? (isSyncing ? "本机还没有可统计的记录，同步后会在这里更新。" : "不用做很多，留下一点就很好。") : "那些看似平常的日子，都留下了痕迹。")
                .holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    /// 刊头 + 0.5pt 细线（P4 #2）：细线与下方内容间距 HoloSpacing.md
    ///（本 VStack 间距 12 + 底部补 HoloSpacing.xs = 16）。
    private var issueKicker: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            HoloIssueKicker(date: Date())
            Rectangle()
                .fill(Color.holoToolBorder)
                .frame(height: 0.5)
        }
        .padding(.bottom, HoloSpacing.xs)
    }
}

/// 「我的积累」宋体标题的局部排版尺寸（2026-11-23 审美七项 P4）。
enum HoloGrowthSerifMetrics {
    /// 主标题（原 pageTitle 档 28pt 的衬线等档）
    static let heroTitle: CGFloat = 28
    /// 主标题里的量词「天」
    static let heroUnit: CGFloat = 20
    /// 各区块标题（原黑体 sectionTitle/body 档改衬线 17pt）
    static let sectionTitle: CGFloat = 17
}

struct HoloGrowthMetricRow: View {
    let progress: HoloGrowthProgress
    var showChevron = true
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                symbol
                Text(progress.metric.title).holoText(.body)
                Spacer(minLength: 12)
                value
                if showChevron { Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.holoToolTextSecondary) }
            }
            VStack(alignment: .leading, spacing: 8) {
                Label(progress.metric.title, systemImage: progress.metric.icon).holoText(.body)
                value
            }
        }
        .foregroundStyle(Color.holoToolText)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(progress.metric.title) \(progress.count) \(progress.metric.unit)")
    }
    private var value: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(progress.count.formatted()).holoText(.amount).monospacedDigit()
            Text(progress.metric.unit).holoText(.metadata).foregroundStyle(Color.holoToolTextSecondary)
        }
    }
    private var symbol: some View {
        Image(systemName: progress.metric.icon)
            .font(.system(size: 18)).foregroundStyle(Color.holoToolTextSecondary)
            .frame(width: 36, height: 36)
            .background(Color.holoToolInset, in: RoundedRectangle(cornerRadius: 11))
            .accessibilityHidden(true)
    }
}

struct HoloGrowthNextStop: View {
    let progress: HoloGrowthProgress
    var body: some View {
        if let target = progress.nextThreshold {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("下一站").holoText(.metadata)
                    Spacer()
                    Image(systemName: "flag").accessibilityHidden(true)
                }.foregroundStyle(Color.holoToolAction)
                Text(progress.metric.milestoneTitle(target))
                    .font(.holoEditorialSerif(size: HoloGrowthSerifMetrics.sectionTitle, bold: true))
                Text("还差 \(target - progress.count) \(progress.metric.unit)，慢慢积累就好。")
                    .holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
                ProgressView(value: Double(progress.count), total: Double(target))
                    .tint(Color.holoToolAction)
                    .accessibilityLabel("\(progress.metric.title)，下一站 \(target) \(progress.metric.unit)")
                HStack {
                    Text("\(progress.count) / \(target) \(progress.metric.unit)")
                    Spacer()
                    if progress.metric != .thought { Text("不需要连续") }
                }.holoText(.metadata).foregroundStyle(Color.holoToolTextSecondary)
            }
            .padding(20)
            .background(Color.holoToolAction.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
        }
    }
}

struct HoloGrowthStatusView: View {
    @ObservedObject var service: HoloGrowthService = .shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if service.isDownloading {
                Label("iCloud 正在同步，先展示本机已有积累；数字会随同步更新。", systemImage: "icloud.and.arrow.down")
                    .holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
            } else if service.snapshot == nil && service.errorMessage == nil {
                ProgressView("正在整理你的积累").holoText(.supporting)
            }
            if let message = service.errorMessage {
                Text(message).holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
                Button("重试") { Task { await service.refresh() } }.frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct HoloGrowthEntryView: View {
    @ObservedObject var service: HoloGrowthService = .shared
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("我的积累", systemImage: "leaf").holoText(.body).fontWeight(.medium)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.holoToolTextSecondary)
            }
            if let snapshot = service.snapshot {
                let used = snapshot.progress.filter { $0.count > 0 }
                if used.isEmpty {
                    Text("每一次记录，都从这里开始。")
                        .holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
                } else if compact {
                    Text("已记录 \(snapshot.recordedDays) 天 · 查看积累")
                        .holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(used) { progress in entryNumber(progress) }
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(used) { progress in entryNumber(progress) }
                        }
                    }
                    if let event = service.milestones.first {
                        Divider()
                        Label(event.title, systemImage: event.metric.icon)
                            .holoText(.metadata).foregroundStyle(Color.holoToolAction)
                    }
                }
            } else {
                Text(service.errorMessage == nil ? "正在整理你的积累" : "暂时没能整理积累，点此重试")
                    .holoText(.supporting).foregroundStyle(Color.holoToolTextSecondary)
            }
        }
        .padding(compact ? 12 : 20)
        .foregroundStyle(Color.holoToolText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .holoSurface()
        .contentShape(Rectangle())
        .accessibilityIdentifier("growth.entry")
    }
    private func entryNumber(_ progress: HoloGrowthProgress) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(progress.count.formatted()).holoText(.amount).monospacedDigit()
                Text(progress.metric.unit).holoText(.metadata)
            }
            Text(progress.metric.title).holoText(.metadata).foregroundStyle(Color.holoToolTextSecondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
