//
//  AnniversaryDetailView.swift
//  Holo
//
//  纪念日详情页 —— 纸本「年轮册」：一个大数字 + 逐年留下的话。
//  当天首次进入先放暗幕开场（翻牌 → 印章 → 彩带），再褪成这张纸页。
//

import SwiftUI
import CoreData

struct AnniversaryDetailView: View {

    // @ObservedObject：NSManagedObject 属性变化自动驱动刷新，
    // 编辑 sheet 保存后详情页能立即反映新数据
    @ObservedObject var anniversary: Anniversary
    var onBack: () -> Void

    private var repository: AnniversaryRepository { AnniversaryRepository.shared }

    @State private var showEdit = false
    @State private var showShare = false
    @State private var writeTarget: WriteTarget?
    @State private var rings: [AnniversaryRingSnapshot] = []
    @State private var showOpening: Bool

    private struct WriteTarget: Identifiable {
        let cycle: Int
        var id: Int { cycle }
    }

    init(anniversary: Anniversary, onBack: @escaping () -> Void) {
        _anniversary = ObservedObject(wrappedValue: anniversary)
        self.onBack = onBack
        _showOpening = State(initialValue: anniversary.isRenderable && anniversary.isToday && !AnniversaryOpeningLedger.hasPlayed(anniversary.id))
    }

    var body: some View {
        ZStack {
            Color.holoToolBackground.ignoresSafeArea()

            if anniversary.isRenderable {
                VStack(spacing: 0) {
                    topBar
                    ScrollView(showsIndicators: false) {
                        page
                            .padding(.horizontal, HoloSpacing.lg)
                            .padding(.bottom, HoloSpacing.xl)
                    }
                    footerArea
                }
            }

            if showOpening {
                AnniversaryOpeningCeremony(
                    title: anniversary.title,
                    headline: openingHeadline,
                    targetDays: anniversary.date <= Date() ? anniversary.totalDaysSinceStart : 0,
                    tier: openingTier,
                    stampTop: stampTop,
                    stampBottom: stampBottom,
                    onFinished: finishOpening)
                .transition(.opacity)
                .zIndex(5)
            }
        }
        #if canImport(UIKit)
        .navigationBarHidden(true)
        #endif
        .swipeBackToDismiss(ignoreNavigationStack: true) {
            onBack()
        }
        .onAppear {
            reloadRings()
            if !showOpening { HapticManager.light() }
        }
        // 纪念日被删除（如在编辑表单里删除）时自动关闭详情页，避免展示已删数据
        .onReceive(NotificationCenter.default.publisher(for: .anniversaryDataDidChange)) { _ in
            if anniversary.isSoftDeleted || anniversary.isArchived {
                onBack()
            } else {
                reloadRings()
            }
        }
        .sheet(isPresented: $showEdit) {
            AddAnniversarySheet(editingAnniversary: anniversary)
        }
        .sheet(isPresented: $showShare) {
            AnniversaryShareSheet(card: makeShareCard(), tint: themeColor)
        }
        .sheet(item: $writeTarget) { target in
            AnniversaryWriteRingSheet(
                anniversaryId: anniversary.id,
                cycle: target.cycle,
                heading: writeHeading(cycle: target.cycle),
                onSaved: ringSaved)
        }
    }

    // MARK: - 顶部栏

    private var topBar: some View {
        HStack {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.holoToolText)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(String(localized: "返回"))
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
        .padding(.horizontal, HoloSpacing.sm)
    }

    // MARK: - 页面主体

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(fullDateLabel)
                .font(.system(size: 11, weight: .semibold))
                .tracking(2.2)
                .foregroundColor(.holoToolTextSecondary)
                .padding(.top, HoloSpacing.md)

            HStack(spacing: 8) {
                iconView
                Text(anniversary.title)
                    .font(.holoEditorialSerif(size: 22))
                    .foregroundColor(.holoToolText)
                    .lineLimit(2)
            }
            .padding(.top, 10)

            hero
                .padding(.top, HoloSpacing.lg)

            Text(heroCaption)
                .font(.system(size: 13))
                .foregroundColor(.holoToolTextSecondary)
                .padding(.top, 8)

            if !anniversary.repeatYearly, let note = anniversary.note, !note.isEmpty {
                Text(note)
                    .font(.holoEditorialSerif(size: 15))
                    .lineSpacing(5)
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.top, HoloSpacing.md)
            }

            if anniversary.isToday { memoryQuotes }

            if anniversary.repeatYearly {
                AnniversaryRingsSection(
                    startYear: Calendar.current.component(.year, from: anniversary.date),
                    rings: rings,
                    totalCycles: currentCycle ?? 0,
                    currentCycle: currentCycle,
                    startNote: anniversary.note,
                    onTapCycle: { writeTarget = WriteTarget(cycle: $0) })
                .padding(.top, HoloSpacing.xl)
            } else {
                milestoneBlock
            }

            if !linkedTasks.isEmpty {
                Text(String(localized: "已生成 \(linkedTasks.count) 条关联任务"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .padding(.top, HoloSpacing.lg)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var iconView: some View {
        Group {
            if EmojiCatalog.isEmojiIcon(anniversary.icon) {
                Text(anniversary.icon).font(.system(size: 20))
            } else {
                Image(systemName: anniversary.icon)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundColor(.holoToolText)
            }
        }
    }

    // MARK: 主角数字

    private var hero: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(heroNumber)
                .font(.holoHeroNumber(size: heroNumber.count > 4 ? 72 : 96))
                .monospacedDigit()
                .foregroundColor(.holoToolText)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .contentTransition(.numericText())
            if !heroUnit.isEmpty {
                Text(heroUnit)
                    .font(.holoEditorialSerif(size: 22))
                    .tracking(4)
                    .foregroundColor(.holoToolText)
            }
        }
    }

    /// 当天：周年数 / 岁数；平时：倒数或累计天数
    private var heroNumber: String {
        if anniversary.isToday {
            if anniversary.repeatYearly, let cycle = currentCycle { return "\(cycle)" }
            return String(localized: "今天")
        }
        return "\(anniversary.displayDays)"
    }

    private var heroUnit: String {
        if anniversary.isToday {
            guard anniversary.repeatYearly, currentCycle != nil else { return "" }
            return anniversary.anniversaryType == .birthday ? String(localized: "岁") : String(localized: "周年")
        }
        switch anniversary.displayMode {
        case .countdown(let days): return days == 0 ? "" : String(localized: "天后")
        case .elapsed: return String(localized: "天")
        }
    }

    private var heroCaption: String {
        if anniversary.isToday {
            let total = String(anniversary.totalDaysSinceStart)   // 先转字符串：直接插值会带千分位「1,096」
            return anniversary.totalDaysSinceStart > 0 ? String(localized: "第 \(total) 天") : String(localized: "就是这一天")
        }
        switch anniversary.displayMode {
        case .countdown:
            if anniversary.repeatYearly {
                return String(localized: "距离第 \(anniversary.anniversaryNumber + 1) 个周年")
            }
            return String(localized: "距离这天还有")
        case .elapsed:
            return anniversary.repeatYearly ? String(localized: "已经走过") : String(localized: "已经过去")
        }
    }

    // MARK: 去年今天

    @ViewBuilder
    private var memoryQuotes: some View {
        let quotes = previousQuotes
        if !quotes.isEmpty {
            VStack(alignment: .leading, spacing: HoloSpacing.md) {
                ForEach(quotes, id: \.cycle) { quote in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(quote.label)
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(1.8)
                            .foregroundColor(.holoToolTextSecondary)
                        Text(quote.text)
                            .font(.holoEditorialSerif(size: quote.isLatest ? 17 : 15))
                            .lineSpacing(6)
                            .foregroundColor(quote.isLatest ? .holoToolText : .holoToolTextSecondary)
                    }
                    .padding(.leading, 14)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(quote.isLatest ? Color.holoPrimary : Color.holoToolBorder)
                            .frame(width: 2)
                    }
                }
            }
            .padding(.top, HoloSpacing.xl)
        }
    }

    private struct Quote {
        let cycle: Int
        let label: String
        let text: String
        let isLatest: Bool
    }

    /// 比今天这一圈更早、写过话的最近两圈（去年在前）
    private var previousQuotes: [Quote] {
        guard let current = currentCycle else { return [] }
        let startYear = Calendar.current.component(.year, from: anniversary.date)
        let earlier = rings
            .filter { $0.cycleIndex < current && $0.cycleIndex >= 1 && !$0.text.isEmpty }
            .sorted { $0.cycleIndex > $1.cycleIndex }
            .prefix(2)
        return earlier.enumerated().map { offset, ring in
            let year = String(startYear + ring.cycleIndex)   // 不走本地化插值，避免「2,025」
            let label = ring.cycleIndex == current - 1
                ? String(localized: "去年今天 · \(year)")
                : year
            return Quote(cycle: ring.cycleIndex, label: label, text: ring.text, isLatest: offset == 0)
        }
    }

    // MARK: 不重复的里程碑

    @ViewBuilder
    private var milestoneBlock: some View {
        let info = anniversary.milestoneInfo
        if case .elapsed = anniversary.displayMode, let next = info.nextThreshold, let toNext = info.daysToNext {
            VStack(alignment: .leading, spacing: 10) {
                HoloHairlineProgressTrack(progress: Double(info.totalDays) / Double(next), tint: .holoPrimary)
                Text(String(localized: "已同行 \(String(info.totalDays)) 天 · 下一站 \(String(next)) 天，还有 \(String(toNext)) 天"))
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
            }
            .padding(.top, HoloSpacing.xl)
        }
    }

    // MARK: - 底部

    private var footerArea: some View {
        VStack(spacing: HoloSpacing.sm) {
            if let cycle = pendingWriteCycle {
                Button {
                    writeTarget = WriteTarget(cycle: cycle)
                } label: {
                    Text(String(localized: "写下今年这一圈"))
                }
                .buttonStyle(.holoPrimaryFullWidth)
            }

            HStack(spacing: HoloSpacing.lg) {
                Button { showShare = true } label: { Text(String(localized: "分享这一天")) }
                    .buttonStyle(.holoGhostInk)
                Button { showEdit = true } label: { Text(String(localized: "编辑")) }
                    .buttonStyle(.holoGhostInk)
            }
            .frame(minHeight: 44)
        }
        .padding(.horizontal, HoloSpacing.lg)
        .padding(.bottom, HoloSpacing.sm)
        .background(Color.holoToolBackground)
    }

    /// 当天且这一圈还没写时，底部给一个主按钮
    private var pendingWriteCycle: Int? {
        guard anniversary.isToday, let cycle = currentCycle,
              !rings.contains(where: { $0.cycleIndex == cycle }) else { return nil }
        return cycle
    }

    // MARK: - 开场

    private var openingHeadline: String {
        guard anniversary.repeatYearly, let cycle = currentCycle else { return String(localized: "就是今天") }
        return anniversary.anniversaryType == .birthday
            ? String(localized: "\(cycle) 岁")
            : String(localized: "\(cycle) 周年")
    }

    private var openingTier: AnniversaryCeremonyTier {
        currentCycle.map(AnniversaryCeremonyTier.tier(forCycle:)) ?? .standard
    }

    private var stampTop: String {
        guard anniversary.repeatYearly, currentCycle != nil else { return String(localized: "今天") }
        return anniversary.anniversaryType == .birthday ? String(localized: "又长一岁") : String(localized: "已走过")
    }

    private var stampBottom: String {
        guard anniversary.repeatYearly, let cycle = currentCycle else { return "TODAY" }
        return "\(cycle) YEARS"
    }

    private func finishOpening() {
        AnniversaryOpeningLedger.markPlayed(anniversary.id)
        withAnimation(AnniversaryRitualMotion.openingExit) { showOpening = false }
    }

    // MARK: - 年轮

    private var currentCycle: Int? { anniversary.currentCycleIndex() }

    private func reloadRings() {
        rings = AnniversaryRingStore.shared.rings(for: anniversary.id).map(AnniversaryRingSnapshot.init)
    }

    private func ringSaved() {
        reloadRings()
        // 通知文案会带上最近写下的话，重排一次
        repository.rescheduleNotifications(for: anniversary)
    }

    private func writeHeading(cycle: Int) -> String {
        anniversary.anniversaryType == .birthday
            ? String(localized: "这一岁，想留下什么")
            : String(localized: "今年想对这一天\n说什么")
    }

    // MARK: - 分享卡

    private func makeShareCard() -> AnniversaryShareCard {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("y年M月d日")
        let latestWords = currentCycle.flatMap { cycle in rings.first { $0.cycleIndex == cycle }?.text }
        let words = (latestWords?.isEmpty == false) ? latestWords : nil
        // 农历纪念日：公历日前加「农历八月初五 · 」；非农历原样
        let solarText = formatter.string(from: anniversary.date)
        let shareDateText = anniversary.lunarPrimaryText.map { "\($0) · \(solarText)" } ?? solarText

        if anniversary.isToday {
            let hasNumber = anniversary.repeatYearly && currentCycle != nil
            return AnniversaryShareCard(
                icon: anniversary.icon,
                title: anniversary.title,
                dateText: shareDateText,
                bigText: hasNumber ? heroNumber : String(localized: "今天"),
                unitLine: hasNumber ? heroUnit : String(localized: "就是这一天"),
                wishText: words,
                tint: themeColor)
        }

        let unit: String
        switch anniversary.displayMode {
        case .countdown: unit = String(localized: "还有 \(anniversary.displayDays) 天")
        case .elapsed: unit = String(localized: "已经 \(anniversary.displayDays) 天")
        }
        return AnniversaryShareCard(
            icon: anniversary.icon,
            title: anniversary.title,
            dateText: shareDateText,
            bigText: "\(anniversary.displayDays)",
            unitLine: unit,
            wishText: words ?? anniversary.note,
            tint: themeColor)
    }

    // MARK: - 数据

    private var linkedTasks: [TodoTask] {
        let request = TodoTask.fetchRequest()
        request.predicate = NSPredicate(format: "sourceAnniversaryId == %@ AND deletedFlag == NO", anniversary.id as CVarArg)
        return (try? repository.context.fetch(request)) ?? []
    }

    private var themeColor: Color {
        HoloEntityPalette.resolvedTypedEntityColor(
            hex: anniversary.color,
            defaultHex: anniversary.anniversaryType.defaultColor,
            legacyDefaultHex: anniversary.anniversaryType.legacyDefaultColor
        )
    }

    private var fullDateLabel: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        let baseDate = anniversary.repeatYearly ? anniversary.nextOccurrenceDate() : anniversary.date
        formatter.setLocalizedDateFormatFromTemplate("y年M月d日EEEE")
        let solarText = formatter.string(from: baseDate)
        let yearlySuffix = anniversary.repeatYearly ? String(localized: " · 每年") : ""
        // 农历纪念日主显农历、公历日跟在其后；非农历原样
        if let lunar = anniversary.lunarPrimaryText {
            return lunar + " · " + solarText + yearlySuffix
        }
        return solarText + yearlySuffix
    }
}
