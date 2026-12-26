//
//  HabitModuleViewModel.swift
//  Holo
//
//  习惯模块状态（2026-10 交互重构）：三页签、值快照刷新、筛选固定集合、
//  页面内撤销提示。只消费 repository/coordinator 的事实，不自建业务事实。
//

import Foundation
import Combine
import SwiftUI

// MARK: - ViewModel

@MainActor
final class HabitModuleViewModel: ObservableObject {

    // MARK: 页签

    /// 页签顺序（2026-12-04 全模块统一）：日常功能在左 → 数据分析在右。
    /// 「专注」自带「开始 | 统计」二级切换，位于今天与回顾之间。
    enum Tab: String, CaseIterable {
        case today
        case focus
        case review

        var displayName: String {
            switch self {
            case .today: return String(localized: "今天")
            case .focus: return String(localized: "专注")
            case .review: return String(localized: "回顾")
            }
        }

        var icon: String {
            switch self {
            case .today: return "checkmark.circle.fill"
            case .focus: return "moonphase.first.quarter"
            case .review: return "calendar"
            }
        }
    }

    // MARK: 回顾路由（V2 §9：整体 → 单习惯，返回恢复整体）

    enum ReviewRoute: Equatable {
        case overview
        case single(UUID)
    }

    // MARK: 筛选

    enum TodayFilter: Equatable {
        case all
        case unrecorded
    }

    // MARK: 行内错误

    struct InlineError: Equatable {
        let habitId: UUID
        let message: String
    }

    // MARK: 发布状态

    @Published var selectedTab: Tab = .today {
        didSet {
            if selectedTab == .review, needsReviewRebuild {
                rebuildReviewOverviewNow()
            }
        }
    }
    @Published private(set) var todayRows: [HabitRowSnapshot] = []
    @Published private(set) var folders: [HabitFolderSummary] = []
    @Published private(set) var pausedRows: [HabitRowSnapshot] = []
    @Published private(set) var archivedRows: [HabitRowSnapshot] = []
    /// 回顾：当前月份（模块级唯一月份持有者，V2 §A03）
    @Published var overviewMonth: Date = Calendar.current.date(
        from: Calendar.current.dateComponents([.year, .month], from: Date())) ?? Date()
    /// 回顾：整体 / 单习惯（返回整体恢复原月份与位置，V2 §9）
    @Published var reviewRoute: ReviewRoute = .overview
    /// 单习惯回顾进入时的一次性默认范围（弹层「查看长期回顾」→ 近30天直接看走势，
    /// 整体页点行 → 按类型取默认；消费即清空，返回再进不再复用）
    var singleReviewEntryRange: HabitReviewRange? = nil

    /// 单习惯回顾默认范围（统一入口）：打卡型看本月月历；数值型「最近记录」窗口——
    /// 不按固定时间长短取，低频习惯半年一记也保证一屏看到最近一批记录（2026-10-26 拍板）
    func defaultSingleReviewRange(isCheckIn: Bool) -> HabitReviewRange {
        isCheckIn ? .month(overviewMonth)
                  : .recentRecords(count: HabitReviewRange.defaultRecentCount)
    }
    /// 回顾整体月度快照
    @Published private(set) var reviewOverview: HabitReviewOverviewSnapshot?
    /// 记录查询失败（不能用空数据冒充「从未记录」，V2 §10）
    @Published private(set) var reviewLoadFailed = false
    /// 今天已记录的不同习惯数（新口径，方案 §9.1）
    @Published private(set) var recordedTodayCount: Int = 0
    /// 页头「今日的灯」（审美七项 P1 光归处）：好习惯一盏，今天已记录 = 亮。
    /// 口径与 recordedTodayCount（含坏习惯）不同，互不影响
    @Published private(set) var todayLights: [HabitTodayLight] = []
    @Published private(set) var isLoading = true
    @Published var todayFilter: TodayFilter = .all {
        didSet { recomputeFilteredRows() }
    }
    /// 「未记录」筛选本次可见的 ID 集合（进入筛选时固定；离开/跨日重算）
    private var unrecordedFilterIds: Set<UUID>?
    @Published private(set) var filteredTodayRows: [HabitRowSnapshot] = []

    /// 行内错误
    @Published var inlineError: InlineError?
    /// 需要权益的动作（View 层接 HoloPlusActionCoordinator）
    @Published var pendingEntitlement: HabitEntitlementAction?

    /// 暂停管理入口计数（今天页）
    var pausedCount: Int { pausedRows.count }

    /// 回顾有效可见集合（nil=全部；[]=用户明确全关；非空=白名单）。
    /// 与整体摘要/列表共用同一集合（V2 §6.2）
    var visibleIdsForReview: [UUID]? {
        HabitStatsDisplaySettings.shared.effectiveStatsVisibleIds()
    }

    var weekCalendar: Calendar { HabitStatsDisplaySettings.shared.weekCalendar }

    let coordinator: HabitActionCoordinator
    private let repository: HabitRepository
    private var cancellables: Set<AnyCancellable> = []
    /// 刷新时钟：一次投影内固定（方案 §9.3）
    private(set) var projectionNow: Date = Date()

    // MARK: 初始化

    private var hasLoadedOnce = false
    private var needsReviewRebuild = true
    private var isPresentationVisible = true
    private var needsRefreshWhileHidden = false
    /// 本视图模型自身发起记录写入期间置 true：同步发出的 .habitDataDidChange 在进入
    /// 150ms 防抖前被过滤掉，防止打卡后第 150ms（灯芯点亮峰值）触发第二次全库 refresh()。
    private var isPerformingLocalRecordMutation = false
    /// 测试可观测：记录全量 refresh() 调用次数
    private(set) var fullRefreshCount = 0
    /// 测试可观测：记录单习惯增量刷新调用次数
    private(set) var incrementalRefreshCount = 0

    init(repository: HabitRepository? = nil,
         coordinator: HabitActionCoordinator? = nil) {
        self.repository = repository ?? .shared
        self.coordinator = coordinator ?? .shared
        bindDataChangeNotifications()
        // 不在 init() 同步扫全库，避免点击习惯模块首帧阻塞主线程 1–2 秒；统一交 warmUp() 执行一次。
    }

    /// 异步等待存储就绪后首次刷新（容器 onAppear 调用）。
    /// 正确等待姿势：挂起协程等 store 就绪（CheckedContinuation），不阻塞任何线程。
    /// 本类是 @MainActor，Task 继承主执行器，await 返回后天然回主线程。
    /// （旧写法 `_ = persistentContainer` 拿到的只是容器对象，store 仍在后台加载，
    /// 随后主线程 setup()/refresh() 撞上未就绪的库会阻塞主线程——开发规范 §10）
    func warmUp() {
        if hasLoadedOnce { return }
        if repository.isReady {
            refresh()
            return
        }
        Task { [weak self] in
            await CoreDataStack.shared.waitUntilReady()
            guard let self else { return }
            self.repository.setup()
            self.refresh()
        }
    }

    func setPresentationVisible(_ visible: Bool) {
        guard visible != isPresentationVisible else { return }
        isPresentationVisible = visible
        if visible && needsRefreshWhileHidden {
            needsRefreshWhileHidden = false
            refresh()
        }
    }

    private func bindDataChangeNotifications() {
        HabitStatsDisplaySettings.shared.$weekStartDay
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.isPresentationVisible {
                    self.refresh()
                } else {
                    self.needsRefreshWhileHidden = true
                }
            }
            .store(in: &cancellables)

        // 模块根容器观察：页面尚未创建时也不丢刷新；本 ViewModel 自身打卡触发的通知在
        // 进入 debounce 前直接过滤，彻底消灭动画播到第 150ms 时的第二次全库重算。
        NotificationCenter.default.publisher(for: .habitDataDidChange)
            .filter { [weak self] _ in
                guard let self else { return true }
                return !self.isPerformingLocalRecordMutation
            }
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.isPresentationVisible {
                    self.refresh()
                } else {
                    self.needsRefreshWhileHidden = true
                }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .visualAssetsDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.repository.isReady,
                      let folders = try? self.repository.fetchFolderSummaries() else { return }
                self.folders = folders
            }
            .store(in: &cancellables)
    }

    // MARK: 数据刷新（批量投影，固定窗口）

    /// 上一次投影材料（overviewMonth 切换时免 fetch 重建回顾快照）
    private var lastReviewHabits: [HabitReviewHabitInfo] = []
    private var lastProjectionData: HabitProjectionData?

    func refresh() {
        // 未就绪时静默返回（等 warmUp 异步完成后会再刷）；
        // 这里绝不能同步 setup()——会在主线程阻塞等库，页面整体卡黑
        guard repository.isReady else { return }
        fullRefreshCount += 1
        projectionNow = Date()
        let calendar = weekCalendar

        let facts: [HabitRecordFact]
        do {
            facts = try repository.tryAllRecordFacts()
            folders = try repository.fetchFolderSummaries()
            reviewLoadFailed = false
        } catch {
            // 查询失败：保留旧快照并明确标记（§10 失败可表达），不拿空数据冒充无记录
            reviewLoadFailed = true
            isLoading = false
            return
        }

        let activeHabits = repository.activeHabits.renderable
        let pausedHabits = repository.pausedHabits.renderable
        let archivedHabits = repository.fetchArchivedHabits().renderable

        let allIds = (activeHabits + pausedHabits).map(\.id)
        let windows = repository.pauseWindowsByIds(allIds)
        let data = HabitPresentationProjector.buildData(
            records: facts,
            pauseWindowsByHabit: windows,
            dayEndMinutesByHabit: repository.dayEndMinutesByHabit(),
            now: projectionNow,
            calendar: calendar
        )

        todayRows = activeHabits.map { habit in
            HabitPresentationProjector.rowSnapshot(habit: habit, lifecycle: .active, data: data)
        }
        pausedRows = pausedHabits.map { habit in
            HabitPresentationProjector.rowSnapshot(habit: habit, lifecycle: .paused, data: data)
        }
        archivedRows = archivedHabits.map { habit in
            HabitPresentationProjector.rowSnapshot(habit: habit, lifecycle: .archived, data: data)
        }

        recordedTodayCount = todayRows.filter { $0.today.isRecorded }.count
        rebuildTodayLights()

        lastProjectionData = data
        needsReviewRebuild = true
        if selectedTab == .review {
            rebuildReviewOverviewNow()
        }

        recomputeFilteredRows()
        hasLoadedOnce = true
        isLoading = false
    }

    /// 仅在回顾页可见时才拉取回顾用习惯清单并计算月度回顾快照，避免打开「今天」页白做重算。
    private func rebuildReviewOverviewNow() {
        guard repository.isReady else { return }
        let reviewHabits = repository.fetchAllHabitsForReview().map { habit -> HabitReviewHabitInfo in
            let lifecycle: HabitLifecycle = habit.isArchived ? .archived : (habit.isPaused ? .paused : .active)
            return HabitReviewHabitInfo(habit: habit, lifecycle: lifecycle)
        }
        lastReviewHabits = reviewHabits
        needsReviewRebuild = false
        rebuildReviewOverview()
    }

    /// 重建页头「今日的灯」：好习惯一盏，顺序对齐今天页分节显示顺序
    /// （打卡主角 → 数值 → 每周每月；节内保持库内排序）。
    private func rebuildTodayLights() {
        todayLights = todayRows
            .enumerated()
            .filter { !$0.element.isBadHabit }
            .sorted {
                let rankA = HabitTodayLightOrder.sectionRank(kind: $0.element.kind,
                                                              frequency: $0.element.frequency)
                let rankB = HabitTodayLightOrder.sectionRank(kind: $1.element.kind,
                                                              frequency: $1.element.frequency)
                return rankA == rankB ? $0.offset < $1.offset : rankA < rankB
            }
            .map {
                HabitTodayLight(id: $0.element.id,
                                colorHex: $0.element.colorHex,
                                isLit: $0.element.today.isRecorded)
            }
    }

    /// 按当前 overviewMonth 与展示偏好重建整体快照（纯内存，无 fetch）。
    /// 投影材料尚未就绪时静默返回——refresh() 完成后会按当前月份构建。
    private func rebuildReviewOverview() {
        guard let data = lastProjectionData else { return }
        let settings = HabitStatsDisplaySettings.shared
        reviewOverview = HabitReviewProjector.overviewSnapshot(
            habits: lastReviewHabits,
            visibleIds: settings.effectiveStatsVisibleIds(),
            orderedIds: settings.orderedHabitIds,
            month: overviewMonth,
            data: data
        )
    }

    /// 切月重建（整体页与单习惯页共用模块级月份）
    func setOverviewMonth(_ month: Date) {
        let calendar = Calendar.current
        let day = calendar.date(from: calendar.dateComponents([.year, .month], from: month)) ?? month
        let current = calendar.date(from: calendar.dateComponents([.year, .month], from: Date())) ?? Date()
        guard day <= current else { return } // 未来月份不可选（§6.1）
        overviewMonth = day
        rebuildReviewOverview()
    }

    /// 「未记录」筛选：进入时固定本次可见集合（方案 §4.5——
    /// 本次成功后该行原位变成已记录；切筛选/离开再进/跨日才重算）
    private func recomputeFilteredRows() {
        switch todayFilter {
        case .all:
            unrecordedFilterIds = nil
            filteredTodayRows = todayRows
        case .unrecorded:
            // 进入筛选时固定「当时还没记录」的集合（方案 §4.5）：
            // 本次成功记录的行原位保留变成已记录，其余已记录行不再出现
            if unrecordedFilterIds == nil {
                unrecordedFilterIds = Set(todayRows.filter { !$0.today.isRecorded }.map(\.id))
            }
            let ids = unrecordedFilterIds ?? []
            filteredTodayRows = todayRows.filter { ids.contains($0.id) }
        }
    }

    /// 单习惯增量刷新：打卡/计数/撤销单条记录时只重算目标习惯快照，
    /// 避免全库拉取全部历史 HabitRecord 与文件夹/归档表阻塞点亮动效首帧。
    func refreshSingleHabit(_ habitId: UUID) {
        guard repository.isReady,
              let currentData = lastProjectionData,
              let habit = repository.findHabit(by: habitId),
              let rowIndex = todayRows.firstIndex(where: { $0.id == habitId }) else {
            refresh()
            return
        }
        let now = Date()
        // 跨日后全量重算，避免其他习惯的「今日」状态停在昨天
        guard currentData.calendar.isDate(now, inSameDayAs: currentData.now) else {
            refresh()
            return
        }
        let habitFacts: [HabitRecordFact]
        do {
            habitFacts = try repository.tryRecordFacts(for: habitId)
            reviewLoadFailed = false
        } catch {
            reviewLoadFailed = true
            return
        }

        incrementalRefreshCount += 1
        projectionNow = now
        let updatedData = currentData.updatingHabit(habitId, records: habitFacts, now: now)
        let updatedRow = HabitPresentationProjector.rowSnapshot(habit: habit, lifecycle: .active, data: updatedData)

        lastProjectionData = updatedData
        todayRows[rowIndex] = updatedRow
        recordedTodayCount = todayRows.filter { $0.today.isRecorded }.count
        if let lightIndex = todayLights.firstIndex(where: { $0.id == habitId }) {
            let oldLight = todayLights[lightIndex]
            let newLight = HabitTodayLight(id: oldLight.id, colorHex: updatedRow.colorHex, isLit: updatedRow.today.isRecorded)
            if oldLight != newLight {
                todayLights[lightIndex] = newLight
            }
        }
        if let filteredIndex = filteredTodayRows.firstIndex(where: { $0.id == habitId }) {
            filteredTodayRows[filteredIndex] = updatedRow
        }
        needsReviewRebuild = true
        if selectedTab == .review {
            rebuildReviewOverviewNow()
        }
    }

    // MARK: 记录动作

    /// 今天页/详情页的记录动作入口。结果驱动快照刷新与反馈时序。
    /// `deferCompletionHapticToLamp` 仅由习惯今天页的打卡入口传 true（见 §4.8）。
    @discardableResult
    func record(kind: HabitActionKind, habitId: UUID, note: String? = nil,
                deferCompletionHapticToLamp: Bool = false) async -> Bool {
        inlineError = nil
        isPerformingLocalRecordMutation = true
        let result = await coordinator.perform(kind, habitId: habitId, note: note,
                                               deferCompletionHapticToLamp: deferCompletionHapticToLamp)
        isPerformingLocalRecordMutation = false
        guard let result else {
            return false // 同习惯保存中：忽略重复提交
        }

        switch result {
        case .confirmed(let receipt):
            // 单习惯增量刷新：直接更新当前习惯行与页头灯，不再全库重扫阻塞点亮动效
            refreshSingleHabit(habitId)
            if let removed = receipt.removedNumericValue {
                let value = HabitPresentationProjector.formatValue(removed)
                let unit = todayRows.first(where: { $0.id == habitId })?.unit ?? ""
                HoloToastCenter.shared.show(String(localized: "已撤销上一笔 \(value) \(unit)"), type: .info)
            }
            warnIfOverLimit(receipt: receipt)
            announceMilestoneIfCrossed(habitId: habitId)
            return true

        case .unchanged(let reason):
            refresh()
            switch reason {
            case .alreadyRecorded:
                inlineError = InlineError(habitId: habitId,
                                          message: String(localized: "这一天已经记录过了"))
            case .nothingToUndo:
                inlineError = InlineError(habitId: habitId,
                                          message: String(localized: "今天没有可撤销的记录"))
            }

        case .requiresEntitlement(let action):
            pendingEntitlement = action

        case .invalidated(let reason):
            inlineError = InlineError(habitId: habitId, message: Self.invalidatedText(reason))

        case .failed(let message):
            inlineError = InlineError(habitId: habitId, message: message)
        }
        return false
    }

    /// 今天页拖拽排序落库（单一连续列表的感知顺序；
    /// 穿插合并保持暂停/归档/被筛选隐藏习惯的原位，见 HabitOrderMerge）
    func persistTodayOrder(_ orderedIds: [UUID], draggedId: UUID) {
        do {
            try repository.persistTodayOrder(orderedIds)
            refresh()
        } catch {
            // 落库失败：显示回滚到库内事实，提示挂在被拖的行
            refresh()
            inlineError = InlineError(
                habitId: draggedId,
                message: String(localized: "顺序保存没有成功，已恢复原顺序。请重试。")
            )
        }
    }

    /// 坏习惯本次记录后超上限 → 警告 toast（原撤销条警告态接续；撤销条 2026-10-17 东林拍板退役，
    /// 打卡可再点一次取消、计数有行内 −，记录本身无需专门撤销通道）
    private func warnIfOverLimit(receipt: HabitActionReceipt) {
        switch receipt.kind {
        case .addNumeric, .increment:
            break
        default:
            return
        }
        guard let row = todayRows.first(where: { $0.id == receipt.habitId }),
              row.isBadHabit, row.today.isOverLimit else { return }
        HoloToastCenter.shared.show(String(localized: "已超当日限额，请注意控制"), type: .warning)
    }

    /// 真实本次记录跨过里程碑阈值 → 一次性公告并标记已展示（方案 §9.4：
    /// 升级时不集中补播历史；撤销/重做不重复播放）
    private func announceMilestoneIfCrossed(habitId: UUID) {
        guard let row = todayRows.first(where: { $0.id == habitId }),
              let streak = row.streak,
              !row.isBadHabit else { return }
        let store = HabitMilestoneStore()
        let achieved = store.achievedMilestones(habitId: habitId, streak: streak, frequency: row.frequency)
        guard let milestone = achieved.last(where: { !store.isDisplayed($0) }) else { return }
        store.markDisplayed(milestone)
        inlineError = InlineError(habitId: habitId,
                                  message: String(localized: "达成里程碑：\(milestone.displayText)"))
    }

    // MARK: 文案

    static func invalidatedText(_ reason: HabitInvalidatedReason) -> String {
        switch reason {
        case .habitUnavailable: return String(localized: "这个习惯已不可用")
        case .invalidDate: return String(localized: "这个日期不能补录")
        case .beforeCreation: return String(localized: "习惯创建前的日期不能补录")
        case .futureDate: return String(localized: "未来日期不能补录")
        case .pausedDayNotMakeup: return String(localized: "暂停日不算漏签")
        case .habitPaused: return String(localized: "习惯已暂停，恢复后即可继续记录")
        case .typeNotSupported: return String(localized: "这个习惯不支持补录")
        case .invalidValue: return String(localized: "数值无效，请检查后重试")
        case .recordChanged: return String(localized: "这条记录已变化，请到详情确认")
        case .archivedNeedsUnarchive: return String(localized: "请先取消归档再记录")
        }
    }
}

// MARK: - 页头「今日的灯」

/// 页头「今日的灯」的一盏（审美七项 P1）：好习惯今天已记录 = 亮
nonisolated struct HabitTodayLight: Identifiable, Equatable {
    let id: UUID
    let colorHex: String
    let isLit: Bool
}

/// 「今日的灯」排序 = 今天页分节显示顺序（打卡主角 → 数值 → 每周每月；
/// 坏习惯不进灯，与今天页「想减少的事」节一致）
enum HabitTodayLightOrder {
    static func sectionRank(kind: HabitRowKind, frequency: HabitFrequency) -> Int {
        switch frequency {
        case .daily:
            return kind == .checkIn ? 0 : 1
        case .weekly, .monthly:
            return 2
        }
    }
}
