//
//  TaskExperienceComponents.swift
//  Holo
//
//  任务首页 V2 的行组件与快捷编辑弹层（方案 §4.4/§4.5/§6.3）：
//  行内只保留完成按钮、标题、截止信息与清单、更多入口；不依赖滑动/长按发现关键动作。
//

import SwiftUI

// MARK: - 任务行动作句柄（多视图共用）

/// 任务行动作句柄：多视图各 surface 共用同一套行回调（由 TaskExperienceView 组装）
struct TaskRowActionHandlers {
    let onToggleCompletion: (TaskRecordSnapshot) -> Void
    let onOpenDetail: (TaskRecordSnapshot) -> Void
    let onClassify: (TaskRecordSnapshot) -> Void
    let onChangeDue: (TaskRecordSnapshot) -> Void
    let onPlanRange: (TaskRecordSnapshot) -> Void
    let onToggleToday: (TaskRecordSnapshot) -> Void
    let onArchive: (TaskRecordSnapshot) -> Void
    let onDelete: (TaskRecordSnapshot) -> Void
    let onToggleCheckItem: (TaskRecordSnapshot, CheckItemSnapshot) -> Void
    let onAddCheckItem: (TaskRecordSnapshot, String) -> Bool
    /// 方案 A：长按菜单第一项 & 左滑快捷入口「对 Holo 说」
    var onVoiceAction: ((TaskRecordSnapshot) -> Void)? = nil
}

// MARK: - 任务行

enum TaskExperienceRowLayout {
    static let horizontalInset: CGFloat = 14
    /// 勾选圈靠左贴在 44pt 热区内，文字紧随（纸页化：圈与标题间视觉距约 26pt）
    static let gap: CGFloat = 4
    static let actionSide: CGFloat = 44
    /// 勾选圈直径与描边（纸页化：墨色细线圈）
    static let ringDiameter: CGFloat = 22
    static let ringLineWidth: CGFloat = 1.2
    static let textInset: CGFloat = horizontalInset + actionSide + gap
}

struct TaskExperienceRow: View {
    let member: TaskRecordSnapshot
    let calendar: Calendar
    let now: Date
    var isCompleting: Bool = false
    var isCompleted: Bool = false
    var isHistoryRow: Bool = false

    /// 是否已加入今日安排（长按菜单文案与动作状态化）
    var isInTodayPlan: Bool = false
    /// 行左右内边距：纸页列表（通栏发丝线、无卡）传 0，与分组头对齐
    var horizontalInset: CGFloat = TaskExperienceRowLayout.horizontalInset

    let onToggleCompletion: () -> Void
    let onOpenDetail: () -> Void
    let onClassify: () -> Void
    let onChangeDue: () -> Void
    let onPlanRange: () -> Void
    let onToggleToday: () -> Void
    let onArchive: () -> Void
    let onDelete: () -> Void
    let onToggleCheckItem: (CheckItemSnapshot) -> Void
    let onAddCheckItem: (String) -> Bool
    var onVoiceAction: (() -> Void)? = nil

    /// 展开态（点行就地展开子任务，无弹窗）；LazyVStack 里按行自身 id 保持
    @State private var isExpanded = false
    @State private var newStepTitle = ""
    @State private var stepSaveFailed = false
    @FocusState private var isNewStepFocused: Bool

    private var isOverdueRow: Bool {
        !member.completed && member.isOverdue(asOf: now, calendar: calendar)
    }

    private var showsChevron: Bool {
        !member.checkItems.isEmpty
    }

    var body: some View {
        HStack(alignment: .top, spacing: TaskExperienceRowLayout.gap) {
            // 进度环：点=完成/撤回整卡；弧=子任务进度（无子任务是细空环）
            Button(action: onToggleCompletion) {
                progressRing.frame(width: TaskExperienceRowLayout.actionSide, height: TaskExperienceRowLayout.actionSide, alignment: .topLeading)
                    .contentShape(Rectangle())
            }
                .buttonStyle(.plain)
                .accessibilityLabel(isCompleted ? String(localized: "取消完成\(member.title)") : String(localized: "完成\(member.title)"))
                .accessibilityIdentifier("task.completion.\(member.id.uuidString)")
                .accessibilityValue(Text(isCompleting ? "等待完成" : (isCompleted ? "已完成" : "未完成")))

            // 标题负责展开，子任务和输入框独立，避免 Button 内嵌 Button 吞掉操作。
            VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                Button {
                    guard !member.checkItems.isEmpty else {
                        onOpenDetail()
                        return
                    }
                    withAnimation(HoloAnimation.snappy) { isExpanded.toggle() }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        // 完成即划掉：墨线从左往右划过标题，划完文字淡为完成色（审美七项 P2）
                        HoloInkStrikeText(
                            text: member.title,
                            isStruck: isCompleting || isCompleted,
                            font: .system(.body),
                            activeColor: .holoToolText,
                            doneColor: .holoToolTextSecondary,
                            strikeColor: .holoToolText.opacity(0.75)
                        )
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        // 唯一辅助信息：历史行报完成时间；进行中报截止（今天橙/逾期红）
                        if let auxiliary = auxiliaryText {
                            Text(auxiliary.text)
                                .font(.caption)
                                .foregroundColor(auxiliary.color)
                        }

                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("task.row.\(member.id.uuidString)")
                if isExpanded { expandedContent }
            }

            if showsChevron {
                // 展开箭头是真按钮（真机实报「点不动」：初版只当装饰画，点了没反应）
                Button {
                    withAnimation(HoloAnimation.snappy) { isExpanded.toggle() }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(isExpanded ? .holoToolTextSecondary : .holoTextPlaceholder)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? String(localized: "收起子任务") : String(localized: "展开子任务"))
            }
        }
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .contextMenu { rowActions }
        .opacity(isCompleting ? 0.55 : 1)
    }

    // MARK: 进度环（「还有 N 步」的图形化继任者）

    private var progressRing: some View {
        let items = member.checkItems
        let fraction = items.isEmpty ? 0 : Double(items.filter(\.isChecked).count) / Double(items.count)
        return ZStack {
            Circle()
                .strokeBorder(Color.holoToolText.opacity(0.85), lineWidth: TaskExperienceRowLayout.ringLineWidth)
            if !items.isEmpty {
                // 至少留一粒起点弧：0 完成也能看出「这行有进度系统」
                Circle()
                    .trim(from: 0, to: max(fraction, 0.05))
                    .stroke(Color.holoToolText,
                            style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(HoloAnimation.snappy, value: fraction)
            }
            if isCompleting || isCompleted {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.holoToolText)
            }
        }
        .frame(width: TaskExperienceRowLayout.ringDiameter, height: TaskExperienceRowLayout.ringDiameter)
        .padding(.top, 11)
        .contentShape(Circle())
    }

    // MARK: 展开态：子任务就地勾选 + 加一步 + 注脚

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(member.checkItems) { item in
                Button {
                    onToggleCheckItem(item)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        ZStack {
                            Circle()
                                .strokeBorder(item.isChecked ? Color.holoToolTextSecondary : Color.holoTextPlaceholder,
                                              lineWidth: 1.5)
                                .frame(width: 17, height: 17)
                            if item.isChecked {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.holoBackground)
                            }
                        }
                        .frame(width: 17, height: 17)
                        .padding(.top, 1.5)
                        Text(item.title)
                            .holoText(.supporting)
                            .foregroundColor(item.isChecked ? .holoTextPlaceholder : .holoToolTextSecondary)
                            .strikethrough(item.isChecked, color: .holoTextPlaceholder)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("task.step.\(item.id.uuidString)")
                .accessibilityValue(Text(item.isChecked ? "已完成" : "未完成"))
            }

            // 加一步（行内输入，回车落库）
            HStack(spacing: 10) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.holoTextPlaceholder)
                TextField(String(localized: "加一步，回车保存"), text: $newStepTitle)
                    .holoText(.supporting)
                    .foregroundColor(.holoToolTextSecondary)
                    .focused($isNewStepFocused)
                    .submitLabel(.done)
                    .onSubmit(commitNewStep)
            }
            .padding(.top, 4)
            if stepSaveFailed {
                HoloInlineState(kind: .failure, message: String(localized: "这一步未保存，内容已保留，请重试。"),
                                actionTitle: String(localized: "重试"), action: commitNewStep)
            }

            // 注脚：清单名（收起态不上屏，展开态才出现）+ 详情入口
            HStack(spacing: 6) {
                Text(verbatim: String(localized: "清单：\(Self.listLabel(for: member))"))
                Text(verbatim: "·")
                Button(String(localized: "详情 ›")) { onOpenDetail() }
            }
            .font(.system(size: 11.5))
            .foregroundColor(.holoTextPlaceholder)
            .padding(.top, 8)
        }
        .padding(.top, 6)
    }

    private func commitNewStep() {
        let trimmed = newStepTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if onAddCheckItem(trimmed) {
            newStepTitle = ""
            stepSaveFailed = false
        } else {
            stepSaveFailed = true
        }
    }

    // MARK: 唯一辅助信息

    private var auxiliaryText: (text: String, color: Color)? {
        if isHistoryRow {
            if let completedAt = member.completedAt {
                return (String(localized: "完成于 ") + Self.historyTimeFormatter.string(from: completedAt),
                        .holoToolTextSecondary)
            }
            return nil
        }
        guard let due = member.effectiveDue(calendar: calendar) else { return nil }
        let natural = Self.formatNatural(due, member: member, calendar: calendar)
        if isOverdueRow {
            return (natural + String(localized: " · 已逾期"), .holoToolError)
        }
        // 今天到期用墨色（不再用品牌橙：一页的橙只留给主操作钮）
        if calendar.isDateInToday(due) {
            return (natural, .holoToolText)
        }
        return (natural, .holoToolTextSecondary)
    }

    /// 清单名（展开态注脚显示）
    static func listLabel(for member: TaskRecordSnapshot) -> String {
        if member.listID == nil { return String(localized: "收件箱") }
        return member.listAvailable ? (member.listName ?? String(localized: "未归属清单")) : String(localized: "未归属清单")
    }

    private static let historyTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("M月d日 HH:mm")
        return formatter
    }()

    private static let naturalMonthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("M月d日")
        return formatter
    }()

    private static let naturalTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    /// 自然语言截止（今天/明天/后天；具体时刻附时间，§4.4）
    static func formatNatural(_ due: Date, member: TaskRecordSnapshot, calendar: Calendar) -> String {
        let base: String
        if calendar.isDateInToday(due) {
            base = String(localized: "今天")
        } else if calendar.isDateInTomorrow(due) {
            base = String(localized: "明天")
        } else if calendar.isDate(due, inSameDayAs: calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: Date())) ?? due) {
            base = String(localized: "后天")
        } else {
            base = naturalMonthDayFormatter.string(from: due)
        }
        if member.isAllDay { return base }
        return base + " " + naturalTimeFormatter.string(from: due)
    }

    // MARK: 长按菜单（原「⋯」的继任者：低频操作收进长按，不占常驻视觉）

    @ViewBuilder
    private var rowActions: some View {
        if !isHistoryRow, let onVoiceAction {
            Button(action: onVoiceAction) {
                Label(String(localized: "对 Holo 说"), systemImage: "mic")
            }
            Divider()
        }
        Button {
            onOpenDetail()
        } label: {
            Label(String(localized: "打开详情"), systemImage: "doc.text")
        }
        Button(action: onClassify) {
            Label(String(localized: "调整轻重缓急"), systemImage: "square.grid.2x2")
        }
        Button(action: onChangeDue) {
            Label(String(localized: "修改截止日期"), systemImage: "calendar")
        }
        Button(action: onPlanRange) {
            Label(String(localized: member.hasValidPlannedRange ? "调整执行时段" : "安排执行时段"), systemImage: "clock")
        }
        Button(action: onToggleToday) {
            Label(
                isInTodayPlan ? String(localized: "放下今日安排") : String(localized: "加入今日安排"),
                systemImage: isInTodayPlan ? "moon.zzz" : "sun.max"
            )
        }
        Button(action: onArchive) {
            Label(String(localized: "归档"), systemImage: "archivebox")
        }
        Divider()
        Button(role: .destructive, action: onDelete) {
            Label(String(localized: "删除"), systemImage: "trash")
        }
    }
}

// MARK: - 截止快捷编辑（不改分类/时段/今日，§3.3）

struct TaskDueQuickEditSheet: View {
    @ObservedObject var repository: TodoRepository
    let snapshot: TaskRecordSnapshot
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var hasDue: Bool
    @State private var dueDate: Date
    @State private var isAllDay: Bool
    @State private var errorMessage: String?

    init(repository: TodoRepository, snapshot: TaskRecordSnapshot, onDone: @escaping () -> Void) {
        self.repository = repository
        self.snapshot = snapshot
        self.onDone = onDone
        _hasDue = State(initialValue: snapshot.dueDate != nil)
        _dueDate = State(initialValue: snapshot.dueDate ?? Date())
        _isAllDay = State(initialValue: snapshot.isAllDay)
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Toggle(String(localized: "设置截止"), isOn: $hasDue)
                    if hasDue {
                        Toggle(String(localized: "全天"), isOn: $isAllDay)
                        if isAllDay {
                            DatePicker(String(localized: "截止日期"), selection: $dueDate, displayedComponents: [.date])
                                .environment(\.locale, SeedLanguage.current.displayLocale)
                        } else {
                            DatePicker(String(localized: "截止时间"), selection: $dueDate)
                                .environment(\.locale, SeedLanguage.current.displayLocale)
                        }
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.holoCaption)
                            .foregroundColor(.holoToolError)
                    }
                }
                .listRowBackground(Color.holoToolSurface)
            }
            .holoFormSurface()
            .presentationBackground(Color.holoToolBackground)
            .navigationTitle(String(localized: "截止日期"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头
            .holoMacSheetHeader(String(localized: "截止日期")) {
                HoloMacSheetPrimaryButton(title: String(localized: "保存")) {
                    save()
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundColor(.holoToolTextSecondary) }
                    .accessibilityLabel(Text("关闭"))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存")) { save() }
                }
            }
            #endif
        }
        // Form 容器无法量自然高度，补全屏档避免开启截止或报错时半屏装不下
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard let task = repository.findTask(by: snapshot.id) else {
            dismiss()
            return
        }
        do {
            try repository.updateTask(
                task,
                dueDate: hasDue ? .set(isAllDay ? TaskAnalyticsPeriod.makeCalendar().startOfDay(for: dueDate) : dueDate) : .clear,
                isAllDay: hasDue ? isAllDay : false
            )
            dismiss()
            onDone()
        } catch {
            errorMessage = String(localized: "保存失败，请重试")
        }
    }
}

// MARK: - 计划时间弹层（多视图方案 §5.4：安排/调整/移除，失败保留草稿）

/// 计划时段编辑：标题「安排时间/调整计划时间」；顶部任务名与「截止保持为…」；
/// 非法输入保留并报错；冲突/晚于截止为非阻断提示；已有计划可移除；
/// 保存走 TaskPresentationActionCoordinator（失败限定字段恢复+草稿保留）。
struct TaskPlannedRangeQuickSheet: View {
    @ObservedObject var repository: TodoRepository
    let snapshot: TaskRecordSnapshot
    /// 新安排的默认日期（日历待安排入口传当前选中日，§5.3；nil=今天）
    var defaultDay: Date? = nil
    /// 从时间轴空档进入时预填的起始时间（优先于 defaultDay 默认刻度）
    var preferredStart: Date? = nil
    /// 保存成功回执（携带新计划日；调用方据此定位日历）
    var onApplied: ((Date?) -> Void)? = nil
    /// 旧兼容回调（成功后 reload）
    var onDone: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date
    @State private var errorMessage: String?
    @State private var unavailableMessage: String?
    @ObservedObject private var actionCoordinator = TaskPresentationActionCoordinator.shared

    private let calendar = TaskAnalyticsPeriod.makeCalendar()

    init(
        repository: TodoRepository,
        snapshot: TaskRecordSnapshot,
        defaultDay: Date? = nil,
        preferredStart: Date? = nil,
        onApplied: ((Date?) -> Void)? = nil,
        onDone: (() -> Void)? = nil
    ) {
        self.repository = repository
        self.snapshot = snapshot
        self.defaultDay = defaultDay
        self.preferredStart = preferredStart
        self.onApplied = onApplied
        self.onDone = onDone
        // 有现成计划默认原日期；有 preferredStart（空档排入）默认起一小时；否则走 defaultDay 默认时段
        if let preferredStart {
            let cal = TaskAnalyticsPeriod.makeCalendar()
            let dayEnd = PlannedRangeContract.dayEnd(from: preferredStart, calendar: cal)
            _start = State(initialValue: preferredStart)
            _end = State(initialValue: min(preferredStart.addingTimeInterval(3600), dayEnd))
        } else if snapshot.hasValidPlannedRange,
           let taskStart = repository.findTask(by: snapshot.id)?.plannedStart,
           let taskEnd = repository.findTask(by: snapshot.id)?.plannedEnd {
            _start = State(initialValue: taskStart)
            _end = State(initialValue: taskEnd)
        } else {
            let anchor = defaultDay ?? Date()
            let range = TaskPlannedTimeDefaults.defaultRange(on: anchor, from: Date(), calendar: TaskAnalyticsPeriod.makeCalendar())
            _start = State(initialValue: range.start)
            _end = State(initialValue: range.end)
        }
    }

    private var hasExistingPlan: Bool {
        snapshot.hasValidPlannedRange
    }

    /// 同日且结束晚于开始（§5.4；非法保留输入、字段下明确报错）
    private var isValid: Bool {
        TodoTask.isValidPlannedRange(start, end, calendar: calendar)
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        Text("\(snapshot.title)")
                            .font(.holoBody.weight(.medium))
                            .foregroundColor(.holoTextPrimary)
                        Text("此次只调整计划，截止时间保持为：\(dueSummary)")
                            .font(.holoCaption)
                            .foregroundColor(.holoTextSecondary)
                    }
                    Section {
                        DatePicker(String(localized: "计划日期"), selection: dateBinding, displayedComponents: [.date])
                            .environment(\.locale, SeedLanguage.current.displayLocale)
                        DatePicker(String(localized: "开始"), selection: $start, displayedComponents: [.hourAndMinute])
                            .environment(\.locale, SeedLanguage.current.displayLocale)
                        DatePicker(String(localized: "结束"), selection: $end, displayedComponents: [.hourAndMinute])
                            .environment(\.locale, SeedLanguage.current.displayLocale)
                        if !isValid {
                            Label(String(localized: "结束时间需晚于开始时间，且安排在同一天。"), systemImage: "exclamationmark.triangle")
                                .font(.holoCaption)
                                .foregroundColor(.holoToolError)
                        }
                        if let unavailableMessage {
                            Label(unavailableMessage, systemImage: "exclamationmark.triangle")
                                .font(.holoCaption)
                                .foregroundColor(.holoToolError)
                        }
                    }
                    if let warning = warningsText {
                        Section {
                            Text(warning)
                                .font(.holoCaption)
                                .foregroundColor(.holoTextSecondary)
                        }
                    }
                    if let errorMessage {
                        Section {
                            Label(errorMessage, systemImage: "exclamationmark.triangle")
                                .font(.holoCaption)
                                .foregroundColor(.holoToolError)
                        }
                    }
                    if hasExistingPlan {
                        Section {
                            Button(role: .destructive, action: clearPlan) {
                                Text("移除计划时间")
                            }
                        }
                    }
                }
                .listRowBackground(Color.holoToolSurface)
            }
            .holoFormSurface()
            .presentationBackground(Color.holoToolBackground)
            .navigationTitle(hasExistingPlan ? String(localized: "调整计划时间") : String(localized: "安排时间"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头
            .holoMacSheetHeader(hasExistingPlan ? String(localized: "调整计划时间") : String(localized: "安排时间")) {
                HoloMacSheetPrimaryButton(title: String(localized: "保存"), isEnabled: isValid) {
                    save()
                }
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundColor(.holoToolTextSecondary) }
                    .accessibilityLabel(Text("关闭"))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "保存")) { save() }
                        .disabled(!isValid)
                }
            }
            #endif
        }
        .presentationDetents([.medium, .large])
    }

    /// 日期改变时把起止跟随到同一天（默认时段），避免日期与时刻跨日错位
    private var dateBinding: Binding<Date> {
        Binding(
            get: { calendar.startOfDay(for: start) },
            set: { newDay in
                let oldDay = calendar.startOfDay(for: start)
                guard !calendar.isDate(newDay, inSameDayAs: oldDay) else { return }
                let hour = calendar.component(.hour, from: start)
                let minute = calendar.component(.minute, from: start)
                let newStart = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: newDay) ?? newDay
                let newEnd = calendar.date(bySettingHour: calendar.component(.hour, from: end),
                                           minute: calendar.component(.minute, from: end),
                                           second: 0, of: newDay) ?? newDay
                start = newStart
                end = newEnd
            }
        )
    }

    private static let dueDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("M月d日")
        return formatter
    }()

    private static let dueDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.setLocalizedDateFormatFromTemplate("M月d日 HH:mm")
        return formatter
    }()

    private var dueSummary: String {
        guard let due = snapshot.effectiveDue(calendar: calendar) else {
            return String(localized: "未设截止")
        }
        let formatter = snapshot.isAllDay ? Self.dueDayFormatter : Self.dueDateTimeFormatter
        return formatter.string(from: due)
    }

    /// 非阻断提示：与 n 项任务时间重叠 / 计划晚于截止（§5.4）
    private var warningsText: String? {
        var warnings: [String] = []
        let overlaps = overlappingTaskCount()
        if overlaps > 0 {
            warnings.append(String(localized: "与\(overlaps)项任务时间重叠"))
        }
        if let due = snapshot.effectiveDue(calendar: calendar), end > due {
            warnings.append(String(localized: "计划晚于截止，截止时间不会改变"))
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: "\n")
    }

    private func overlappingTaskCount() -> Int {
        // 与当日已有计划时段相交的其他任务数（读快照投影口径）
        guard let all = try? TaskSnapshotReader.readAllSnapshots(in: repository.context) else { return 0 }
        var count = 0
        for other in all {
            guard other.id != snapshot.id,
                  other.hasValidPlannedRange,
                  let otherStart = other.plannedStart,
                  let otherEnd = other.plannedEnd,
                  otherStart < end, otherEnd > start else { continue }
            count += 1
        }
        return count
    }

    private func save() {
        guard isValid else { return }
        errorMessage = nil
        unavailableMessage = nil
        switch actionCoordinator.commitPlannedRange(
            taskID: snapshot.id,
            update: .set(start: start, end: end),
            repository: repository
        ) {
        case .applied:
            dismiss()
            let plannedDay = calendar.startOfDay(for: start)
            onApplied?(plannedDay)
            onDone?()
        case .noOp:
            dismiss()
        case .taskUnavailable:
            unavailableMessage = String(localized: "任务已发生变化，请关闭后重新查看。")
        case .saveFailed:
            // 草稿保留在弹层，字段已恢复原值（不显示成功提示，§5.4）
            errorMessage = String(localized: "暂时未能保存，修改仍保留在这里，请重试。")
        }
    }

    private func clearPlan() {
        errorMessage = nil
        unavailableMessage = nil
        switch actionCoordinator.commitPlannedRange(
            taskID: snapshot.id,
            update: .clear,
            repository: repository
        ) {
        case .applied:
            dismiss()
            onApplied?(nil)
            onDone?()
        case .noOp, .taskUnavailable:
            dismiss()
        case .saveFailed:
            errorMessage = String(localized: "暂时未能保存，请重试。")
        }
    }
}

// MARK: - 搜索（全部未删除任务，含已完成和归档，§4.5）

struct TaskExperienceSearchView: View {
    @ObservedObject var model: TaskExperienceViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var keyword = ""

    private struct SearchItem: Identifiable {
        let snapshot: TaskRecordSnapshot
        var id: UUID { snapshot.id }
    }

    private var results: [TaskRecordSnapshot] {
        model.searchResults(keyword: keyword)
    }

    var body: some View {
        NavigationStack {
            Group {
                if keyword.trimmingCharacters(in: .whitespaces).isEmpty {
                    VStack(spacing: HoloSpacing.md) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 34, weight: .light))
                            .foregroundColor(.holoTextPlaceholder)
                        Text("搜索全部任务")
                            .font(.holoBody)
                            .foregroundColor(.holoToolTextSecondary)
                        Text("包含已完成和归档任务")
                            .font(.holoCaption)
                            .foregroundColor(.holoTextPlaceholder)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if results.isEmpty {
                    // 零结果显示查询词与清除入口（§4.5）
                    VStack(spacing: HoloSpacing.md) {
                        Text("没有找到「\(keyword)」相关任务")
                            .font(.holoBody)
                            .foregroundColor(.holoToolTextSecondary)
                        Button(String(localized: "清除搜索")) {
                            keyword = ""
                        }
                        .font(.holoCaption)
                        .foregroundColor(.holoPrimary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(results) { snapshot in
                        searchRow(snapshot)
                            .listRowBackground(Color.holoToolSurface)
                    }
                    .holoFormSurface()
                }
            }
            .background(Color.holoToolBackground.ignoresSafeArea())
            .presentationBackground(Color.holoToolBackground)
            .navigationTitle(String(localized: "搜索任务"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            // Mac：纸本弹层头；窗口工具栏隐藏后 .searchable 无处安放，搜索框放弹层头右侧
            .holoMacSheetHeader(String(localized: "搜索任务")) {
                macSearchField
            }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundColor(.holoToolTextSecondary) }
                    .accessibilityLabel(Text("关闭"))
                }
            }
            #endif
        }
        #if canImport(UIKit)
        .searchable(
            text: $keyword,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: String(localized: "标题、描述、清单名")
        )
        #else
        .searchable(
            text: $keyword,
            prompt: String(localized: "标题、描述、清单名")
        )
        #endif
        .holoEdgeSwipeBack { dismiss() }
    }

    #if os(macOS)
    /// Mac 弹层头内的紧凑搜索框（替代被隐藏工具栏吞掉的 .searchable）
    private var macSearchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.holoToolTextSecondary)
            TextField(String(localized: "标题、描述、清单名"), text: $keyword)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundColor(.holoToolText)
            if !keyword.isEmpty {
                Button {
                    keyword = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.holoToolTextSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "清除搜索"))
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 200, height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.holoToolInset)
        )
    }
    #endif

    @ViewBuilder
    private func searchRow(_ snapshot: TaskRecordSnapshot) -> some View {
        let task = repositoryTask(snapshot.id)
        if let task {
            Button {
                // 搜索不修改首页范围（§4.5）：直接进详情
                dismiss()
                Task { @MainActor in
                    NotificationCenter.default.post(
                        name: .taskExperienceOpenDetail,
                        object: task.id
                    )
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(snapshot.title)
                            .font(.holoBody)
                            .foregroundColor(.holoTextPrimary)
                            .lineLimit(2)
                            .strikethrough(snapshot.completed, color: .holoTextPlaceholder)
                        Spacer()
                        statusBadge(snapshot)
                    }
                    Text(statusDescription(snapshot))
                        .font(.holoCaption)
                        .foregroundColor(.holoToolTextSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func repositoryTask(_ id: UUID) -> TodoTask? {
        model.repositoryTask(id)
    }

    @ViewBuilder
    private func statusBadge(_ snapshot: TaskRecordSnapshot) -> some View {
        if snapshot.archived {
            Text("已归档")
                .font(.holoTinyLabel)
                .foregroundColor(.holoToolTextSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.holoBorder))
        } else if snapshot.completed {
            Text("已完成")
                .font(.holoTinyLabel)
                .foregroundColor(.holoSuccess)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.holoSuccess.opacity(0.12)))
        } else {
            Text(snapshot.quadrant(now: Date(), calendar: model.calendar).displayTitle)
                .font(.holoTinyLabel)
                .foregroundColor(snapshot.quadrant(now: Date(), calendar: model.calendar).tintColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(snapshot.quadrant(now: Date(), calendar: model.calendar).backgroundColor))
        }
    }

    private func statusDescription(_ snapshot: TaskRecordSnapshot) -> String {
        var parts: [String] = []
        if let note = snapshot.note, !note.isEmpty {
            parts.append(String(note.prefix(30)))
        }
        parts.append(snapshot.listID == nil ? String(localized: "收件箱") : (snapshot.listName ?? String(localized: "未归属清单")))
        return parts.joined(separator: " · ")
    }
}
