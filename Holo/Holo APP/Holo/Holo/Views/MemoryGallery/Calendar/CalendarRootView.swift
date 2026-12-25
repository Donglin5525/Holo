//
//  CalendarRootView.swift
//  Holo
//
//  日历视图根容器（统一时间章节）
//  日 / 周 / 月都把日期、事实证据和筛选收进同一套章节头，避免工具面板式堆叠。
//  三档内容（统一浏览方案）：日=单日回放、周=本周七天网格、月=热力月历；
//  三档共享 viewModel.focusedDate，切换尺度日期上下文不丢。
//

import SwiftUI

struct CalendarRootView: View {

    /// 「找日期」共享模型（MemoryGalleryView 持有）：面板在这里挂 sheet，
    /// 日期定位/续载/事件详情直接复用本页 viewModel 与既有路由。
    @ObservedObject var findDate: MemoryGalleryFindDateModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 宽屏档章节大时间放大，与章节头排印同口径
    @Environment(\.holoContentWidth) private var scaleWindowWidth
    @StateObject private var viewModel = CalendarViewModel()
    @State private var selectedEvent: CalendarEvent?
    /// 长廊时间线/漫步共用的想法全文阅读事件（2026-11-14 动线自审：看想法不离开长廊）。
    @State private var timelineThoughtEvent: CalendarEvent?
    @State private var selectedEventGroup: CalendarEventGroup?
    @State private var showWeekNarrative = false
    @State private var showScaleDatePicker = false
    @State private var pickerDate = Calendar.current.startOfDay(for: Date())
    /// 档位选中胶囊滑动命名空间
    @Namespace private var scaleNamespace
    /// 内容方向性过渡：记上次档位，按档序（日0 周1 月2 轴3）决定滑入方向
    @State private var lastScale: CalendarScale?

    /// 新档位相对上次档位的滑入方向（升档从右进，降档从左进）
    private var scaleInsertionEdge: Edge {
        guard let last = lastScale, last != viewModel.scale,
              let oldIdx = CalendarScale.allCases.firstIndex(of: last),
              let newIdx = CalendarScale.allCases.firstIndex(of: viewModel.scale) else {
            return .trailing
        }
        return newIdx > oldIdx ? .trailing : .leading
    }

    var body: some View {
        VStack(spacing: 0) {
            // 长廊时间线是唯一主视图：档位切换行按减法设计撤出（日回放并入长廊展开、
            // 七天网格退役；2026-11-14 东林拍板 1:1）。旧档位代码保留但无界面入口。
            if viewModel.scale != .gallery {
                navRow
                if viewModel.hasFailure { failureBanner }
            }
            content
        }
        .background(viewModel.scale == .gallery ? Color.galleryPaper : Color.holoToolBackground)
        .task {
            await viewModel.loadInitial()
        }
        #if os(macOS)
        .sheet(item: macUnifiedSheetBinding, onDismiss: {
            findDate.handleSheetDismissed()
        }) { sheet in
            macUnifiedSheetContent(sheet)
                .buttonStyle(.plain)
        }
        #else
        .sheet(item: $timelineThoughtEvent) { event in
            MemoryWalkThoughtReader(event: event) {
                timelineThoughtEvent = nil
                openThoughtInThoughtsModule(event)
            }
        }
        .sheet(item: $selectedEvent) { event in
            // 2026-11-14 对抗审查必改3：撤「在轴上查看排布」——它会复活整排退役档位；
            // 轴档排布按减法设计归任务模块。
            CalendarEventDetailSheet(event: event, onShowInTimeline: nil)
        }
        .sheet(item: $selectedEventGroup) { group in
            CalendarEventGroupDetailSheet(group: group)
        }
        .sheet(isPresented: $showWeekNarrative) {
            WeekNarrativeSheet(
                highlights: viewModel.weekHighlights,
                milestones: viewModel.weekMilestones
            )
        }
        .sheet(isPresented: $showScaleDatePicker) {
            CalendarScaleDatePickerSheet(
                selection: $pickerDate,
                isPresented: $showScaleDatePicker,
                allowedRange: viewModel.scale == .timeline ? ...viewModel.timelineFutureLimit : ...Date(),
                navigationTitle: viewModel.scale == .timeline
                    ? String(localized: "前往一天")
                    : String(localized: "回到一段生活"),
                fieldLabel: viewModel.scale == .timeline
                    ? String(localized: "选择日期")
                    : String(localized: "选择回看的日期"),
                onCommit: { viewModel.focusDay(pickerDate) }
            )
        }
        .sheet(isPresented: $findDate.isPresented, onDismiss: {
            // 下拉手势关闭同样结束当前取数/动效（§2：关闭或下拉收起）。
            findDate.handleSheetDismissed()
        }) {
            MemoryGalleryFindDateSheet(
                model: findDate,
                calendar: .current,
                focusedDate: viewModel.focusedDate,
                recordCount: { viewModel.dayEventCounts[$0] },
                ensureData: { viewModel.ensureTimelineData(around: $0) },
                onSelectDay: { day in
                    // 找日期/在长廊看这天：回到长廊时间线并定位到该天（多条自动展开）。
                    viewModel.focusDay(day)
                    viewModel.switchScale(.gallery)
                    findDate.requestJump(to: day)
                    findDate.dismiss()
                },
                onBackToLatest: {
                    // 回到最近：统一交时间线处理（远跳后先回今天补窗口再定位）。
                    viewModel.goToToday()
                    viewModel.switchScale(.gallery)
                    findDate.requestBackToRecent()
                    findDate.dismiss()
                },
                onOpenEvent: { event in
                    handleEventSelect(event)
                },
                featuredThumbnail: { day in
                    // 图片月历：当天第一个有头图的想法（04 §2.1 自动候选；仅想法）
                    guard let events = viewModel.eventsByDay[day] else { return nil }
                    for event in events where event.module == .thought {
                        if case .assetReady(let d) = event.heroVisualPlacement,
                           let thumb = d.thumbnailPixel() {
                            return thumb
                        }
                    }
                    return nil
                },
            )
        }
        #endif
    }

    #if os(macOS)
    private enum MacCalendarRootSheet: Identifiable {
        case timelineThought(CalendarEvent)
        case eventDetail(CalendarEvent)
        case eventGroup(CalendarEventGroup)
        case weekNarrative
        case scaleDatePicker
        case findDate

        var id: String {
            switch self {
            case .timelineThought(let e): return "thought-\(e.id)"
            case .eventDetail(let e): return "event-\(e.id)"
            case .eventGroup(let g): return "group-\(g.id)"
            case .weekNarrative: return "weekNarrative"
            case .scaleDatePicker: return "scaleDatePicker"
            case .findDate: return "findDate"
            }
        }
    }

    private var macUnifiedSheetBinding: Binding<MacCalendarRootSheet?> {
        Binding(
            get: {
                if let e = timelineThoughtEvent { return .timelineThought(e) }
                if let e = selectedEvent { return .eventDetail(e) }
                if let g = selectedEventGroup { return .eventGroup(g) }
                if showWeekNarrative { return .weekNarrative }
                if showScaleDatePicker { return .scaleDatePicker }
                if findDate.isPresented { return .findDate }
                return nil
            },
            set: { newValue in
                guard newValue == nil else { return }
                if timelineThoughtEvent != nil { timelineThoughtEvent = nil; return }
                if selectedEvent != nil { selectedEvent = nil; return }
                if selectedEventGroup != nil { selectedEventGroup = nil; return }
                if showWeekNarrative { showWeekNarrative = false; return }
                if showScaleDatePicker { showScaleDatePicker = false; return }
                if findDate.isPresented { findDate.isPresented = false; return }
            }
        )
    }

    @ViewBuilder
    private func macUnifiedSheetContent(_ sheet: MacCalendarRootSheet) -> some View {
        switch sheet {
        case .timelineThought(let event):
            MemoryWalkThoughtReader(event: event) {
                timelineThoughtEvent = nil
                openThoughtInThoughtsModule(event)
            }
            .holoMacSheetContainer(minWidth: 520, idealWidth: 600, minHeight: 500, idealHeight: 600)
        case .eventDetail(let event):
            CalendarEventDetailSheet(event: event, onShowInTimeline: nil)
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 440, idealHeight: 520)
        case .eventGroup(let group):
            CalendarEventGroupDetailSheet(group: group)
                .holoMacSheetContainer(minWidth: 460, idealWidth: 520, minHeight: 440, idealHeight: 520)
        case .weekNarrative:
            WeekNarrativeSheet(highlights: viewModel.weekHighlights, milestones: viewModel.weekMilestones)
                .holoMacSheetContainer(minWidth: 480, idealWidth: 540, minHeight: 460, idealHeight: 540)
        case .scaleDatePicker:
            CalendarScaleDatePickerSheet(
                selection: $pickerDate,
                isPresented: $showScaleDatePicker,
                allowedRange: viewModel.scale == .timeline ? ...viewModel.timelineFutureLimit : ...Date(),
                navigationTitle: viewModel.scale == .timeline ? String(localized: "前往一天") : String(localized: "回到一段生活"),
                fieldLabel: viewModel.scale == .timeline ? String(localized: "选择日期") : String(localized: "选择回看的日期"),
                onCommit: { viewModel.focusDay(pickerDate) }
            )
            .holoMacSheetContainer(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 480)
        case .findDate:
            MemoryGalleryFindDateSheet(
                model: findDate,
                calendar: .current,
                focusedDate: viewModel.focusedDate,
                recordCount: { viewModel.dayEventCounts[$0] },
                ensureData: { viewModel.ensureTimelineData(around: $0) },
                onSelectDay: { day in
                    viewModel.focusDay(day)
                    viewModel.switchScale(.gallery)
                    findDate.requestJump(to: day)
                    findDate.dismiss()
                },
                onBackToLatest: {
                    viewModel.goToToday()
                    viewModel.switchScale(.gallery)
                    findDate.requestBackToRecent()
                    findDate.dismiss()
                },
                onOpenEvent: { event in handleEventSelect(event) },
                featuredThumbnail: { day in
                    guard let events = viewModel.eventsByDay[day] else { return nil }
                    for event in events where event.module == .thought {
                        if case .assetReady(let d) = event.heroVisualPlacement,
                           let thumb = d.thumbnailPixel() {
                            return thumb
                        }
                    }
                    return nil
                }
            )
            .holoMacSheetContainer(minWidth: 500, idealWidth: 560, minHeight: 500, idealHeight: 600)
        }
    }
    #endif

    // MARK: - 事件点击（想法面板内读全文，其余弹层）

    /// 想法点击改为长廊内全文阅读（设计文档 J4「关掉详情回到原日期和原展开状态」；
    /// 2026-11-14 动线自审定谳：不再跳出长廊切想法模块），「在想法中打开」才显式深链；
    /// 记账 / 习惯 / 待办维持原有详情弹层。
    private func handleEventSelect(_ event: CalendarEvent) {
        guard event.module == .thought else {
            selectedEvent = event
            return
        }
        timelineThoughtEvent = event
    }

    /// 想法全文阅读页内「在想法中打开」：面板收起后走既有 resolver+深链。
    private func openThoughtInThoughtsModule(_ event: CalendarEvent) {
        CalendarEventOriginResolver.resolve(event) { target in
            guard let target else {
                // 卡片文案承诺「轻点查看全文」，回查失败必须有反馈（与组弹层 alert 同口径）
                HoloToastCenter.shared.show(
                    String(localized: "原记录可能已被删除，或当前版本暂时无法打开。"),
                    type: .info
                )
                return
            }
            DeepLinkState.shared.navigate(to: target)
        }
    }

    // MARK: - 内容（日 / 周 / 月）

    @ViewBuilder
    private var content: some View {
        Group {
            switch viewModel.scale {
            case .gallery: galleryContent.holoScaleTransition(edge: scaleInsertionEdge)
            case .day:   dayContent.holoScaleTransition(edge: scaleInsertionEdge)
            case .week:  weekContent.holoScaleTransition(edge: scaleInsertionEdge)
            case .month: monthlyContent.holoScaleTransition(edge: scaleInsertionEdge)
            case .timeline: timelineContent.holoScaleTransition(edge: scaleInsertionEdge)
            }
        }
        .onAppear { lastScale = viewModel.scale }
        .onChange(of: viewModel.scale) { _, newScale in
            // 从长廊时间线切旧档位：落在当前阅读位置（走查缺陷1：切「周」落到旧聚焦周）。
            if lastScale == .gallery, newScale != .gallery,
               let readingDay = findDate.readingDay {
                viewModel.focusDay(readingDay)
            }
            lastScale = newScale
        }
    }

    /// 长廊默认页：按日期排列的时间线（长廊减法设计 P2）。
    private var galleryContent: some View {
        MemoryGalleryTimelineView(
            eventsByDay: viewModel.eventsByDay,
            dataRevision: viewModel.presentationSnapshot.revision,
            isInitialLoading: viewModel.isInitialLoading,
            failedModules: viewModel.timelineResult.failedModules,
            findDate: findDate,
            onSelect: { handleEventSelect($0) },
            onEnsureData: { viewModel.ensureTimelineData(around: $0) },
            onRetry: { Task { await viewModel.refreshForCurrentScale() } },
            onBackToLatestReload: {
                viewModel.goToToday()
                Task { await viewModel.refreshForCurrentScale() }
            }
        )
    }

    /// 轴档：0–24 纵向时间轴，任务时间段与系统日程同轴；历史日程按需拉取不受活跃窗口限制。
    private var timelineContent: some View {
        TimelineReplayView(focusedDate: viewModel.focusedDate)
    }

    /// 日档：日期章节连续向今天流动；日期、筛选与当天证据都由章节头承载。
    private var dayContent: some View {
        DailyReplayView(
            focusedDate: $viewModel.focusedDate,
            eventsByDay: viewModel.eventsByDay,
            dayPresentations: viewModel.dayPresentations,
            moduleFilter: $viewModel.moduleFilter,
            isInitialLoading: viewModel.isInitialLoading,
            onSelect: { handleEventSelect($0) },
            onSelectGroup: { selectedEventGroup = CalendarEventGroup(events: $0) },
            onEnsureData: { viewModel.ensureTimelineData(around: $0) }
        )
    }

    /// 周档：同一套时间章节 + 一句可信观察 + 本周七天网格。
    private var weekContent: some View {
        VStack(spacing: 0) {
            scaleChapterHeader

            if viewModel.observationSummary.tone != .empty {
                MemoryNarrativeStrip(
                    text: viewModel.observationSummary.title,
                    actionTitle: weekNarrativeActionTitle,
                    action: weekNarrativeActionTitle == nil ? nil : { showWeekNarrative = true }
                )
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.vertical, HoloSpacing.sm)
            }

            WeeklyGridView(
                weekDays: viewModel.currentWeekDays,
                eventsByDay: viewModel.eventsByDay,
                dayPresentations: viewModel.dayPresentations,
                dataRevision: viewModel.presentationSnapshot.revision,
                focusedDate: $viewModel.focusedDate,
                onSelect: { handleEventSelect($0) },
                onSelectGroup: { selectedEventGroup = CalendarEventGroup(events: $0) },
                onEnsureData: { viewModel.ensureTimelineData(around: $0) }
            )
        }
    }

    private var weekNarrativeActionTitle: String? {
        let count = viewModel.weekMilestones.count + viewModel.weekHighlights.count
        return count == 0 ? nil : String(localized: "高光 \(count)")
    }

    /// 月档：时间章节 + 安静月历 + 当天记忆时刻。健康周摘要移出月历，避免跨口径信息干扰。
    private var monthlyContent: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                scaleChapterHeader

                if viewModel.observationSummary.tone != .empty {
                    MemoryNarrativeStrip(text: viewModel.observationSummary.title)
                        .padding(.horizontal, HoloSpacing.md)
                        .padding(.top, HoloSpacing.sm)
                }

                MonthlyCalendarView(
                    monthAnchor: viewModel.focusedDate,
                    eventsByDay: viewModel.monthEventsByDay,
                    selectedDay: viewModel.focusedDate,
                    cellStyle: .heatmap,
                    onSelectDay: { viewModel.focusDay($0) }
                )
                .padding(.horizontal, HoloSpacing.md)
                .padding(.top, HoloSpacing.md)

                monthLegend
                    .padding(.horizontal, HoloSpacing.md)
                    .padding(.top, HoloSpacing.sm)

                DayDetailCard(
                    day: viewModel.focusedDate,
                    presentation: viewModel.selectedDayPresentation,
                    onSelect: { handleEventSelect($0) },
                    onSelectGroup: { selectedEventGroup = CalendarEventGroup(events: $0) },
                    onReplay: viewModel.selectedDayEvents.isEmpty ? nil : {
                        viewModel.enterDayReplay()
                    }
                )
                .padding(.horizontal, HoloSpacing.md)
                .padding(.top, HoloSpacing.lg)
                Spacer(minLength: HoloSpacing.lg)
            }
        }
    }

    /// 周/月章节头：视觉与日回放一致，轻点大时间直接选择日期。
    private var scaleChapterHeader: some View {
        MemoryTimeChapterHeader(
            presentation: viewModel.chapterPresentation,
            moduleFilter: $viewModel.moduleFilter
        ) {
            Button(action: openScaleDatePicker) {
                Text(viewModel.chapterPresentation.primaryText)
                    .font(chapterPrimaryFont)
                    .foregroundColor(.holoToolText)
                    .tracking(viewModel.scale == .week ? -1.5 : -2)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 66, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "\(viewModel.chapterPresentation.accessibilityLabel)，选择日期"))
            .accessibilityHint(String(localized: "轻点打开日期选择器"))
        }
    }

    private var chapterPrimaryFont: Font {
        let s = HoloAdaptiveLayout.galleryTypeScale(forWindowWidth: scaleWindowWidth)
        switch viewModel.scale {
        case .gallery: return .system(size: 48 * s, weight: .medium, design: .serif)
        case .day: return .system(size: 48 * s, weight: .medium, design: .serif)
        case .week: return .system(size: 36 * s, weight: .medium, design: .serif)
        case .month: return .system(size: 42 * s, weight: .medium, design: .serif)
        case .timeline: return .system(size: 48 * s, weight: .medium, design: .serif)
        }
    }

    private func openScaleDatePicker() {
        // 打开前把选中值钳进当前档位的可选范围：轴档上限一年、其余档上限今天
        pickerDate = min(viewModel.focusedDate, viewModel.scale == .timeline ? viewModel.timelineFutureLimit : Date())
        showScaleDatePicker = true
    }

    // MARK: - 导航行：‹ 档位 › 当前期

    private var navRow: some View {
        Group {
            // 辅助功能字号下分两行，日期按钮不能挤掉刻度入口。
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: HoloSpacing.xs) {
                    scaleSwitch
                    if viewModel.scale != .gallery {
                        HStack(spacing: HoloSpacing.sm) {
                            periodNavigation
                            Spacer(minLength: 0)
                            todayButton
                            if viewModel.scale == .timeline { datePickerButton }
                        }
                    }
                }
            } else {
                HStack(spacing: 6) {
                    scaleSwitch
                    if viewModel.scale != .gallery {
                        periodNavigation
                        todayButton
                    }
                    if viewModel.scale == .timeline { datePickerButton }
                }
            }
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.top, HoloSpacing.xs)
    }

    @ViewBuilder
    private var periodNavigation: some View {
        if viewModel.scale != .day && viewModel.scale != .gallery {
            chevronButton(systemName: "chevron.left") { viewModel.step(by: -1) }
            chevronButton(systemName: "chevron.right") { viewModel.step(by: 1) }
                .disabled(!viewModel.canStepForward)
                .opacity(viewModel.canStepForward ? 1 : 0.35)
        }
    }

    /// 轴档选日期按钮：工具操作用灰圆（2026-10-12 橙纪律：头部去橙），轻点打开日历
    private var datePickerButton: some View {
        Button(action: openScaleDatePicker) {
            Image(systemName: "calendar")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.holoToolSurface))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "选择日期"))
        .accessibilityHint(String(localized: "轻点打开日期选择器"))
    }

    /// 日|周|月 撑满两箭头之间、三档等宽——头部主控件，不做收缩小胶囊
    private var scaleSwitch: some View {
        HStack(spacing: 0) {
            ForEach(CalendarScale.allCases, id: \.self) { scale in
                scaleButton(scale)
            }
        }
        .padding(3)
        .frame(maxWidth: .infinity)
        .background(Color.holoToolInset.opacity(0.78))
        .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md))
        .overlay(
            RoundedRectangle(cornerRadius: HoloRadius.md)
                .stroke(Color.holoToolBorder.opacity(0.55), lineWidth: 1)
        )
    }

    private func scaleButton(_ scale: CalendarScale) -> some View {
        let isSelected = viewModel.scale == scale
        return Button {
            withAnimation(HoloAnimation.quick) {
                viewModel.switchScale(scale)
            }
        } label: {
            Text(scale.displayName)
                .holoText(.metadata)
                .fontWeight(isSelected ? .semibold : .medium)
                .foregroundColor(isSelected ? .holoPrimary : .holoToolTextSecondary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: HoloRadius.sm)
                            .fill(Color.holoToolSurface)
                            .matchedGeometryEffect(id: "calendarScaleCapsule", in: scaleNamespace)
                    }
                }
                .overlay(
                    // 深色下选中块贴轨道色（Surface 比 Inset 轨道还暗一档）：描边改 token 灰兜出边界
                    RoundedRectangle(cornerRadius: HoloRadius.sm)
                        .strokeBorder(isSelected ? Color.holoToolBorder : Color.clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("calendar.scale.\(scale.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// 回正按钮：已在当前期时置灰免点
    private var todayButton: some View {
        Button {
            viewModel.goToToday()
        } label: {
            Text(viewModel.todayLabel)
                .holoText(.metadata)
                .foregroundColor(viewModel.isAtCurrentPeriod ? .holoTextPlaceholder : .holoPrimary)
                .padding(.horizontal, HoloSpacing.sm)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .fixedSize(horizontal: true, vertical: false)
                .background(
                    Capsule().fill(viewModel.isAtCurrentPeriod ? Color.holoToolBorder.opacity(0.28) : Color.holoPrimary.opacity(0.10))
                )
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isAtCurrentPeriod)
    }

    private func chevronButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.holoToolTextSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var monthLegend: some View {
        HStack(spacing: HoloSpacing.sm) {
            legendDot(color: Color.holoToolSurface)
            Text("少")
            legendDot(color: CalendarHeatmap.color(forLevel: 2, colorScheme: colorScheme))
            legendDot(color: CalendarHeatmap.color(forLevel: 4, colorScheme: colorScheme))
            Text("多")
            Text("色深=记录数 · 细线=来源")
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundColor(.holoToolTextSecondary)
        .padding(.top, 2)
    }

    private func legendDot(color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
    }

    // MARK: - 失败态横条

    private var failureBanner: some View {
        HStack(spacing: HoloSpacing.xs) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundColor(.holoToolError)
            Text("部分数据暂未载入")
                .holoText(.supporting)
                .foregroundColor(.holoToolTextSecondary)
            Spacer()
            Button {
                Task { await viewModel.refreshForCurrentScale() }
            } label: {
                Text("重试")
                    .holoText(.metadata)
                    .foregroundColor(.holoPrimary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, HoloSpacing.md)
        .padding(.vertical, HoloSpacing.sm)
        // 深色下固定浅红底会糊成脏粉：改自染低透明红底（两模式自然）
        .background(Color.holoError.opacity(0.12))
    }
}

private struct CalendarScaleDatePickerSheet: View {
    @Binding var selection: Date
    @Binding var isPresented: Bool
    /// 可选日期范围：回看档传 ...今天，轴档传 ...一年上限（回看+排布）
    let allowedRange: PartialRangeThrough<Date>
    let navigationTitle: String
    let fieldLabel: String
    let onCommit: () -> Void

    var body: some View {
        NavigationStack {
            DatePicker(
                fieldLabel,
                selection: $selection,
                in: allowedRange,
                displayedComponents: .date
            )
            .datePickerStyle(.graphical)
            .tint(.holoPrimary)
            .padding()
            // 弹层高度跟图形日历内容走，避免 6 周月/小屏在半屏档被裁切底部日期行
            .holoContentFittedSheet(navigationBar: true)
            .navigationTitle(navigationTitle)
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（✕ 与原「取消」一致，只收起）
            .holoMacSheetHeader(navigationTitle, onClose: { isPresented = false }) {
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
            .background(Color.holoToolBackground.ignoresSafeArea())
        }
        .holoSheetShell()
    }
}

// MARK: - 档位内容过渡

/// 档位内容方向性过渡：新内容按档序从左/右滑入+淡入，旧内容纯淡出（克制，避免双向位移打架）
private extension View {
    func holoScaleTransition(edge: Edge) -> some View {
        modifier(HoloCalendarScaleTransition(edge: edge))
    }
}

/// 日期仍由同一个viewModel持有，过渡不创建第二份选中日期。
private struct HoloCalendarScaleTransition: ViewModifier {
    let edge: Edge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : .asymmetric(
            insertion: .move(edge: edge).combined(with: .opacity),
            removal: .opacity
        ))
    }
}
