//
//  TaskCardView.swift
//  Holo
//
//  任务卡片 —— 清单色条身份 + 时间语义胶囊 + 子任务迷你进度
//  卡片解剖（原型 §04）：色条=谁的事 / 右上胶囊=什么时候 / 勾选圈=做没做 / 小胶囊=多急
//

import SwiftUI
import os

/// 缓存的日期格式器：列表滚动时每卡每次 body 求值都新建 DateFormatter 是持续 CPU 尖峰（体检 R0-3）
private enum TaskCardFormatters {
    static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    static let monthDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M/d"
        return f
    }()

    static let dueDate: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()
}

struct TaskCardView: View {
    let task: TodoTask
    @ObservedObject var repository: TodoRepository
    var onNavigate: (() -> Void)?
    var isCompleting: Bool = false
    /// 完成切换回调：子任务全勾触发父任务完成时带出触发子任务快照（勾选前状态），
    /// 由外层转发给 HoloTaskCompletionCoordinator 做撤回恢复；主动点完成圈时为 nil
    var onToggleCompletion: ((_ trigger: (checkItemID: UUID, wasChecked: Bool)?) -> Void)?
    /// 点击纪念日来源徽章时跳转
    var onNavigateToAnniversary: ((UUID) -> Void)?
    /// 点击时间胶囊弹出延期面板（nil = 胶囊不可点，如重复任务/未安排任务）
    var onPostpone: (() -> Void)?
    /// 右键菜单扩展项（2026-10-28 Mac 任务工作台接入；nil = 菜单不显示该项，
    /// iOS 调用点不传，行为零变化）
    var onMoveToList: (() -> Void)?
    var onArchive: (() -> Void)?
    var onCopyTitle: (() -> Void)?
    var onDelete: (() -> Void)?
    /// 右键「移到象限」子菜单（2026-10-30 Mac 四象限看板接入；
    /// currentQuadrant = nil = 菜单不显示，iOS 调用点不传，行为零变化）
    var currentQuadrant: TaskQuadrant?
    var onMoveToQuadrant: ((TaskQuadrant) -> Void)?
    /// 是否展开检查清单
    @State private var isChecklistExpanded = false

    /// 检查清单项（排序后）
    private var checkItems: [CheckItem] {
        let items = task.checkItems?.allObjects as? [CheckItem] ?? []
        return items.sorted { $0.order < $1.order }
    }

    /// 是否有检查清单
    private var hasChecklist: Bool {
        !checkItems.isEmpty
    }

    /// 显示的子任务（最多5项，展开后显示全部）
    private var displayedCheckItems: [CheckItem] {
        if isChecklistExpanded {
            return checkItems
        } else {
            return Array(checkItems.prefix(5))
        }
    }

    /// 是否需要显示"更多"指示
    private var shouldShowMoreIndicator: Bool {
        checkItems.count > 5 && !isChecklistExpanded
    }

    /// 清单色（左侧色条身份；无清单不显示）
    private var listStripeColor: Color? {
        guard let list = task.list else { return nil }
        return Color(hex: list.color ?? "#007AFF")
    }

    private static let logger = Logger(subsystem: "com.holo.app", category: "TaskCardView")

    /// 显示完成态（task 已完成 或 正在完成中）
    private var showsCompleted: Bool {
        task.completed || isCompleting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 主内容行
            HStack(alignment: .top, spacing: 11) {
                // 完成状态切换按钮（撤回窗口内再点一下 = 撤回，误触后不用去找底部按钮）
                Button(action: toggleCompletion) {
                    Image(systemName: showsCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(showsCompleted ? .holoPrimary : .holoToolTextSecondary)
                        .symbolEffect(.bounce, value: showsCompleted)
                        // 固定网格宽：子任务勾选框按此宽居中对齐，保证上下文字同线
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)

                // 任务内容
                VStack(alignment: .leading, spacing: 4) {
                    // 标题 + 右上时间胶囊
                    HStack(alignment: .top, spacing: 8) {
                        // 完成即划掉：墨线从左往右划过标题，划完文字淡为完成色（审美七项 P2）
                        HoloInkStrikeText(
                            text: task.title,
                            isStruck: showsCompleted,
                            font: .system(size: 15, weight: .semibold),
                            activeColor: .holoTextPrimary,
                            doneColor: .holoTextSecondary,
                            strikeColor: .holoToolText.opacity(0.75)
                        )
                        .lineLimit(2)

                        Spacer(minLength: 6)

                        duePill
                            .onTapGestureIf(onPostpone != nil) {
                                // 子视图手势优先于整卡 onTap；胶囊=什么时候，点它=改什么时候。
                                // 不支持改期（重复/已完成/搜索结果）时不挂手势，让点击落到整卡。
                                onPostpone?()
                            }
                    }

                    // 描述（截断展示，默认 1 行）
                    if let desc = task.desc, !desc.isEmpty {
                        Text(desc)
                            .font(.holoCaption)
                            .foregroundColor(.holoTextSecondary)
                            .lineLimit(1)
                    }

                    // 任务元信息（远期日期 / 优先级 / 重复 / 清单 / 纪念日来源 / 目标）
                    HStack(spacing: 8) {
                        // 计划时间段（时间块）：今天用纯时刻，非今天带日期前缀
                        if !showsCompleted, task.hasPlannedTimeRange,
                           let rangeText = plannedRangeText(task) {
                            Label(rangeText, systemImage: "hourglass")
                                .font(.holoTinyLabel)
                                .foregroundColor(.holoPrimary)
                        }

                        // 截止日期：仅远期任务在 meta 行显示（今天/明天/过期已由右上胶囊承载）
                        if !showsCompleted, let dueDate = task.dueDate,
                           !task.isOverdue, !task.isDueToday, !task.isDueTomorrow {
                            Label(
                                formatDueDate(dueDate),
                                systemImage: "clock"
                            )
                            .font(.holoTinyLabel)
                            .foregroundColor(.holoTextSecondary)
                        }

                        // 优先级（仅紧急/高，小色胶囊）
                        if task.taskPriority == .urgent {
                            priorityTag(text: String(localized: "紧急"), color: .holoError)
                        } else if task.taskPriority == .high {
                            priorityTag(text: String(localized: "高"), color: Color(red: 0.96, green: 0.62, blue: 0.05))
                        }

                        // 延期痕迹：允许拖延，但让拖延可见（延期 ≥1 次才出现）
                        if !showsCompleted, task.postponedCount > 0 {
                            Label("已延期 \(task.postponedCount) 次", systemImage: "clock.arrow.circlepath")
                                .font(.holoTinyLabel)
                                .foregroundColor(.holoTextSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.holoBorder.opacity(0.6)))
                        }

                        // 重复任务标识
                        if task.repeatRule != nil {
                            Image(systemName: "repeat")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.holoPrimary)
                        }

                        // 纪念日来源徽章
                        if let anniversaryId = task.sourceAnniversaryId {
                            anniversarySourceBadge(anniversaryId)
                        }

                        // 清单名称
                        if let list = task.list {
                            Text(list.name)
                                .font(.holoTinyLabel)
                                .foregroundColor(.holoTextSecondary)
                                .lineLimit(1)
                        }

                        // 目标归属
                        if let goal = task.goal {
                            GoalBadge(goal: goal)
                        }
                    }
                }
            }
            .padding(HoloSpacing.md)

            // 检查清单平铺展示
            if hasChecklist {
                Divider()
                    .padding(.horizontal, HoloSpacing.md)

                VStack(alignment: .leading, spacing: HoloSpacing.xs) {
                    ForEach(displayedCheckItems.renderable, id: \.id) { item in
                        // 勾选框挂主行完成圈同宽网格（22+11），子任务文字与主行标题同一条左缘线
                        HStack(spacing: 11) {
                            Button {
                                toggleCheckItem(item)
                            } label: {
                                Image(systemName: item.isChecked ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(item.isChecked ? .holoPrimary : .holoTextSecondary.opacity(0.5))
                                    .frame(width: 22, height: 22)
                            }
                            .buttonStyle(.plain)

                            Text(item.title)
                                .font(.holoCaption)
                                .foregroundColor(item.isChecked ? .holoTextSecondary : .holoTextPrimary)
                                .strikethrough(item.isChecked, color: .holoTextSecondary)

                            Spacer()
                        }
                    }

                    // 子任务进度：只保留「已完成 X/Y 项」辅助文字，去掉迷你进度条
                    // （动效融合定稿 §5：移去重复表达完成比例的迷你条；文字不能盖过具体步骤）
                    let completedCount = checkItems.filter(\.isChecked).count
                    let showsProgressText = completedCount > 0 && completedCount < checkItems.count
                    if showsProgressText || checkItems.count > 5 {
                        HStack(spacing: 8) {
                            if showsProgressText {
                                Text(String(localized: "已完成 \(completedCount)/\(checkItems.count) 项"))
                                    .font(.holoTinyLabel)
                                    .foregroundColor(.holoTextSecondary)
                            }

                            // 更多项指示 / 展开按钮
                            if checkItems.count > 5 {
                                Button {
                                    withAnimation(HoloAnimation.standard) {
                                        isChecklistExpanded.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: isChecklistExpanded ? "chevron.up" : "ellipsis")
                                            .font(.system(size: 12, weight: .medium))
                                        Text(isChecklistExpanded ? String(localized: "收起") : String(localized: "还有 \(checkItems.count - 5) 项"))
                                            .font(.holoTinyLabel)
                                    }
                                    .foregroundColor(.holoPrimary)
                                }
                                .buttonStyle(HoloPressStyle())
                                .fixedSize()
                            } else {
                                Spacer(minLength: 0)
                            }
                        }
                        // 与子任务文字同一条左缘线（22pt 圈网格 + 11 间距）
                        .padding(.leading, 33)
                        .padding(.top, HoloSpacing.xs)
                    }
                }
                .padding(.horizontal, HoloSpacing.md)
                .padding(.vertical, HoloSpacing.sm)
            }
        }
        // 任务卡始终使用 Holo 共同骨架；完成仪式只出现在瞬时回执中。
        .holoCard()
        // 左侧清单色条：一眼区分归属（无清单任务无色条）
        .overlay(alignment: .leading) {
            if let stripe = listStripeColor {
                RoundedRectangle(cornerRadius: 2)
                    .fill(stripe)
                    .frame(width: 3.5)
                    .padding(.vertical, 12)
            }
        }
        // 整卡热区：留白、元信息、子任务平铺区点按均可进入任务页；
        // 完成圈 / 子任务勾选 / 纪念日徽章等子视图交互优先消费，不触发跳转。
        // 未接线（onNavigate 为 nil，如搜索结果页）时整组不挂手势，点击穿透到
        // 父级——挂了手势又在 action 里判空 = 吞点击的死区（ConditionalGestureModifiers）
        .contentShapeIf(onNavigate != nil, shape: Rectangle())
        .holoHover()
        .onTapGestureIf(onNavigate != nil) {
            onNavigate?()
        }
        // 通宵冲刺 E 轮：右键/长按菜单与行内既有操作同语义（指针用户不依赖左滑）
        .contextMenu {
            Button {
                toggleCompletion()
            } label: {
                Label(showsCompleted ? "标记为未完成" : "标记为完成",
                      systemImage: showsCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle")
            }
            if let onPostpone = onPostpone {
                Button {
                    onPostpone()
                } label: {
                    Label("延期", systemImage: "calendar.badge.clock")
                }
            }
            if let onMoveToList = onMoveToList {
                Button {
                    onMoveToList()
                } label: {
                    Label("移动到清单", systemImage: "tray.and.arrow.down")
                }
            }
            if let onMoveToQuadrant = onMoveToQuadrant, let currentQuadrant {
                Menu {
                    ForEach(TaskQuadrant.overviewOrder, id: \.self) { target in
                        Button {
                            onMoveToQuadrant(target)
                        } label: {
                            if target == currentQuadrant {
                                Label(target.displayTitle, systemImage: "checkmark")
                            } else {
                                Text(target.displayTitle)
                            }
                        }
                        .disabled(target == currentQuadrant)
                    }
                } label: {
                    Label("移到象限", systemImage: "square.grid.2x2")
                }
            }
            if onArchive != nil || onCopyTitle != nil || onDelete != nil {
                Divider()
            }
            if let onCopyTitle = onCopyTitle {
                Button {
                    onCopyTitle()
                } label: {
                    Label("复制标题", systemImage: "doc.on.doc")
                }
            }
            if let onArchive = onArchive {
                Button {
                    onArchive()
                } label: {
                    Label("归档", systemImage: "archivebox")
                }
            }
            if let onDelete = onDelete {
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("删除任务", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - 时间语义胶囊

    /// 右上角时间胶囊：已完成绿 / 过期红 / 今天橙 / 明天蓝；远期任务不戴胶囊（降噪音，meta 行给日期）
    @ViewBuilder
    private var duePill: some View {
        if showsCompleted {
            pill(text: completedText, bg: Color.holoSuccess.opacity(0.10), fg: .holoSuccess)
        } else if task.isOverdue {
            pill(text: overdueText, bg: Color.holoError.opacity(0.09), fg: .holoError)
        } else if task.isDueToday {
            pill(text: nearText(prefix: String(localized: "今天")), bg: Color.holoPrimary.opacity(0.12), fg: .holoChart2)
        } else if task.isDueTomorrow {
            pill(text: nearText(prefix: String(localized: "明天")),
                 bg: Color.holoFollowUpTint.opacity(0.12),
                 fg: .holoFollowUpTint)
        }
    }

    private func pill(text: String, bg: Color, fg: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .bold))
            .foregroundColor(fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 7).fill(bg))
            .fixedSize()
    }

    /// 完成/进行完成中：绿胶囊（有完成时刻则带上）
    private var completedText: String {
        guard !isCompleting, let completedAt = task.completedAt else { return String(localized: "已完成") }
        return String(localized: "已完成 \(TaskCardFormatters.time.string(from: completedAt))")
    }

    /// 过期文案：过期 N 天（当天内过期只写「过期」）
    private var overdueText: String {
        guard let due = task.dueDate else { return String(localized: "过期") }
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: due),
            to: calendar.startOfDay(for: Date())
        ).day ?? 0
        return days > 0 ? String(localized: "过期 \(days) 天") : String(localized: "过期")
    }

    /// 今天/明天胶囊文案（全天任务不带时刻）
    private func nearText(prefix: String) -> String {
        guard let due = task.dueDate, !task.isAllDay else { return prefix }
        return "\(prefix) \(TaskCardFormatters.time.string(from: due))"
    }

    /// 计划时间段徽章文案：今天「10:00–12:00」，非今天「8/30 10:00–12:00」；字段不完整返回 nil 不显示
    private func plannedRangeText(_ task: TodoTask) -> String? {
        guard let start = task.plannedStart, let end = task.plannedEnd else { return nil }
        let range = "\(TaskCardFormatters.time.string(from: start))–\(TaskCardFormatters.time.string(from: end))"
        if Calendar.current.isDateInToday(start) {
            return range
        }
        return "\(TaskCardFormatters.monthDay.string(from: start)) \(range)"
    }

    // MARK: - 优先级小胶囊

    private func priorityTag(text: String, color: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: "flag.fill")
                .font(.system(size: 7.5, weight: .bold))
            Text(text)
                .font(.system(size: 10.5, weight: .bold))
        }
        .foregroundColor(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(RoundedRectangle(cornerRadius: 5).fill(color.opacity(0.10)))
        .fixedSize()
    }

    // MARK: - Helpers

    private func formatDueDate(_ date: Date) -> String {
        if task.isDueToday {
            return String(localized: "今天")
        } else if task.isDueTomorrow {
            return String(localized: "明天")
        } else if task.isOverdue {
            return String(localized: "已过期")
        } else {
            return TaskCardFormatters.dueDate.string(from: date)
        }
    }

    // MARK: - 纪念日来源徽章

    /// 纪念日自动生成的任务，在元信息行显示来源徽章。
    /// 点击直达纪念日详情，形成串联闭环；未接线（onNavigateToAnniversary 为 nil）
    /// 时不挂手势，让点击落到整卡打开任务详情。
    @ViewBuilder
    private func anniversarySourceBadge(_ anniversaryId: UUID) -> some View {
        if let anniversary = AnniversaryRepository.shared.anniversary(by: anniversaryId) {
            let anniversaryColor = HoloEntityPalette.resolvedTypedEntityColor(
                hex: anniversary.color,
                defaultHex: anniversary.anniversaryType.defaultColor,
                legacyDefaultHex: anniversary.anniversaryType.legacyDefaultColor
            )
            HStack(spacing: 3) {
                Image(systemName: anniversary.icon)
                    .font(.system(size: 10, weight: .medium))
                Text(anniversary.title)
                    .lineLimit(1)
            }
            .font(.holoTinyLabel)
            .foregroundColor(anniversaryColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(anniversaryColor.opacity(0.12))
            .clipShape(Capsule())
            .onTapGestureIf(onNavigateToAnniversary != nil) {
                HapticManager.selection()
                onNavigateToAnniversary?(anniversaryId)
            }
        } else {
            Label("纪念日", systemImage: "heart.text.square")
                .font(.holoTinyLabel)
                .foregroundColor(.holoTextSecondary)
        }
    }

    private func toggleCompletion() {
        // 优先使用回调（TaskListView 会在回调中区分完成/取消完成/撤回）
        if let onToggleCompletion = onToggleCompletion {
            onToggleCompletion(nil)
            return
        }

        // 兼容搜索页等不使用撤回的场景
        let wasCompleted = task.completed
        do {
            if task.repeatRule != nil && !task.completed {
                _ = try repository.completeRepeatingTask(task)
            } else {
                try repository.toggleTaskCompletion(task)
            }
            if wasCompleted {
                HapticManager.medium()
            } else {
                HapticManager.taskCompletion()
            }
        } catch {
            Self.logger.error("切换任务状态失败: \(error.localizedDescription)")
        }
    }

    private func toggleCheckItem(_ item: CheckItem) {
        do {
            // 勾选前先取旧值：它是「触发父任务完成」的撤回恢复依据
            let wasChecked = item.isChecked
            try repository.toggleCheckItem(item)

            // 所有子项完成 → 通过 onToggleCompletion 走撤回流程自动完成父任务
            // 有子项未完成且父任务已完成/完成中 → 同样走回调取消或撤回
            //（2026-10-11 拆开瘦身：等待项 = 未勾，天然不触发完成，无需特判）
            let items = checkItems
            guard !items.isEmpty else { return }

            let allChecked = items.allSatisfy(\.isChecked)
            if allChecked && !task.completed && !isCompleting {
                onToggleCompletion?((checkItemID: item.id, wasChecked: wasChecked))
            } else if !allChecked && (task.completed || isCompleting) {
                onToggleCompletion?(nil)
            }
        } catch {
            Self.logger.error("切换子任务状态失败: \(error.localizedDescription)")
        }
    }
}
