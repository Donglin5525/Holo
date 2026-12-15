//
//  DailyReplayView.swift
//  Holo
//
//  「记忆河流」日回放：日期是章节，不是右侧索引。列表自最新向过去流动——
//  打开就在今天，向上滑动回看更早的一天；一天之内同样自晚到早阅读（时段与
//  时刻都倒序排布，无时间的记录沉底），往下滑始终是往过去走。
//  河的上界恒为今天：时间门/选日期跳到过去后，目标日与今天之间的章节始终
//  在场，向列表顶部滑可以一路走回今天，不会被跳转截成死路。
//  翻页把更早的页追加在列表底部，
//  永远不动正在阅读的位置（此前「往顶部插入更早内容再钉回位置」的两轮方案
//  在 SwiftUI 下时序不可靠，已在踩坑速查表结案：位置保持类方案禁止再用于首屏定位）。
//  无意义的小时网格和常驻彩色导航被移除，视觉重心回到可理解的生活事件。
//

import SwiftUI

struct DailyReplayView: View {
    @Binding var focusedDate: Date
    let eventsByDay: [Date: [CalendarEvent]]
    let dayPresentations: [Date: CalendarDayPresentation]
    @Binding var moduleFilter: CalendarModule?
    let isInitialLoading: Bool
    let onSelect: (CalendarEvent) -> Void
    let onSelectGroup: ([CalendarEvent]) -> Void
    let onEnsureData: (Date) -> Void

    /// 窗口下界：最早一天（列表底部，翻页向过去扩）。上界恒为今天——时间河的源头固定，
    /// 从任何过去日期向上滑都能一路回到今天，不存在被跳转截断的死路。
    @State private var rangeStart: Date
    /// 聚焦在过去时打开视图的初始定位目标；滚到位即清空，loading 结束前章节未渲染则留待补滚。
    @State private var pendingInitialAnchor: Date?
    @State private var showDatePicker = false
    @State private var pickerDate: Date
    @State private var portalDate: Date?
    @State private var scrollDrivenDate: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let pageSize = 12
    /// 最早章节（列表底端）进入视口下方这段距离内即向过去再铺一页；追加在底部不动视口。
    private let earlierPagePrefetchDistance: CGFloat = 2
    private let scrollSpace = "holo.memoryGallery.dailyReplay"
    private var calendar: Calendar { Calendar.current }
    private var today: Date { calendar.startOfDay(for: Date()) }

    init(focusedDate: Binding<Date>,
         eventsByDay: [Date: [CalendarEvent]],
         dayPresentations: [Date: CalendarDayPresentation],
         moduleFilter: Binding<CalendarModule?>,
         isInitialLoading: Bool,
         onSelect: @escaping (CalendarEvent) -> Void,
         onSelectGroup: @escaping ([CalendarEvent]) -> Void,
         onEnsureData: @escaping (Date) -> Void) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let anchorDay = min(calendar.startOfDay(for: focusedDate.wrappedValue), today)
        let start = calendar.date(byAdding: .day, value: -12, to: anchorDay) ?? anchorDay

        self._focusedDate = focusedDate
        self.eventsByDay = eventsByDay
        self.dayPresentations = dayPresentations
        self._moduleFilter = moduleFilter
        self.isInitialLoading = isInitialLoading
        self.onSelect = onSelect
        self.onSelectGroup = onSelectGroup
        self.onEnsureData = onEnsureData
        self._rangeStart = State(initialValue: start)
        self._pendingInitialAnchor = State(
            initialValue: calendar.isDate(anchorDay, inSameDayAs: today) ? nil : anchorDay
        )
        self._pickerDate = State(initialValue: anchorDay)
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ZStack {
                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                            if isInitialLoading && eventsByDay.isEmpty {
                                loadingChapter
                            } else {
                                chapterList(
                                    proxy: proxy,
                                    minimumDayContentHeight: max(260, viewport.size.height - 92)
                                )
                            }
                        }
                    }
                    .coordinateSpace(name: scrollSpace)
                    .accessibilityIdentifier("daily.replay.scroll")
                    .background(Color.holoPaper)
                    .onPreferenceChange(DailyReplayChapterOffsetKey.self) { offsets in
                        updateFocusedDate(from: offsets)
                        appendEarlierPageIfNeeded(
                            from: offsets,
                            viewportHeight: viewport.size.height
                        )
                    }

                    if let shownDate = portalDate {
                        DailyReplayDatePortal(
                            date: shownDate,
                            eventCount: eventsByDay[calendar.startOfDay(for: shownDate)]?.count ?? 0,
                            onScrub: { scrubbed in
                                portalDate = scrubbed
                            },
                            onCommit: {
                                guard let target = portalDate else { return }
                                withAnimation(HoloAnimation.quick) { portalDate = nil }
                                jump(to: target, proxy: proxy)
                            },
                            onCancel: {
                                withAnimation(HoloAnimation.quick) { portalDate = nil }
                            }
                        )
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                        .zIndex(30)
                    }
                }
                .sensoryFeedback(.selection, trigger: portalDate)
                .onAppear {
                    onEnsureData(focusedDate)
                    settleInitialAnchorIfNeeded(proxy: proxy)
                }
                .onChange(of: focusedDate) { _, newDate in
                    let target = calendar.startOfDay(for: min(newDate, today))
                    if let scrollDrivenDate, calendar.isDate(scrollDrivenDate, inSameDayAs: target) {
                        self.scrollDrivenDate = nil
                        return
                    }
                    jump(to: target, proxy: proxy)
                }
                .onChange(of: isInitialLoading) { _, _ in
                    settleInitialAnchorIfNeeded(proxy: proxy)
                }
                .sheet(isPresented: $showDatePicker) {
                    DailyReplayDatePickerSheet(
                        selection: $pickerDate,
                        isPresented: $showDatePicker,
                        onCommit: { jump(to: pickerDate, proxy: proxy) }
                    )
                }
                #if os(macOS)
                .background {
                    Group {
                        Button("") {
                            if let prev = calendar.date(byAdding: .day, value: -1, to: focusedDate) {
                                jump(to: prev, proxy: proxy)
                            }
                        }
                        .keyboardShortcut("[", modifiers: .command)

                        Button("") {
                            if let next = calendar.date(byAdding: .day, value: 1, to: focusedDate) {
                                jump(to: min(next, today), proxy: proxy)
                            }
                        }
                        .keyboardShortcut("]", modifiers: .command)

                        Button("") {
                            jump(to: today, proxy: proxy)
                        }
                        .keyboardShortcut("t", modifiers: .command)
                    }
                    .frame(width: 0, height: 0)
                    .opacity(0.001)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                #endif
            }
        }
    }

    // MARK: - 连续章节

    @ViewBuilder
    private func chapterList(proxy: ScrollViewProxy,
                             minimumDayContentHeight: CGFloat) -> some View {
        DailyReplayTodayEndView()

        ForEach(chapters) { chapter in
            switch chapter {
            case .day(let day):
                daySection(
                    day,
                    proxy: proxy,
                    minimumDayContentHeight: minimumDayContentHeight
                )
            case .gap(let days):
                ForEach(days, id: \.self) { day in
                    daySection(
                        day,
                        proxy: proxy,
                        minimumDayContentHeight: minimumDayContentHeight
                    )
                }
            }
        }
        // 尾部避让 Home 指示条（2026-10-12 视觉改版：末条不再压进底部手势区）
        Color.clear.frame(height: 24)
    }

    private func daySection(_ day: Date,
                            proxy: ScrollViewProxy,
                            minimumDayContentHeight: CGFloat) -> some View {
        let dayStart = calendar.startOfDay(for: day)
        let presentation = dayPresentations[dayStart] ?? CalendarDayPresentation(day: dayStart, events: [])
        let events = presentation.events
        return Section {
            if events.isEmpty {
                DailyReplayEmptyDayContent(day: dayStart, moduleFilter: moduleFilter,
                                           minimumHeight: minimumDayContentHeight) { direction in
                    navigateEmptyDay(from: dayStart, direction: direction, proxy: proxy)
                }
            } else {
                if let narrative = presentation.narrative {
                    DailyReplayNarrative(text: narrative)
                }
                // 卡片直接成为外层 LazyVStack 的行。不能再用一整天的 VStack 包住，
                // 否则滑到多记录日会同帧生成整天所有照片和卡片。
                ForEach(presentation.blocks) { block in
                    DailyReplayPeriodHeader(period: block.period)
                    ForEach(block.moments) { moment in
                        DailyReplayMomentRow(moment: moment, onSelect: onSelect, onSelectGroup: onSelectGroup)
                    }
                }
                DailyReplayDayFooter(day: dayStart, isEmpty: false)
            }
        } header: {
            DailyReplayChapterHeader(
                day: dayStart,
                presentation: presentation.chapter,
                isFocused: calendar.isDate(dayStart, inSameDayAs: focusedDate),
                moduleFilter: $moduleFilter,
                onChooseDate: {
                    pickerDate = dayStart
                    showDatePicker = true
                },
                onPortalChanged: { offset in
                    updatePortal(anchor: dayStart, offset: offset)
                },
                onPortalCommitted: { offset in
                    // 拖动过再松手：前往门上正显示的日期。原地松手（offset 为 0）则把门留在
                    // 屏上，交给门自身的拖动/轻点/点空白接手——长按只负责开门，不再要求
                    // 一气呵成；这也保证了手势被系统中断时门永远有出口，不会卡死在屏上。
                    guard offset != 0, let current = portalDate else { return }
                    withAnimation(HoloAnimation.quick) { portalDate = nil }
                    jump(to: current, proxy: proxy)
                },
                onPortalCancelled: {
                    withAnimation(HoloAnimation.quick) { portalDate = nil }
                }
            )
            .id(dayStart)
            .background(
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: DailyReplayChapterOffsetKey.self,
                        value: [dayStart: geometry.frame(in: .named(scrollSpace)).minY]
                    )
                }
            )
        }
    }

    /// 自最新向过去排列：构建器产出升序，这里反转为降序——今天在列表顶部，
    /// 上界恒为今天，向上滑永远可以回到今天。
    private var chapters: [DailyReplayChapter] {
        DailyReplayChapterBuilder.make(
            from: rangeStart,
            through: today,
            eventCountsByDay: [:],
            collapseEmptyRuns: false
        ).reversed()
    }

    /// 最早章节（列表底端）接近视口时向过去再铺一页。追加发生在底部，
    /// 不触碰正在阅读的位置——没有任何滚动补偿或锚定，也因此没有时序风险。
    private func appendEarlierPageIfNeeded(from offsets: [Date: CGFloat],
                                           viewportHeight: CGFloat) {
        guard let earliestOffset = offsets[calendar.startOfDay(for: rangeStart)],
              earliestOffset <= viewportHeight * earlierPagePrefetchDistance,
              let earlier = DailyReplayPageWindow.earlierPage(before: rangeStart, pageSize: pageSize, calendar: calendar) else { return }
        rangeStart = earlier
        onEnsureData(earlier)
    }

    /// 章节头进入顶部后同步全局聚焦日期；周/月切换会延续用户正在阅读的这一天。
    private func updateFocusedDate(from offsets: [Date: CGFloat]) {
        guard !offsets.isEmpty else { return }
        let passed = offsets.filter { $0.value <= 10 }
        let candidate = passed.max(by: { $0.value < $1.value })?.key
            ?? offsets.min(by: { abs($0.value) < abs($1.value) })?.key
        guard let day = candidate,
              !calendar.isDate(day, inSameDayAs: focusedDate) else { return }
        scrollDrivenDate = day
        focusedDate = day
        onEnsureData(day)
    }

    private func jump(to rawDate: Date, proxy: ScrollViewProxy) {
        let target = calendar.startOfDay(for: min(rawDate, today))
        // 只重铺过去方向的窗口并定位；上界恒为今天，目标日与今天之间的章节始终在场，
        // 向上滑即可走回今天——此前把上界钉在目标日，是「跳过去就滑不回来」的病根。
        rangeStart = calendar.date(byAdding: .day, value: -pageSize, to: target) ?? target
        onEnsureData(target)
        if !calendar.isDate(target, inSameDayAs: focusedDate) {
            focusedDate = target
        }
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? nil : HoloAnimation.standard) {
                proxy.scrollTo(target, anchor: .top)
            }
        }
    }

    /// 打开即聚焦日：聚焦在过去时视口放到聚焦日（顶部是今天，需要定位一次）。
    /// 热缓存下 onAppear 章节已就位直接滚；冷启动先 loading 后出章节，onAppear 滚空，
    /// loading 结束再补一次。滚过即清空，后续不再打扰阅读位置。
    private func settleInitialAnchorIfNeeded(proxy: ScrollViewProxy) {
        guard let anchor = pendingInitialAnchor, !isInitialLoading else { return }
        pendingInitialAnchor = nil
        let target = calendar.startOfDay(for: anchor)
        DispatchQueue.main.async {
            proxy.scrollTo(target, anchor: .top)
        }
    }

    private func navigateEmptyDay(from day: Date,
                                  direction: DailyReplayEmptyDaySwipeDirection,
                                  proxy: ScrollViewProxy) {
        let target = DailyReplayEmptyDayNavigation.target(
            from: day,
            direction: direction,
            today: today,
            calendar: calendar
        )
        guard !calendar.isDate(target, inSameDayAs: day) else { return }
        jump(to: target, proxy: proxy)
    }

    // MARK: - 日期时间门

    private func updatePortal(anchor: Date, offset: Int) {
        let target = portalTarget(anchor: anchor, offset: offset)
        if portalDate == nil {
            withAnimation(HoloAnimation.quick) { portalDate = target }
        } else {
            // 已经开门后的连续穿梭直接赋值，套动画会让数字追着手指跑，显得不跟手。
            portalDate = target
        }
    }

    private func portalTarget(anchor: Date, offset: Int) -> Date {
        let target = calendar.date(byAdding: .day, value: offset, to: anchor) ?? anchor
        return calendar.startOfDay(for: min(target, today))
    }

    // MARK: - 加载态

    private var loadingChapter: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            HStack(alignment: .center, spacing: HoloSpacing.md) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.holoToolInset)
                    .frame(width: 66, height: 54)
                VStack(alignment: .leading, spacing: 7) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.holoToolInset)
                        .frame(width: 108, height: 14)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.holoToolInset)
                        .frame(width: 150, height: 9)
                }
            }
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: HoloRadius.lg)
                    .fill(Color.holoToolSurface)
                    .frame(height: 94)
                    .overlay(
                        RoundedRectangle(cornerRadius: HoloRadius.lg)
                            .stroke(Color.holoToolBorder.opacity(0.4), lineWidth: 1)
                    )
            }
        }
        .padding(HoloSpacing.md)
    }
}

// MARK: - 章节头

private struct DailyReplayChapterHeader: View {
    let day: Date
    let presentation: MemoryTimeChapterPresentation
    let isFocused: Bool
    @Binding var moduleFilter: CalendarModule?
    let onChooseDate: () -> Void
    let onPortalChanged: (Int) -> Void
    let onPortalCommitted: (Int) -> Void
    let onPortalCancelled: () -> Void

    private var calendar: Calendar { Calendar.current }

    /// 宽屏档日号放大（与章节头排印同口径）
    @Environment(\.holoContentWidth) private var dayHeaderWindowWidth
    private var typeScale: CGFloat { HoloAdaptiveLayout.galleryTypeScale(forWindowWidth: dayHeaderWindowWidth) }

    var body: some View {
        MemoryTimeChapterHeader(
            presentation: presentation,
            moduleFilter: $moduleFilter,
            backgroundColor: .holoPaper,
            showsFilter: isFocused
        ) {
            dateControl
        }
    }

    private var dateControl: some View {
        Text("\(calendar.component(.day, from: day))")
            .font(.system(size: 48 * typeScale, weight: .medium, design: .serif))
            .foregroundColor(.holoToolText)
            .tracking(-2)
            .frame(width: 66 * typeScale, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onChooseDate)
            .highPriorityGesture(portalGesture)
            .accessibilityLabel(String(localized: "\(Self.fullDateFormatter.string(from: day))，轻点选择日期，长按快速穿梭"))
            .accessibilityAddTraits(.isButton)
    }

    private var portalGesture: some Gesture {
        // 长按开门后同一根手指继续拖即穿梭；时长与位移阈值放得比一般长按更宽，
        // 否则用户「按下就开始滑」时触摸会被底层列表抢走，门根本开不出来。
        LongPressGesture(minimumDuration: 0.3, maximumDistance: 24)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                switch value {
                case .first(true):
                    onPortalChanged(0)
                case .second(true, let drag):
                    onPortalChanged(portalOffset(for: drag?.translation.height ?? 0))
                default:
                    break
                }
            }
            .onEnded { value in
                switch value {
                case .second(true, let drag):
                    onPortalCommitted(portalOffset(for: drag?.translation.height ?? 0))
                case .first(true):
                    onPortalCommitted(0)
                default:
                    onPortalCancelled()
                }
            }
    }

    private func portalOffset(for translation: CGFloat) -> Int {
        // 与列表方向一致：向上拖回看更早，向下拖去往更近的日期；每 42pt 跨一天。
        Int((translation / 42).rounded())
    }

    private static let fullDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("yMMMdEEEE")
        return formatter
    }()
}

// MARK: - 单日内容

private struct DailyReplayMomentRow: View {
    let moment: DailyReplayMoment
    let onSelect: (CalendarEvent) -> Void
    let onSelectGroup: ([CalendarEvent]) -> Void
    @Environment(\.holoContentWidth) private var windowWidth

    var body: some View {
        // 全部时刻统一「时间列 + 卡片」行结构（2026-10-10 东林反馈：带图想法满宽特写
        // 与其他卡容器边缘不齐）。带图想法只是卡片形态不同，行结构不再分叉——
        // 时间永远在行头时间列，卡内不再重复显示。
        let typeScale = HoloAdaptiveLayout.galleryTypeScale(forWindowWidth: windowWidth)
        HStack(alignment: .top, spacing: 10) {
            Text(moment.timeText)
                .font(.system(size: 11 * typeScale, weight: .medium, design: .rounded))
                .foregroundColor(.holoToolTextSecondary)
                .monospacedDigit()
                .frame(width: 46 * typeScale, alignment: .trailing)
                .padding(.top, 14)
            DailyReplayEventCard(moment: moment, onSelect: onSelect, onSelectGroup: onSelectGroup)
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.top, 9)
    }
}

private struct DailyReplayPeriodHeader: View {
    let period: DailyReplayPeriod
    @Environment(\.holoContentWidth) private var windowWidth

    var body: some View {
        let typeScale = HoloAdaptiveLayout.galleryTypeScale(forWindowWidth: windowWidth)
        HStack(spacing: 9) {
            Text(period.displayName)
                .font(.system(size: 11 * typeScale, weight: .semibold, design: .serif))
                .foregroundColor(.holoToolTextSecondary)
                .tracking(1.5)
            Rectangle()
                .fill(LinearGradient(colors: [Color.holoToolBorder.opacity(0.55), Color.holoToolBorder.opacity(0)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(height: 1)
        }
        .padding(.leading, 56 * typeScale)
        .padding(.horizontal, HoloSpacing.md)
        .padding(.top, 16)
    }
}

private struct DailyReplayNarrative: View {
    let text: String
    @Environment(\.holoContentWidth) private var windowWidth

    var body: some View {
        let typeScale = HoloAdaptiveLayout.galleryTypeScale(forWindowWidth: windowWidth)
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "sparkle")
                .font(.system(size: 10 * typeScale, weight: .semibold))
                .foregroundColor(.holoPrimary)
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 12 * typeScale, weight: .medium, design: .serif))
                .foregroundColor(.holoToolTextSecondary)
                .lineSpacing(4)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(LinearGradient(colors: [Color.holoPrimary.opacity(0.085), Color.holoToolSurface.opacity(0.45)],
                                   startPoint: .leading, endPoint: .trailing))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Color.holoPrimary.opacity(0.13), lineWidth: 1))
        .padding(.horizontal, HoloSpacing.md)
        .padding(.top, HoloSpacing.sm)
    }
}

private struct DailyReplayDayFooter: View {
    let day: Date
    let isEmpty: Bool
    @Environment(\.holoContentWidth) private var windowWidth

    var body: some View {
        HStack(spacing: 9) {
            Rectangle().fill(Color.holoToolBorder.opacity(0.35)).frame(height: 1)
            Text(isEmpty
                 ? (Calendar.current.isDateInToday(day) ? String(localized: "上滑回看昨天") : String(localized: "上滑回看前一天"))
                 : String(localized: "继续向下，回看前一天"))
                .font(.system(size: 9 * HoloAdaptiveLayout.galleryTypeScale(forWindowWidth: windowWidth), weight: .medium, design: .serif))
                .foregroundColor(.holoTextPlaceholder)
                .fixedSize()
            Rectangle().fill(Color.holoToolBorder.opacity(0.35)).frame(height: 1)
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.top, 14)
        .padding(.bottom, 16)
    }
}

private struct DailyReplayEmptyDayContent: View {
    let day: Date
    let moduleFilter: CalendarModule?
    let minimumHeight: CGFloat
    let onEmptySwipe: (DailyReplayEmptyDaySwipeDirection) -> Void
    @Environment(\.holoContentWidth) private var windowWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(moduleFilter.map { String(localized: "这一天没有\($0.displayName)记录") } ?? String(localized: "这一天没有留下记录，生活安静地经过。"))
                .font(.system(size: 11 * HoloAdaptiveLayout.galleryTypeScale(forWindowWidth: windowWidth), weight: .medium, design: .serif))
                .foregroundColor(.holoTextPlaceholder)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(Color.holoToolSurface.opacity(0.32))
                // 深色下虚线描边隐身：去掉半透明降档，用完整 ToolBorder
                .overlay(RoundedRectangle(cornerRadius: HoloRadius.lg)
                    .stroke(Color.holoToolBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                .clipShape(RoundedRectangle(cornerRadius: HoloRadius.lg))
                .padding(.horizontal, HoloSpacing.md)
                .padding(.top, HoloSpacing.sm)
            Spacer(minLength: 48)
            DailyReplayDayFooter(day: day, isEmpty: true)
        }
        .frame(minHeight: minimumHeight, alignment: .top)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
            guard abs(value.translation.height) > abs(value.translation.width) * 1.15,
                  abs(value.translation.height) >= 44 else { return }
            onEmptySwipe(value.translation.height < 0 ? .upward : .downward)
        })
    }
}

// MARK: - 今天终点 / 日期选择 / 时间门

/// 今日开篇轻刻度（A 案定稿）：一行居中小字＋两侧渐隐细线，标记时间轴的「现在」端点。
/// 替代原满宽渐变大卡——无背景无描边，不再与今天的内容卡抢首屏视觉权重。
private struct DailyReplayTodayEndView: View {
    var body: some View {
        HStack(spacing: 12) {
            dividerLine
            Text("今天的记忆还在继续")
                .font(.system(size: 11, weight: .medium, design: .serif))
                .foregroundColor(.holoTextPlaceholder)
                .fixedSize()
            dividerLine
        }
        .padding(.horizontal, 56)
        .padding(.top, HoloSpacing.lg)
        .accessibilityLabel(String(localized: "时间轴从今天开始，上滑回看更早"))
    }

    private var dividerLine: some View {
        LinearGradient(
            colors: [Color.holoToolBorder.opacity(0), Color.holoToolBorder.opacity(0.9), Color.holoToolBorder.opacity(0)],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: 1)
    }
}

private struct DailyReplayDatePickerSheet: View {
    @Binding var selection: Date
    @Binding var isPresented: Bool
    let onCommit: () -> Void

    var body: some View {
        NavigationStack {
            DatePicker(
                "选择回看的日期",
                selection: $selection,
                in: ...Date(),
                displayedComponents: .date
            )
            .datePickerStyle(.graphical)
            .padding()
            // 弹层高度跟图形日历内容走，避免 6 周月/小屏在半屏档裁切底部日期
            .holoContentFittedSheet(navigationBar: true)
            .navigationTitle("回到某一天")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（✕ 与原「取消」一致，只收起）
            .holoMacSheetHeader(String(localized: "回到某一天"), onClose: { isPresented = false }) {
                HoloMacSheetPrimaryButton(title: String(localized: "前往")) {
                    isPresented = false
                    onCommit()
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { isPresented = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("前往") {
                        isPresented = false
                        onCommit()
                    }
                }
            }
            #endif
        }
    }
}

/// 时间门：长按日期唤出的模态蒙层。蒙层拦下一切触摸——点空白处退出；
/// 门上的日期可上下拖动继续穿梭，松手或轻点门即前往所选日期。
/// 此前它是纯展示贴图（关闭触摸测试），蒙层形同虚设且只能靠手势结束来关闭，
/// 手势一旦被系统中断门就永远挂在屏上，与底下的交互互相打架。
private struct DailyReplayDatePortal: View {
    let date: Date
    let eventCount: Int
    let onScrub: (Date) -> Void
    let onCommit: () -> Void
    let onCancel: () -> Void

    /// 拖动基准日：本次手势起点时门上显示的日期。用 GestureState 承载，
    /// 手势结束或被系统中断都会自动归 nil，不会把上一次的基准带进下一次。
    @GestureState private var scrubBase: Date?

    var body: some View {
        ZStack {
            Color.black.opacity(0.56)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onCancel)

            portalCard
        }
    }

    private var portalCard: some View {
        VStack(spacing: 8) {
            Text("时间门")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.holoPrimary)
                .tracking(2)
            Text("\(Calendar.current.component(.day, from: date))")
                .font(.system(size: 76, weight: .medium, design: .serif))
                .foregroundColor(.white)
                // 不加负字距：tracking 会把最后一个字符的布局宽度算短，字形溢出
                // 布局框被裁（2026-10-10 东林反馈门上数字显示不全）；单字符也无字距可收。
            Text(Self.formatter.string(from: date))
                .font(.system(size: 15, weight: .semibold, design: .serif))
                .foregroundColor(.white.opacity(0.86))
            Text("\(eventCount) 条记录 · 上下拖动穿梭")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(0.48))
            Text("轻点日期前往 · 点空白处退出")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(0.32))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.xl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.xl, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: HoloRadius.xl, style: .continuous))
        .onTapGesture(perform: onCommit)
        .highPriorityGesture(scrubGesture)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(String(localized: "上下拖动穿梭日期，松手或轻点前往"))
        .accessibilityAction(named: String(localized: "取消并关闭")) { onCancel() }
    }

    private var scrubGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($scrubBase) { _, state, _ in
                if state == nil { state = date }
            }
            .onChanged { value in
                let base = scrubBase ?? date
                onScrub(Self.shift(base, by: value.translation.height))
            }
            .onEnded { _ in
                onCommit()
            }
    }

    /// 与章节头长按穿梭同一口径：向上拖回看更早，每 42pt 一天，不越过今天。
    private static func shift(_ base: Date, by translation: CGFloat) -> Date {
        let calendar = Calendar.current
        let target = calendar.date(byAdding: .day, value: Int((translation / 42).rounded()), to: base) ?? base
        return calendar.startOfDay(for: min(target, Date()))
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("yMMMEEEE")
        return formatter
    }()
}

private struct DailyReplayChapterOffsetKey: PreferenceKey {
    static var defaultValue: [Date: CGFloat] = [:]

    static func reduce(value: inout [Date: CGFloat], nextValue: () -> [Date: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
