//
//  TaskPaperDayTimelineView.swift
//  Holo
//
//  R4 纸感单日时间轴（减负版）：
//  - 去掉冗余结论句、截止区（外层已收成按需「全天」折叠条）与大面积虚线空档；
//  - 左侧 2pt 竖条任务块（下一件朱砂），右侧直接放勾选圈完成；
//  - 空白小时点按回调 onTapEmptyHour(hour)，由宿主弹出安排抽屉；
//  - 朱砂现在线（1pt + 7pt 圆点 + 现在 HH:mm）。
//

import SwiftUI

struct TaskPaperDayTimelineView: View {
    let projection: TaskCalendarProjection.DayProjection
    @ObservedObject var model: TaskExperienceViewModel
    @ObservedObject var session: TaskPresentationSession

    let calendar: Calendar
    let actions: TaskRowActionHandlers
    let repository: TodoRepository
    let onOpenDetail: (UUID) -> Void
    let onTapEmptyHour: (Int) -> Void
    /// 当天只有重复任务的后续期（画在外层「全天」条里）时为 true：时间轴本身是空的，
    /// 但不能说「这一天还很安静」
    var hasUpcomingOccurrences: Bool = false

    @State private var conflictGroup: [TaskRecordSnapshot]?
    @ObservedObject private var completionCoordinator = HoloTaskCompletionCoordinator.shared

    private struct ConflictGroupItem: Identifiable {
        let id = UUID()
        let members: [TaskRecordSnapshot]
    }

    private let hourHeight: CGFloat = 60
    private let timeColumnWidth: CGFloat = 40
    private let leadingInset: CGFloat = 44
    private let minBlockHeight: CGFloat = 44

    private var paperBlocks: [TaskPaperTimelineBlock] {
        projection.plannedMembers.compactMap { member in
            guard let start = member.plannedStart, let end = member.plannedEnd else { return nil }
            let isDone = member.completed || model.isCompletionInFlight(member.id)
            return TaskPaperTimelineBlock(
                id: member.id,
                title: member.title,
                start: start,
                end: end,
                isCompleted: isDone
            )
        }
    }

    private var layoutBlocks: [TaskTimelineLayout.Block] {
        projection.plannedMembers.compactMap { member in
            guard let start = member.plannedStart, let end = member.plannedEnd else { return nil }
            return TaskTimelineLayout.Block(id: member.id, start: start, end: end)
        }
    }

    private var nextBlockID: UUID? {
        guard session.isTodaySelected else { return nil }
        return TaskPaperTimelineLogic.nextBlockID(blocks: paperBlocks, now: model.now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if projection.plannedMembers.isEmpty && projection.dueOnlyMembers.isEmpty && !hasUpcomingOccurrences {
                VStack(spacing: 6) {
                    Text(String(localized: "这一天还很安静。"))
                        .font(.holoEditorialSerifFixed(size: 18))
                        .foregroundStyle(Color.holoInkSoft)
                    Text(String(localized: "点任意空白时段，或右下角 + 安排一件事。"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.holoInkSoft)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
                .padding(.bottom, 12)
            }

            timelineGrid
        }
        .sheet(item: Binding(
            get: { conflictGroup.map { ConflictGroupItem(members: $0) } },
            set: { conflictGroup = $0?.members }
        )) { item in
            TaskPresentationListSheet(
                title: String(localized: "重叠安排"),
                members: item.members,
                model: model,
                actions: actions,
                onUndoCompletion: {
                    completionCoordinator.undo(in: repository)
                    HapticManager.light()
                },
                footnote: String(localized: "同一时间安排了多项任务，点击查看各自详情。")
            )
        }
    }

    // MARK: - 24 小时时间轴本体

    private var timelineGrid: some View {
        GeometryReader { geo in
            let width = max(200, geo.size.width)
            let output = TaskTimelineLayout.layout(
                layoutBlocks,
                metrics: TaskTimelineLayout.Metrics(
                    hourHeight: hourHeight,
                    minBlockHeight: minBlockHeight,
                    minUsableBlockWidth: 88,
                    availableWidth: width - leadingInset - 4
                )
            )
            ZStack(alignment: .topLeading) {
                hourColumn
                ForEach(Array(output.groups.enumerated()), id: \.offset) { _, group in
                    groupView(group, availableWidth: width)
                }
                if session.isTodaySelected {
                    nowLine
                }
            }
            .frame(width: geo.size.width, height: 24 * hourHeight, alignment: .topLeading)
        }
        .frame(height: 24 * hourHeight)
    }

    private var hourColumn: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                HStack(alignment: .top, spacing: 0) {
                    Text(String(format: "%02d:00", hour))
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkSoft)
                        .frame(width: timeColumnWidth, alignment: .leading)
                        .padding(.top, 1)

                    Button {
                        HapticManager.selection()
                        onTapEmptyHour(hour)
                    } label: {
                        VStack(spacing: 0) {
                            Rectangle()
                                .fill(Color.holoRule)
                                .frame(height: 0.5)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "安排\(hour)点"))
                }
                .frame(height: hourHeight)
                .id("hour-\(hour)")
            }
        }
    }

    // MARK: - 任务块（左侧 2pt 竖条 + 纸色底 + 右侧勾选圈）

    @ViewBuilder
    private func groupView(_ group: TaskTimelineLayout.GroupLayout, availableWidth: CGFloat) -> some View {
        switch group {
        case .placements(let placements):
            ForEach(placements, id: \.block.id) { placement in
                eventBlock(placement, availableWidth: availableWidth)
            }
        case .merged(let merged):
            mergedBlock(merged, availableWidth: availableWidth)
        }
    }

    private func eventBlock(_ placement: TaskTimelineLayout.Placement, availableWidth: CGFloat) -> some View {
        let member = projection.plannedMembers.first { $0.id == placement.block.id }
        let block = placement.block
        let y = TaskTimelineMath.yOffset(
            minutes: TaskTimelineMath.minutesSinceMidnight(block.start, calendar: calendar),
            hourHeight: hourHeight
        )
        let height = TaskTimelineMath.blockHeight(
            start: block.start,
            end: block.end,
            hourHeight: hourHeight,
            minBlockHeight: minBlockHeight,
            calendar: calendar
        )
        let contentWidth = availableWidth - leadingInset - 4
        let laneFraction = CGFloat(placement.lane) / CGFloat(max(placement.laneCount, 1))
        let laneWidth = contentWidth / CGFloat(max(placement.laneCount, 1)) - 3
        let isDone = member?.completed == true || member.map { model.isCompletionInFlight($0.id) } == true
        let isNext = member?.id == nextBlockID

        return HStack(alignment: .top, spacing: 8) {
            Button {
                if let member { onOpenDetail(member.id) }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Rectangle()
                        .fill(barColor(member: member, isDone: isDone, isNext: isNext))
                        .frame(width: 2)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(member?.title ?? "")
                            .font(.system(size: 13.5))
                            .foregroundStyle(isDone ? Color.holoInkSoft : Color.holoInkDeep)
                            .lineLimit(height < 62 ? 1 : 2)
                            .strikethrough(isDone, color: Color.holoInkSoft)
                            .multilineTextAlignment(.leading)

                        if height >= 36 {
                            Text(blockMeta(block: block, member: member, placement: placement))
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(Color.holoInkSoft)
                                .lineLimit(1)
                        }
                    }
                    .padding(.top, 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "\(member?.title ?? "")，\(blockMeta(block: block, member: member, placement: placement))"))

            if let member, placement.laneCount == 1 {
                TaskPaperCheckCircle(
                    state: isDone ? .done : .open,
                    size: 17,
                    accessibilityLabelText: isDone
                        ? String(localized: "恢复 \(member.title)")
                        : String(localized: "完成 \(member.title)"),
                    action: {
                        HapticManager.light()
                        actions.onToggleCompletion(member)
                    }
                )
                .frame(width: 36, height: 36)
                .padding(.top, 2)
            }
        }
        .frame(width: max(56, laneWidth), height: height, alignment: .topLeading)
        .background(Color.holoToolBackground)
        .offset(x: leadingInset + laneFraction * contentWidth, y: y)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func mergedBlock(_ merged: TaskTimelineLayout.MergedGroup, availableWidth: CGFloat) -> some View {
        let y = TaskTimelineMath.yOffset(
            minutes: TaskTimelineMath.minutesSinceMidnight(merged.start, calendar: calendar),
            hourHeight: hourHeight
        )
        let durationMinutes = CGFloat(calendar.dateComponents([.minute], from: merged.start, to: merged.visualEnd).minute ?? 60)
        let height = max(56, durationMinutes / 60 * hourHeight)
        let members = projection.plannedMembers.filter { m in merged.blocks.contains { $0.id == m.id } }

        return Button {
            conflictGroup = members
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "\(merged.blocks.count)项重叠安排"))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color.holoInkDeep)
                Text(String(localized: "点击查看全部时间与任务"))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.holoInkSoft)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: max(120, availableWidth - leadingInset - 4), height: height, alignment: .topLeading)
            .background(Color.holoPaperWarm)
            .overlay(
                Rectangle()
                    .strokeBorder(Color.holoRuleStrong, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: leadingInset, y: y)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func barColor(member: TaskRecordSnapshot?, isDone: Bool, isNext: Bool) -> Color {
        if isDone { return .holoChartStone }
        if isNext { return .holoToolAction }
        if let member {
            if member.quadrant(now: model.now, calendar: calendar) == .unclassified { return .holoChartStone }
            if member.listID != nil {
                return TaskPaperListColor.resolve(listID: member.listID, colorHex: member.listColorHex)
            }
        }
        return .holoAlmanacInk
    }

    private func blockMeta(
        block: TaskTimelineLayout.Block,
        member: TaskRecordSnapshot?,
        placement: TaskTimelineLayout.Placement
    ) -> String {
        var parts = ["\(Self.timeFormatter.string(from: block.start))–\(Self.timeFormatter.string(from: block.end))"]
        if placement.laneCount > 1 {
            parts.append(String(localized: "时间重叠"))
        }
        if let member, let due = member.dueDate, calendar.isDate(due, inSameDayAs: session.selectedDay) {
            let dueText = member.isAllDay
                ? String(localized: "全天截止")
                : String(localized: "\(Self.timeFormatter.string(from: due))截止")
            parts.append(dueText)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 现在线（朱砂 1pt + 左端 7pt 圆点 + 现在 HH:mm）

    private var nowLine: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let minutes = TaskTimelineMath.minutesSinceMidnight(context.date, calendar: calendar)
            let y = TaskTimelineMath.yOffset(minutes: minutes, hourHeight: hourHeight)
            ZStack(alignment: .topTrailing) {
                HStack(spacing: 0) {
                    Circle()
                        .fill(Color.holoToolAction)
                        .frame(width: 7, height: 7)
                        .offset(x: -1)
                    Rectangle()
                        .fill(Color.holoToolAction)
                        .frame(height: 1)
                }
                Text(String(localized: "现在 \(Self.timeFormatter.string(from: context.date))"))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoToolAction)
                    .offset(y: -15)
            }
            .padding(.leading, leadingInset - 4)
            .offset(y: y - 3.5)
            .allowsHitTesting(false)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}
