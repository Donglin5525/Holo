//
//  HabitTodayView.swift
//  Holo
//
//  今天页按用户的主题文件夹组织，习惯行保留直接记录入口。
//

import SwiftUI
import Combine

struct HabitTodayView: View {

    @ObservedObject var model: HabitModuleViewModel
    /// 左滑露出「专注」的那一行（同一时间只展开一行）
    @State private var swipedFocusRowID: UUID?
    let onOpenAddHabit: (UUID?) -> Void
    /// 开始专注（nil = 不提供入口）。第二个参数 true = 直接按上次设置开始（时长型习惯的 ▶），false = 打开弹层可调整（菜单、左滑）。
    var onStartFocus: ((FocusBinding, Bool) -> Void)? = nil
    /// 打开「今天的记录」弹层
    var onOpenTodayRecords: (UUID) -> Void
    /// 打开习惯编辑表单（长按菜单「编辑习惯」，容器接 AddHabitSheet 编辑态）
    var onOpenHabitSettings: (UUID) -> Void
    /// 打开低频名单（更多 → 已暂停与已归档）
    var onOpenLifecycleList: () -> Void
    /// 「去今天记录」定位目标（消费后回调清零）
    var focusHabitId: UUID? = nil
    var onFocusConsumed: () -> Void = {}

    // MARK: 光归处导演（2026-11-23 审美七项 P1）

    /// 完成事件在本层统一消费一次，再分发到行内点亮与页面级飞行
    @StateObject private var lightDirector = HabitLightDirector()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.holoMotionSurfaceIsActive) private var parentSurfaceActive
    @AppStorage(HoloMotionRollout.completionKey) private var completionMotionEnabled = true

    /// 等待弹层收起中（收起后按转场时长延迟再播）
    @State private var wasWaitingForSurface = false
    /// 上一帧「已记录习惯」集合（撤销打卡时清理导演状态）
    @State private var recordedHabitIds: Set<UUID> = []
    /// 数值/计数习惯对应的目标副标题缓存（页级批量预计算，避免滚动时每行主线程查 CoreData）
    @State private var goalSublines: [UUID: String] = [:]
    /// 上一次数值/计数习惯状态指纹：普通打卡行变动时指纹不变，零次目标查库
    @State private var lastNumericGoalFingerprint: [NumericGoalSublineFingerprint] = []

    private struct NumericGoalSublineFingerprint: Equatable {
        let id: UUID
        let isRecorded: Bool
        let todayValue: Double?
    }

    private var lampMotionAllowed: Bool {
        completionMotionEnabled && !reduceMotion
    }

    /// 弹层遮住今天页时不消费事件（含本页自己的 sheet）
    private var lightSurfaceActive: Bool {
        parentSurfaceActive && presentedSheet == nil
    }

    // MARK: 弹层状态

    @State private var presentedSheet: HabitTodaySheet?

    @AppStorage("habit.today.collapsedFolders") private var collapsedFolderStorage = ""

    private var collapsedFolders: Set<UUID> {
        Set(collapsedFolderStorage.split(separator: ",").compactMap { UUID(uuidString: String($0)) })
    }

    private func setFolderCollapsed(_ id: UUID, to collapsed: Bool) {
        var ids = collapsedFolders
        if collapsed { ids.insert(id) } else { ids.remove(id) }
        collapsedFolderStorage = ids.map(\.uuidString).sorted().joined(separator: ",")
    }

    // MARK: 排序（列表内长按换序已退役；顺序由更多 → 今天列表排序弹层落库）

    /// 主角区（每日打卡）显示上限，超出折叠（2026-10-15 东林拍板：放 4 个）
    private static let heroCardLimit = 4
    /// 折叠记忆（2026-11-21 东林反馈）：超过 4 张卡时记住展开状态，不再每次进入重置成折叠
    @AppStorage("habit.today.heroExpanded") private var heroExpanded = false

    private var orderedRows: [HabitRowSnapshot] {
        model.todayRows
    }

    // MARK: 分节（三节分制 + 坏习惯独立节；节内顺序由排序弹层统一落库）

    private enum TodaySection: Int {
        case checkInHero  // 每日打卡好习惯（主角大卡）
        case numeric      // 计数/测量好习惯
        case weekly       // 每周/每月频率
        case bad          // 坏习惯（想减少的事）
    }

    private func section(of row: HabitRowSnapshot) -> TodaySection {
        if row.isBadHabit { return .bad }
        switch row.frequency {
        case .daily:
            return row.kind == .checkIn ? .checkInHero : .numeric
        case .weekly, .monthly:
            return .weekly
        }
    }

    private var groupedRows: [TodaySection: [HabitRowSnapshot]] {
        Dictionary(grouping: orderedRows, by: section(of:))
    }

    // MARK: Body

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: HoloSpacing.sm) {
                    if !model.todayLights.isEmpty || hasRetroactiveEligibleHabits {
                        headerSection
                    }

                    if model.todayRows.isEmpty, model.folders.isEmpty {
                        emptyState
                    } else {
                        if model.folders.isEmpty {
                            sectionList
                        } else {
                            folderList
                        }
                        pausedEntry
                    }
                }
                // 光归处：内容坐标系 + 起终点收集 + 飞行层（与内容同系，滚动不错位）
                .coordinateSpace(name: HabitTodayLightSpace.content)
                .overlay(alignment: .topLeading) {
                    HabitLightFlightOverlay(store: lightDirector.flightStore) {
                        lightDirector.land($0)
                    }
                }
                .modifier(HabitLegacyContentTopReporter())
                // 所有几何上报统一写入非发布的 lightDirector.stage，彻底避免滚动或布局微调触发整页重算
                .onPreferenceChange(HabitLampOriginKey.self) { lightDirector.stage.rowLampOrigins = $0 }
                .onPreferenceChange(HabitLampDestinationKey.self) { lightDirector.stage.headerLampCenters = $0 }
                .onPreferenceChange(HabitTallyVisibleKey.self) { lightDirector.stage.tallyIsFullyVisible = $0 }
                // 还没量到（首帧之前）按没滚动算；那时小灯必然完整可见，走不到「往上飞走」这支
                .onPreferenceChange(HabitContentTopKey.self) { lightDirector.stage.contentTopInViewport = $0 ?? 0 }
                .padding(.horizontal, HoloSpacing.lg)
                .padding(.top, HoloSpacing.xs)
                .padding(.bottom, 40)
            }
            .modifier(HabitScrollOffsetTracker(director: lightDirector))
            .coordinateSpace(name: HabitTodayLightSpace.viewport)
            .onAppear {
                consumeFocus(proxy)
                recordedHabitIds = currentRecordedHabitIds()
                reloadGoalSublines(force: true)
                dispatchHabitLightEvents()
            }
            .onChange(of: focusHabitId) { _, _ in consumeFocus(proxy) }
            .onChange(of: model.todayRows.map(\.id)) { _, _ in
                consumeFocus(proxy)
                dispatchHabitLightEvents()
            }
            // 定向监听 .habit 域完成事件：在写入动作返回前同步压住页头小灯，同时避免订阅全 App 跨模块反馈
            .onReceive(HoloMotionFeedbackCenter.shared.subjectPublisher) { subject in
                guard subject.domain == .habit else { return }
                dispatchHabitLightEvents()
            }
            .onChange(of: lightSurfaceActive) { _, _ in
                dispatchHabitLightEvents()
            }
            .onChange(of: lampMotionAllowed) { _, _ in
                dispatchHabitLightEvents()
            }
            .onChange(of: model.todayRows) { _, rows in
                cancelLightsForUnrecorded(rows)
                reloadGoalSublines(force: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: .goalDataDidChange)) { _ in
                reloadGoalSublines(force: true)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { lightDirector.clearTransient() }
                dispatchHabitLightEvents()
            }
        }
        .sheet(item: $presentedSheet) { route in
            switch route {
            case .numeric(let snapshot):
                HabitMeasureInputSheet(snapshot: snapshot) { value, note in
                    await model.record(kind: .addNumeric(value: value), habitId: snapshot.id, note: note)
                }
            case .retroactive:
                RetroactiveHabitPicker(model: model)
            case .move(let row):
                HabitFolderMoveSheet(model: model, row: row)
            case .addExisting(let folder):
                HabitFolderEditSheet(model: model, folder: folder)
            }
        }
    }

    // MARK: 光归处：事件分发（一处消费，两路播放）

    /// 事件分发：常规路径同步消费，与数据更新落在同一次界面刷新里；
    /// 只有「等弹层退出」这一种情况需要延迟。
    private func dispatchHabitLightEvents() {
        let motionCenter = HoloMotionFeedbackCenter.shared
        guard lampMotionAllowed, scenePhase == .active else {
            // 关闭动效 / 后台：与 HoloRecordArrival 同口径，直接取走丢弃，重开不补播
            for row in model.todayRows {
                _ = motionCenter.consume(HoloMotionSubject(domain: .habit, id: row.id),
                                         enabled: false, isVisible: true)
            }
            return
        }
        guard lightSurfaceActive else {
            // 弹层遮住：事件留在账上，等弹层收起后（信号变化）再播
            wasWaitingForSurface = true
            return
        }
        if wasWaitingForSurface {
            wasWaitingForSurface = false
            // 等弹层收起转场结束再点亮，避免灯在被遮住的列表里提前亮完
            Task { @MainActor in
                do { try await Task.sleep(for: .seconds(HoloScreenTransitionMetrics.duration)) } catch { return }
                drainHabitLightEvents()
            }
            return
        }
        drainHabitLightEvents()
    }

    /// 把账上的完成事件取走，分发行内点亮与飞行
    private func drainHabitLightEvents() {
        guard lampMotionAllowed, scenePhase == .active, lightSurfaceActive else { return }
        let motionCenter = HoloMotionFeedbackCenter.shared
        for row in model.todayRows {
            let subject = HoloMotionSubject(domain: .habit, id: row.id)
            guard let event = motionCenter.consume(subject, enabled: true, isVisible: true) else { continue }
            lightDirector.handle(event: event,
                                 habitId: row.id,
                                 color: HoloEntityPalette.color(forHex: row.colorHex),
                                 flight: flightPlan(for: row))
        }
    }

    /// 起飞决策（规则在 HabitLightDirector.flightPlan）：这一层只负责把量到的位置交过去
    private func flightPlan(for row: HabitRowSnapshot) -> HabitLightFlightPlan? {
        HabitLightDirector.flightPlan(start: lightDirector.stage.rowLampOrigins[row.id],
                                      destination: lightDirector.stage.headerLampCenters[row.id],
                                      tallyCount: model.todayLights.count,
                                      stage: lightDirector.stage)
    }

    private func currentRecordedHabitIds() -> Set<UUID> {
        Set(model.todayRows.filter { $0.today.isRecorded }.map(\.id))
    }

    /// 撤销打卡（isRecorded true→false）：清理该习惯的点火 / 飞行 / 页头占位
    private func cancelLightsForUnrecorded(_ rows: [HabitRowSnapshot]) {
        let recorded = Set(rows.filter { $0.today.isRecorded }.map(\.id))
        for removed in recordedHabitIds.subtracting(recorded) {
            lightDirector.cancel(habitId: removed)
        }
        recordedHabitIds = recorded
    }

    /// 定位到目标习惯（「去今天记录」回跳；等行渲染完成后再滚）
    private func consumeFocus(_ proxy: ScrollViewProxy) {
        guard let focusHabitId, let row = model.todayRows.first(where: { $0.id == focusHabitId }) else { return }
        if let folderID = row.folderID {
            setFolderCollapsed(folderID, to: false)
        }
        if model.folders.isEmpty,
           let index = groupedRows[.checkInHero]?.firstIndex(where: { $0.id == focusHabitId }),
           index >= Self.heroCardLimit {
            heroExpanded = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation(HoloAnimation.smooth) {
                proxy.scrollTo(focusHabitId, anchor: .center)
            }
            onFocusConsumed()
        }
    }

    private func reloadGoalSublines(force: Bool = false) {
        let fingerprint = model.todayRows
            .filter { $0.kind != .checkIn && !$0.isBadHabit }
            .map { NumericGoalSublineFingerprint(id: $0.id, isRecorded: $0.today.isRecorded, todayValue: $0.today.todayValue) }
        guard force || fingerprint != lastNumericGoalFingerprint else { return }
        lastNumericGoalFingerprint = fingerprint

        let next = GoalHabitSourceLink.tileSublines(for: Set(fingerprint.map(\.id)))
        if next != goalSublines {
            goalSublines = next
        }
    }

    /// 能不能关联专注：未暂停/归档、非坏习惯，且打卡型或单位是分钟的数值型
    private func focusEligible(_ row: HabitRowSnapshot) -> Bool {
        guard onStartFocus != nil, row.allowsTodayRecord, !row.isBadHabit else { return false }
        return row.kind == .checkIn || isDurationHabit(row)
    }

    /// 时长型：不是打卡型，且单位是分钟（行内 ▶ 智能按钮只给它们）
    private func isDurationHabit(_ row: HabitRowSnapshot) -> Bool {
        guard row.kind != .checkIn else { return false }
        let unit = row.unit.lowercased()
        return unit.contains("分") || unit.contains("min")
    }

    private func focusBinding(_ row: HabitRowSnapshot) -> FocusBinding {
        .habit(id: row.id, title: row.name)
    }

    /// 菜单 / 左滑：打开开始弹层（预绑定该习惯）
    private func openFocusSheet(_ row: HabitRowSnapshot) -> (() -> Void)? {
        guard focusEligible(row), let onStartFocus else { return nil }
        return { onStartFocus(focusBinding(row), false) }
    }

    private func habitRow(_ row: HabitRowSnapshot) -> some View {
        HabitRowView(
            snapshot: row,
            isSaving: model.coordinator.savingHabitIds.contains(row.id),
            inlineErrorMessage: model.inlineError?.habitId == row.id ? model.inlineError?.message : nil,
            ignitionToken: lightDirector.ignitions[row.id],
            goalSubline: goalSublines[row.id],
            onOpenTodayRecords: {
                onOpenTodayRecords(row.id)
            },
            onToggleCheckIn: {
                // 来源是今天页：好习惯首次完成的回执触感延后到灯最亮那一刻（§4.8）
                Task {
                    await model.record(kind: .toggleCheckIn, habitId: row.id,
                                       deferCompletionHapticToLamp: true)
                }
            },
            onIncrement: {
                Task { await model.record(kind: .increment(amount: 1), habitId: row.id) }
            },
            onDecrement: {
                Task { await model.record(kind: .removeLatestNumeric, habitId: row.id) }
            },
            onMeasureRecord: {
                presentedSheet = .numeric(row)
            },
            focusBinding: (focusEligible(row) && isDurationHabit(row)) ? focusBinding(row) : nil,
            onQuickFocus: { binding in onStartFocus?(binding, true) }
        )
        .habitRowLifecycleMenu(row, onEdit: onOpenHabitSettings, onStartFocus: openFocusSheet(row)) {
            presentedSheet = .move(row)
        }
        .modifier(HabitFocusSwipe(row: row, swipedId: $swipedFocusRowID, action: openFocusSheet(row)))
    }

    /// 当前存在可补录的进行中好习惯时才展示「补录」入口（空库/仅坏习惯/全暂停时隐藏）
    private var hasRetroactiveEligibleHabits: Bool {
        model.todayRows.contains { !$0.isBadHabit }
    }

    // MARK: 头部（日期已上移到页面头刊头；这里只留今日的灯 + 补录文字入口）

    private var headerSection: some View {
        HStack(spacing: HoloSpacing.sm) {
            if !model.todayLights.isEmpty {
                todayLightsRow
            } else {
                Spacer(minLength: 0)
            }
            if hasRetroactiveEligibleHabits {
                retroactiveLink
            }
        }
    }

    private var retroactiveLink: some View {
        Button {
            presentedSheet = .retroactive
        } label: {
            Text(String(localized: "补录"))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.holoToolText)
                .underline(true, color: .holoToolBorder)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .accessibilityIdentifier("habit.today.retroactive")
    }

    /// 第二行：今天点亮了 N / M + 一排小灯（M > 12 只留文字；飞行落地前 N 与小灯先压住）
    private var todayLightsRow: some View {
        let lights = model.todayLights
        let lit = lights.filter { $0.isLit && !lightDirector.pendingLanding.contains($0.id) }.count
        return HStack(spacing: HoloSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.xs) {
                Text("今天点亮了")
                    .font(.system(size: 13))
                    .foregroundColor(.holoToolTextSecondary)
                Text("\(lit)")
                    .font(.holoHeroNumber(size: 17))
                    .foregroundColor(lit > 0 ? .holoToolText : .holoToolTextSecondary)
                    .contentTransition(.numericText(value: Double(lit)))
                Text("/ \(lights.count)")
                    .font(.system(size: 13))
                    .foregroundColor(.holoToolTextSecondary)
            }
            Spacer(minLength: 0)
            if lights.count <= HabitTodayLightsMetrics.maxLampCount {
                HStack(spacing: HabitTodayLightsMetrics.lampSpacing) {
                    ForEach(lights) { light in
                        HabitTodayHeaderLamp(
                            light: light,
                            color: HoloEntityPalette.color(forHex: light.colorHex),
                            landingSuppressed: lightDirector.pendingLanding.contains(light.id),
                            animatesLanding: lampMotionAllowed
                        )
                    }
                }
                .accessibilityHidden(true)
                // 小灯排是否完整露在视口里（iOS 18+ 仅测量 content 静态 Y + onScrollGeometryChange 推导，
                // 消除滚动每帧 GeometryReader + PreferenceKey 树归约）
                .modifier(HabitTallyGeometryReporter(director: lightDirector))
            }
        }
        .animation(HoloAnimation.lightLandPulse, value: lit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("今天点亮了 \(lit) / \(lights.count)"))
    }

    // MARK: 分节列表（今天的打卡主角 → 记数字 → 每周每月 → 想减少的事）

    @ViewBuilder
    private var sectionList: some View {
        let grouped = groupedRows

        if let heroes = grouped[.checkInHero], !heroes.isEmpty {
            sectionLabel(String(localized: "今天的打卡 · \(heroes.count) 个"))
            ForEach(heroExpanded ? heroes : Array(heroes.prefix(Self.heroCardLimit))) { row in
                heroCard(row)
                    .id(row.id)
            }
            if heroes.count > Self.heroCardLimit, !heroExpanded {
                expandHeroButton(count: heroes.count)
            }
        }

        if let rows = grouped[.numeric], !rows.isEmpty {
            sectionLabel(String(localized: "记数字 · \(rows.count) 个"))
            ForEach(rows) { row in
                habitRow(row)
                    .id(row.id)
            }
        }

        if let rows = grouped[.weekly], !rows.isEmpty {
            sectionLabel(String(localized: "每周与每月 · \(rows.count) 个"))
            ForEach(rows) { row in
                habitRow(row)
                    .id(row.id)
            }
        }

        if let rows = grouped[.bad], !rows.isEmpty {
            sectionLabel(String(localized: "想减少的事 · \(rows.count) 个"))
            ForEach(rows) { row in
                habitRow(row)
                    .id(row.id)
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .kerning(0.5)
            .foregroundColor(.holoToolTextSecondary)
            .padding(.top, 8)
    }

    private func expandHeroButton(count: Int) -> some View {
        Button {
            withAnimation(HoloAnimation.quick) { heroExpanded = true }
        } label: {
            Text(String(localized: "查看全部 \(count) 个"))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.holoPrimary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 40)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.holoPrimary.opacity(0.06))
                )
        }
        .buttonStyle(HoloPressStyle())
        .accessibilityIdentifier("habit.today.expandHeroes")
    }

    // MARK: 主角大卡（每日打卡好习惯：连续大数字 + 大打卡钮 + 近一周条）

    private func heroCard(_ row: HabitRowSnapshot) -> some View {
        let done = row.today.isRecorded
        let accent = HoloEntityPalette.color(forHex: row.colorHex)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: HoloSpacing.md) {
                // 左侧信息区=行主体（AX 单元素，identifier 与普通行同款；点开概览弹层）
                Button {
                    onOpenTodayRecords(row.id)
                } label: {
                    HStack(spacing: HoloSpacing.md) {
                        row.iconImage(size: 20)
                            .foregroundColor(accent)
                            .frame(width: 42, height: 42)
                            .background(RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(accent.opacity(0.12)))
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            if let streak = row.streak, streak.value > 0 {
                                Text("\(streak.value) \(streak.unitName)")
                                    .font(.system(size: 27, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundColor(accent)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                            }
                            Text(heroSubtitle(row))
                                .font(.system(size: 12))
                                .foregroundColor(.holoToolTextSecondary.opacity(0.9))
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("habit.rowbody.\(row.id)")
                .accessibilityLabel(Text(String(localized: "查看\(row.name)今天的记录")))
                .accessibilityHint(Text(String(localized: "连续打卡中")))

                Button {
                    // 来源是今天页：好习惯首次完成的回执触感延后到灯最亮那一刻（§4.8）
                    Task {
                        await model.record(kind: .toggleCheckIn, habitId: row.id,
                                           deferCompletionHapticToLamp: true)
                    }
                } label: {
                    Group {
                        if done {
                            // 已打卡 = 一盏更大的习惯灯（主角卡按比例放大）
                            HabitLampView(
                                color: accent,
                                ignitionToken: lightDirector.ignitions[row.id],
                                allowsMotion: lampMotionAllowed,
                                lampDiameter: HabitTodayLightsMetrics.heroLampDiameter
                            )
                            .frame(width: 56, height: 56)
                            .transition(.opacity)
                        } else {
                            Text(String(localized: "打卡"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(accent)
                                .frame(width: 66, height: 52)
                                .background(Capsule().fill(accent.opacity(0.14)))
                                .transition(.opacity)
                        }
                    }
                    .animation(HoloAnimation.reducedFade, value: done)
                }
                .buttonStyle(HoloPressStyle())
                .disabled(model.coordinator.savingHabitIds.contains(row.id))
                // 光点起飞起点 = 主角卡打卡灯中心
                .habitLampOrigin(id: row.id)
                .accessibilityIdentifier("habit.row.\(row.id).record")
                .accessibilityLabel(Text(done ? String(localized: "取消打卡") : String(localized: "打卡")))
            }
            if let description = row.habitDescription {
                // 描述：伸到打卡钮下方取满宽（375pt 屏 241pt，16 字一行放下）；不截断，字号调大时换行
                Text(description)
                    .font(.system(size: 12))
                    .foregroundColor(.holoToolTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 42 + HoloSpacing.md)
                    .allowsHitTesting(false)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [accent.opacity(0.1), accent.opacity(0.045)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(accent.opacity(0.25), lineWidth: 1)
        )
        .habitRowLifecycleMenu(row, onEdit: onOpenHabitSettings, onStartFocus: openFocusSheet(row)) {
            presentedSheet = .move(row)
        }
    }

    /// 大卡副行：没打卡给习惯名+激励，已打卡给习惯名；周条贴卡底
    private func heroSubtitle(_ row: HabitRowSnapshot) -> String {
        if row.today.isRecorded { return row.name }
        return row.streak?.value ?? 0 > 0
            ? "\(row.name) · \(String(localized: "别断了今天"))"
            : row.name
    }

    // MARK: 主题文件夹

    @ViewBuilder
    private var folderList: some View {
        let folderIDs = Set(model.folders.map(\.id))
        let grouped = Dictionary(grouping: model.todayRows) { row in
            row.folderID.flatMap { folderIDs.contains($0) ? $0 : nil }
        }

        ForEach(model.folders) { folder in
            let rows = grouped[folder.id] ?? []
            let isCollapsed = collapsedFolders.contains(folder.id)
            folderHeader(folder, count: rows.count, isCollapsed: isCollapsed)
            if !isCollapsed {
                if rows.isEmpty {
                    addToFolderMenu(folder)
                } else {
                    habitRows(rows)
                }
            }
        }

        if let ungrouped = grouped[nil], !ungrouped.isEmpty {
            sectionLabel(String(localized: "未分组"))
            habitRows(ungrouped)
        }
    }

    private func habitRows(_ rows: [HabitRowSnapshot]) -> some View {
        ForEach(rows) { row in
            habitRow(row)
                .id(row.id)
        }
    }

    private func folderHeader(_ folder: HabitFolderSummary, count: Int, isCollapsed: Bool) -> some View {
        Button {
            withAnimation(HoloAnimation.quick) { setFolderCollapsed(folder.id, to: !isCollapsed) }
        } label: {
            HStack(spacing: HoloSpacing.sm) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 16)
                    .foregroundColor(.holoToolTextSecondary)
                HabitFolderBadge(emoji: folder.emoji, sticker: folder.sticker)
                Text(folder.name)
                    .holoText(.body)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
            }
            .foregroundColor(.holoToolText)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .accessibilityValue(isCollapsed
                            ? String(localized: "已折叠，\(count) 项习惯")
                            : String(localized: "已展开，\(count) 项习惯"))
        .accessibilityIdentifier("habit.folder.\(folder.id)")
    }

    private func addToFolderMenu(_ folder: HabitFolderSummary) -> some View {
        Menu {
            if model.todayRows.contains(where: { $0.folderID != folder.id }) {
                Button(String(localized: "从已有习惯添加")) { presentedSheet = .addExisting(folder) }
            }
            Button(String(localized: "新建习惯")) { onOpenAddHabit(folder.id) }
        } label: {
            Label(String(localized: "添加习惯"), systemImage: "plus")
                .holoText(.supporting)
                .foregroundColor(.holoToolAction)
                .frame(minHeight: 44)
        }
        .padding(.leading, HoloSpacing.lg)
    }

    // MARK: 底部暂停轻量入口（有活跃列表且有暂停时）

    @ViewBuilder
    private var pausedEntry: some View {
        if model.pausedCount > 0, !model.todayRows.isEmpty {
            Button {
                onOpenLifecycleList()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "pause.circle")
                        .font(.system(size: 13))
                    Text(String(localized: "已暂停 \(model.pausedCount) 项"))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                }
                .font(.system(size: 12))
                .foregroundColor(.holoToolTextSecondary)
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
            .accessibilityIdentifier("habit.today.paused")
        }
    }

    // MARK: 空状态（分形态，不伪装；全暂停/全归档/首次空；P5 #9 改一句话留白）

    @ViewBuilder
    private var emptyState: some View {
        if !model.pausedRows.isEmpty {
            HoloQuietEmptyState(
                line: "给日常留一点空隙",
                byline: "— \(String(localized: "暂停中的习惯和以前的记录都还在。"))",
                actionTitle: "查看暂停习惯",
                action: { onOpenLifecycleList() }
            )
        } else if !model.archivedRows.isEmpty {
            HoloQuietEmptyState(
                line: "习惯都已归档",
                byline: "— \(String(localized: "想继续的时候，可以再找回来。"))",
                actionTitle: "查看归档习惯",
                action: { onOpenLifecycleList() }
            )
        } else {
            HoloQuietEmptyState(
                line: "从一件小事开始",
                byline: "— \(String(localized: "先创建一个习惯，今天就能留下第一条记录。"))",
                actionTitle: "创建第一个习惯",
                action: { onOpenAddHabit(nil) }
            )
        }
    }
}

// MARK: - 页头小灯（E 光归处的落点）

/// 「今日的灯」的局部尺寸
enum HabitTodayLightsMetrics {
    /// 超过这个数量不画小灯，只显示文字（打卡也不飞）
    static let maxLampCount = 12
    /// 小灯直径与间距
    static let lampDiameter: CGFloat = 9
    static let lampSpacing: CGFloat = 6
    /// 落地轻跳的放大峰值（scale 1 → 1.7 → 1）
    static let landScale: CGFloat = 1.7
    /// 轻跳里「放大」占整段时长的比例，其余时间回落
    static let landRiseFraction: Double = 0.4
    /// 主角大卡的灯体直径（56pt 命中区按 30/44 同比例放大）
    static let heroLampDiameter: CGFloat = 38
    /// 灯体中心与白色混合比例（深色更收敛，与行内灯一致）
    static let mixFraction: Double = 0.55
    static let mixFractionDark: Double = 0.35
}

/// 页头一颗小灯：未亮 = 边框灰；亮 = 习惯色径向渐变（同灯体按比例缩小）。
/// 飞行落地前被 pendingLanding 压住画成未亮；落地（或兜底放行）后亮起并轻跳。
/// 结构固定不变（灰底 + 亮层叠在一起，只变透明度）：不靠「插入一个新视图 + 过渡动画」来亮灯，
/// 实测那种写法在亮灯同时起跳时会先在错位处闪一下、再灭一下才正常亮。
private struct HabitTodayHeaderLamp: View {
    let light: HabitTodayLight
    let color: Color
    let landingSuppressed: Bool
    /// 是否播放落地轻跳（完成动效开关 + 系统减弱动态效果）
    let animatesLanding: Bool
    @Environment(\.colorScheme) private var scheme
    /// 轻跳的当前缩放（1 = 静止）。用状态动画驱动：KeyframeAnimator 在这种
    /// 「视图插入即起播」的场景下实测不播（模拟器连拍：落地后小灯始终 9pt 没有放大）
    @State private var litScale: CGFloat = 1

    private var showsLit: Bool {
        light.isLit && !landingSuppressed
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.holoToolBorder)
            Circle()
                .fill(litGradient)
                .opacity(showsLit ? 1 : 0)
        }
        .scaleEffect(litScale)
        .frame(width: HabitTodayLightsMetrics.lampDiameter,
               height: HabitTodayLightsMetrics.lampDiameter)
        // 亮 / 熄都是 0.25s 淡变；落地轻跳由 playLandingPulse 用状态动画播
        .animation(HoloAnimation.reducedFade, value: showsLit)
        .onChange(of: showsLit) { _, isLit in
            if isLit {
                if animatesLanding { playLandingPulse() }
            } else {
                litScale = 1
            }
        }
        // 终点上报：小灯中心（habitToday 坐标系）
        .background(
            GeometryReader { geo in
                let frame = geo.frame(in: .named(HabitTodayLightSpace.content))
                Color.clear.preference(
                    key: HabitLampDestinationKey.self,
                    value: [light.id: CGPoint(x: frame.midX, y: frame.midY)]
                )
            }
        )
        .accessibilityHidden(true)
    }

    /// 落地轻跳：scale 1 → 1.7 → 1，共 lightLandDuration。只在「未亮 → 亮」的变化时播；
    /// 打开页面时已经亮着的灯不跳
    private func playLandingPulse() {
        litScale = 1
        Task { @MainActor in
            withAnimation(HoloAnimation.lightLandRise) { litScale = HabitTodayLightsMetrics.landScale }
            try? await Task.sleep(
                for: .seconds(HoloAnimation.lightLandDuration * HabitTodayLightsMetrics.landRiseFraction))
            withAnimation(HoloAnimation.lightLandFall) { litScale = 1 }
        }
    }

    private var litGradient: RadialGradient {
        RadialGradient(
            colors: [
                color.holoMixed(
                    with: .white,
                    fraction: scheme == .dark
                        ? HabitTodayLightsMetrics.mixFractionDark
                        : HabitTodayLightsMetrics.mixFraction),
                color
            ],
            center: .center,
            startRadius: 0,
            endRadius: HabitTodayLightsMetrics.lampDiameter / 2
        )
    }
}

// MARK: - 测量输入弹层

private enum HabitTodaySheet: Identifiable {
    case numeric(HabitRowSnapshot)
    case retroactive
    case move(HabitRowSnapshot)
    case addExisting(HabitFolderSummary)

    var id: String {
        switch self {
        case .numeric(let row): return "numeric-\(row.id)"
        case .retroactive: return "retroactive"
        case .move(let row): return "move-\(row.id)"
        case .addExisting(let folder): return "folder-\(folder.id)"
        }
    }
}

/// 测量记录输入：有限非负数值（含真实 0），可选备注（方案 §8.2/§11.4）
struct HabitMeasureInputSheet: View {

    private enum Field: Hashable {
        case value
        case note
    }

    let snapshot: HabitRowSnapshot
    var onSave: (Double, String?) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var valueText = ""
    @State private var note = ""
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var showDismissAlert = false
    @FocusState private var focusedField: Field?

    private var hasUnsavedChanges: Bool {
        !valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "记录\(snapshot.name)"),
            onClose: {
                // 与原「取消」同语义：空内容直接关，动过就先确认（§2.3）
                if hasUnsavedChanges { showDismissAlert = true } else { dismiss() }
            },
            primaryTitle: isSaving ? String(localized: "保存中…") : String(localized: "保存"),
            primaryAction: { Task { await save() } },
            primaryDisabled: isSaving || !isValidInput,
            primaryHint: inputHint,
            footerBackground: .clear,
            footerShowsDivider: false,
            primaryIdentifier: "habit.record.save"
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: HoloSpacing.md) {
                    if snapshot.kind == .count, let total = snapshot.today.todayValue {
                        Text("今天已累计 \(HabitPresentationProjector.formatValue(total)) \(unitText)")
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolTextSecondary)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            TextField(unitPlaceholder, text: $valueText)
                                #if canImport(UIKit)
                                .keyboardType(.decimalPad)
                                #endif
                                .font(.system(size: 26, weight: .semibold).monospacedDigit())
                                .foregroundColor(.holoToolText)
                                .focused($focusedField, equals: .value)
                                .accessibilityIdentifier("habit.measure.value")
                            if !unitText.isEmpty {
                                Text(unitText)
                                    .font(.system(size: 15))
                                    .foregroundColor(.holoToolTextSecondary)
                            }
                        }
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 12))
                                .foregroundColor(.holoToolError)
                        }
                    }
                    .padding()
                    .background(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous).fill(Color.holoToolInset))

                    TextField(String(localized: "备注（可选）"), text: $note)
                        .font(.holoBody)
                        .foregroundColor(.holoToolText)
                        .focused($focusedField, equals: .note)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .padding()
                        .background(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous).fill(Color.holoToolInset))
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.top, HoloSpacing.md)
                .padding(.bottom, HoloSpacing.sm)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear { focusedField = .value }
        .disabled(isSaving)
        .interactiveDismissDisabled(isSaving || hasUnsavedChanges)
        .sheetDismissGuard {
            guard !isSaving else { return }
            if hasUnsavedChanges { showDismissAlert = true } else { dismiss() }
        }
        .unsavedChangesAlert(isPresented: $showDismissAlert) { dismiss() }
        // 内容会超出现在的高度：补全屏档，底部不再被切掉
        .presentationDetents([.height(300), .large])
    }

    /// 输入是否可保存（Locale 合法数值且过符号门槛）。无效即置灰主按钮，
    /// 不再「点了才报错」（11-05 挑刺 P2）
    private var isValidInput: Bool {
        parsedValue != nil
    }

    /// 主按钮置灰时的一行原因
    private var inputHint: String? {
        guard !isSaving, !isValidInput else { return nil }
        return valueText.trimmingCharacters(in: .whitespaces).isEmpty
            ? String(localized: "输入本次数值后可保存")
            : String(localized: "数值格式不对，例如 70.5")
    }

    /// 当前输入解析结果（save 与置灰判断共用同一套口径）
    private var parsedValue: Double? {
        let formatter = NumberFormatter()
        formatter.locale = Locale.current
        formatter.numberStyle = .decimal
        guard let number = formatter.number(from: valueText.trimmingCharacters(in: .whitespaces)),
              let value = number as? Double, value.isFinite,
              snapshot.kind == .count ? value > 0 : value >= 0 else { return nil }
        return value
    }

    private var unitText: String { snapshot.unit }

    private var unitPlaceholder: String {
        snapshot.kind == .measure ? String(localized: "本次测量值") : String(localized: "本次数量")
    }

    private func save() async {
        guard !isSaving, let value = parsedValue else {
            if parsedValue == nil {
                errorMessage = String(localized: "请输入有效的数值（不能为空或负数）")
                focusedField = .value
            }
            return
        }
        isSaving = true
        defer { isSaving = false }
        if await onSave(value, note.isEmpty ? nil : note) { dismiss() }
        else { errorMessage = String(localized: "这次没有保存成功，内容还在，请重试") }
    }
}

// MARK: - 补录习惯选择

/// 补录选择弹层的稳定高度解算：空态给固定安全高度，列表态先用估算行高占位，拿到真实首行高度后再贴合。
enum HabitRetroactivePickerMetrics {
    static let emptyStateContentHeight: CGFloat = 220
    static let listVerticalPadding: CGFloat = 60
    static let fallbackRowHeight: CGFloat = 58

    static func contentHeight(rowCount: Int, measuredRowHeight: CGFloat) -> CGFloat {
        guard rowCount > 0 else { return emptyStateContentHeight }
        let effectiveRowHeight = (measuredRowHeight.isFinite && measuredRowHeight > 0)
            ? measuredRowHeight
            : fallbackRowHeight
        return ceil(listVerticalPadding + effectiveRowHeight * CGFloat(rowCount))
    }
}

/// 今天页补录入口：先选习惯，再进既有补签/补记弹层（V2 §5.2 统一入口文案「补录」）
private struct RetroactiveHabitPicker: View {

    @ObservedObject var model: HabitModuleViewModel
    @Environment(\.dismiss) private var dismiss

    /// 只提供支持的模式：好习惯（打卡每日/数值）且进行中（既有资格规则）
    private var eligibleRows: [HabitRowSnapshot] {
        model.todayRows.filter { !$0.isBadHabit }
    }

    /// 首行高度（行高一致，用作所有行的行高）
    @State private var rowHeight: CGFloat = 0

    var body: some View {
        NavigationStack {
            Group {
                if eligibleRows.isEmpty {
                    emptyPickerView
                } else {
                    List(eligibleRows) { row in
                        Button {
                            dismiss()
                            // 打开既有补签/补记弹层（模式/日期由既有弹层承载）
                            PendingRetroactiveOpener.shared.open(habitId: row.id)
                        } label: {
                            HStack(spacing: HoloSpacing.md) {
                                row.iconImage(size: 15)
                                    .foregroundColor(HoloEntityPalette.color(forHex: row.colorHex))
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.name)
                                        .foregroundColor(.holoToolText)
                                    Text(actionText(row))
                                        .font(.system(size: 12))
                                        .foregroundColor(.holoToolTextSecondary)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.holoToolSurface)
                        // List 量不到自身内容高度：量首行高度，行数 × 行高交给弹层
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                            if newHeight.isFinite, newHeight > 0, abs(newHeight - rowHeight) >= 1 {
                                rowHeight = newHeight
                            }
                        }
                    }
                    .holoFormSurface()
                }
            }
            .presentationBackground(Color.holoToolBackground)
            // 始终使用稳定外部高度，绝不触发 List 自测死循环；空态与非空态均可顺畅关闭或下拉退出
            .holoContentFittedSheet(navigationBar: true, contentHeight: pickerContentHeight)
            .navigationTitle(String(localized: "选择要补录的习惯"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头（只有关闭）
            .holoMacSheetHeader(String(localized: "选择要补录的习惯"))
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundColor(.holoToolTextSecondary) }
                    .accessibilityLabel(Text("关闭"))
                }
            }
            #endif
        }
    }

    private var emptyPickerView: some View {
        VStack(spacing: HoloSpacing.md) {
            Text(String(localized: "暂无可补录的习惯"))
                .font(.holoBody)
                .foregroundColor(.holoToolText)
            Text(String(localized: "新建一个好习惯后，漏记的日子都可以在这里补录。"))
                .font(.system(size: 13))
                .foregroundColor(.holoToolTextSecondary)
                .multilineTextAlignment(.center)
            Button {
                dismiss()
            } label: {
                Text(String(localized: "关闭"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.holoToolText)
                    .padding(.horizontal, HoloSpacing.xl)
                    .padding(.vertical, HoloSpacing.sm)
                    .background(Color.holoToolSurface)
                    .clipShape(Capsule())
            }
            .buttonStyle(HoloPressStyle())
            .padding(.top, HoloSpacing.xs)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, HoloSpacing.xl)
        .background(Color.holoToolBackground)
    }

    /// 列表内容高度（空态固定安全高度；有数据时先用估算行高，拿到实测首行高度后平滑更新）
    private var pickerContentHeight: CGFloat {
        HabitRetroactivePickerMetrics.contentHeight(
            rowCount: eligibleRows.count,
            measuredRowHeight: rowHeight
        )
    }

    /// 实际动作按既有资格区分（V2 §5.2：入口统一叫补录，动作再分补签/补记）
    private func actionText(_ row: HabitRowSnapshot) -> String {
        String(localized: "补录")
    }
}

/// 补签弹层的打开中转：习惯选择弹层 dismiss 后由宿主视图消费
/// （sheet 之上再开 sheet 需在非 sheet 层级触发）
@MainActor
final class PendingRetroactiveOpener: ObservableObject {
    static let shared = PendingRetroactiveOpener()
    @Published var habitId: UUID?
    func open(habitId: UUID) { self.habitId = habitId }
}


// MARK: - 习惯行左滑「专注」

/// 习惯行左滑露出墨色「专注」键。action 为 nil（不适合专注的习惯）时原样返回，不挂任何手势。
private struct HabitFocusSwipe: ViewModifier {
    let row: HabitRowSnapshot
    @Binding var swipedId: UUID?
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action {
            SwipeActionView(
                isRevealed: Binding(
                    get: { swipedId == row.id },
                    set: { revealed in
                        if revealed { swipedId = row.id } else if swipedId == row.id { swipedId = nil }
                    }
                ),
                customAction: SwipeCustomAction(
                    title: String(localized: "专注"),
                    systemImage: "moonphase.first.quarter",
                    action: action
                )
            ) { content }
        } else {
            content
        }
    }
}
