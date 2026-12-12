//
//  TaskPaperDayTimelineView.swift
//  Holo
//
//  R4 纸感单日时间轴：结论句（今天）、无卡截止事项区、0.5pt 小时刻度线、
//  左侧 2pt 竖条任务块（下一件朱砂）、虚线空档（点按从待排入选一件安排）、
//  朱砂现在线（1pt + 7pt 圆点 + 现在 HH:mm）。
//

import SwiftUI

struct TaskPaperDayTimelineView: View {
    let projection: TaskCalendarProjection.DayProjection
    let unplannedMembers: [TaskRecordSnapshot]
    @ObservedObject var model: TaskExperienceViewModel
    @ObservedObject var session: TaskPresentationSession

    let calendar: Calendar
    let actions: TaskRowActionHandlers
    let repository: TodoRepository
    let onOpenDetail: (UUID) -> Void
    let onCreateAtHour: (Int) -> Void

    @State private var conflictGroup: [TaskRecordSnapshot]?
    @State private var activeGapForPick: TaskPaperTimelineGap?
    @State private var gapScheduleTarget: GapScheduleTarget?
    @ObservedObject private var completionCoordinator = HoloTaskCompletionCoordinator.shared

    private struct GapScheduleTarget: Identifiable {
        let id = UUID()
        let snapshot: TaskRecordSnapshot
        let preferredStart: Date
    }

    private struct ConflictGroupItem: Identifiable {
        let id = UUID()
        let members: [TaskRecordSnapshot]
    }

    private let hourHeight: CGFloat = 64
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
            if session.isTodaySelected {
                todayHeroLine
            }

            if !projection.dueOnlyMembers.isEmpty {
                deadlineRibbon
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
        .sheet(item: $activeGapForPick) { gap in
            gapPickSheet(for: gap)
        }
        .sheet(item: $gapScheduleTarget) { target in
            TaskPlannedRangeQuickSheet(
                repository: repository,
                snapshot: target.snapshot,
                defaultDay: session.selectedDay,
                preferredStart: target.preferredStart,
                onApplied: { plannedDay in
                    if let plannedDay {
                        session.revealDay(plannedDay)
                    }
                    model.reload()
                }
            )
        }
    }

    // MARK: - 结论句（仅今天）

    private var todayHeroLine: some View {
        let segments = TaskPaperTimelineLogic.hero(
            blocks: paperBlocks,
            now: model.now,
            calendar: calendar
        )
        let mapped: [HoloVerdictSegment] = segments.map { seg in
            switch seg {
            case .plain(let t): return HoloVerdictSegment(text: t, style: .plain)
            case .emphasis(let t): return HoloVerdictSegment(text: t, style: .emphasis)
            }
        }
        return HoloVerdictLine(segments: mapped, size: 14)
            .padding(.top, 4)
            .padding(.bottom, 8)
    }

    // MARK: - 截止事项区（无白卡）

    private var deadlineRibbon: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "截止事项 · 未占用时间段"))
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(Color.holoInkSoft)
                .padding(.top, 10)
                .padding(.bottom, 6)

            Rectangle()
                .fill(Color.holoRuleStrong)
                .frame(height: 0.5)

            ForEach(projection.dueOnlyMembers) { member in
                Button {
                    onOpenDetail(member.id)
                } label: {
                    HStack {
                        Text(member.title)
                            .font(.system(size: 14))
                            .foregroundStyle(Color.holoInkDeep)
                            .lineLimit(1)
                        Spacer()
                        Text(dueText(member))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoInkSoft)
                    }
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                HoloHairlineDivider()
            }
        }
        .padding(.bottom, 12)
    }

    private func dueText(_ member: TaskRecordSnapshot) -> String {
        member.isAllDay
            ? String(localized: "全天截止")
            : String(localized: "\(Self.timeFormatter.string(from: member.dueDate ?? member.createdAt))截止")
    }

    // MARK: - 24 小时时间轴本体

    private var timelineGrid: some View {
        let gaps = TaskPaperTimelineLogic.gaps(
            blocks: paperBlocks,
            day: session.selectedDay,
            isToday: session.isTodaySelected,
            unplannedCount: unplannedMembers.count,
            now: model.now,
            calendar: calendar
        )

        return GeometryReader { geo in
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
                ForEach(gaps) { gap in
                    gapOverlay(gap, availableWidth: width)
                }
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
                        onCreateAtHour(hour)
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
                    .accessibilityLabel(String(localized: "在\(hour)点创建任务"))
                }
                .frame(height: hourHeight)
                .id("hour-\(hour)")
            }
        }
    }

    // MARK: - 空档渲染与点按排入

    private func gapOverlay(_ gap: TaskPaperTimelineGap, availableWidth: CGFloat) -> some View {
        let startMin = TaskTimelineMath.minutesSinceMidnight(gap.start, calendar: calendar)
        let endMin = min(24 * 60, TaskTimelineMath.minutesSinceMidnight(gap.end, calendar: calendar))
        let y = TaskTimelineMath.yOffset(minutes: startMin, hourHeight: hourHeight)
        let rawH = CGFloat(max(30, endMin - startMin)) / 60 * hourHeight
        let blockWidth = max(120, availableWidth - leadingInset - 4)
        let canPick = !gap.isPast && !unplannedMembers.isEmpty

        return Group {
            if canPick {
                Button {
                    HapticManager.selection()
                    activeGapForPick = gap
                } label: {
                    gapVisual(gap, width: blockWidth, height: rawH)
                }
                .buttonStyle(.plain)
            } else {
                gapVisual(gap, width: blockWidth, height: rawH)
                    .allowsHitTesting(false)
            }
        }
        .offset(x: leadingInset, y: y)
    }

    private func gapVisual(_ gap: TaskPaperTimelineGap, width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 10) {
            VerticalDashedRule()
                .stroke(Color.holoRuleStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(width: 1)
                .padding(.vertical, 6)
                .padding(.leading, 6)

            VStack(spacing: 3) {
                Text(gap.text)
                    .font(.holoEditorialSerifFixed(size: 13.5))
                    .foregroundStyle(gap.isPast ? Color.holoInkFaint : Color.holoInkSoft)
                if gap.showsPickHint {
                    Text(String(localized: "点按，从待排入里选一件放进来"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoInkFaint)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(width: width, height: height, alignment: .center)
        .contentShape(Rectangle())
    }

    private func gapPickSheet(for gap: TaskPaperTimelineGap) -> some View {
        let suggestedStart: Date = {
            if session.isTodaySelected && gap.start < model.now {
                return TaskPaperTimelineLogic.ceilToFiveMinutes(model.now)
            }
            return gap.start
        }()

        return HoloSheetScaffold(
            title: String(localized: "挑一件放进空档"),
            onClose: { activeGapForPick = nil },
            footerBackground: .holoToolBackground,
            footerShowsDivider: false
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(String(localized: "将从 \(Self.timeFormatter.string(from: suggestedStart)) 开始安排"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoInkSoft)
                        .padding(.bottom, 12)

                    HoloHairlineDivider()
                    ForEach(unplannedMembers) { member in
                        Button {
                            activeGapForPick = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                gapScheduleTarget = GapScheduleTarget(
                                    snapshot: member,
                                    preferredStart: suggestedStart
                                )
                            }
                        } label: {
                            HStack {
                                Text(member.title)
                                    .font(.system(size: 15.5))
                                    .foregroundStyle(Color.holoInkDeep)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color.holoInkFaint)
                            }
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        HoloHairlineDivider()
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, 8)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.holoToolBackground)
    }

    // MARK: - 任务块（左侧 2pt 竖条 + 纸色底 + 无圆角）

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

        return Button {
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
                        .lineLimit(height < 65 ? 1 : 2)
                        .strikethrough(isDone, color: Color.holoInkSoft)
                        .multilineTextAlignment(.leading)

                    if height >= 34 {
                        Text(blockMeta(block: block, member: member, placement: placement))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Color.holoInkSoft)
                            .lineLimit(1)
                    }
                }
                .padding(.top, 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                if isDone {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.holoInkSoft)
                        .padding(.top, 4)
                        .padding(.trailing, 4)
                }
            }
            .frame(width: max(56, laneWidth), height: height, alignment: .topLeading)
            .background(Color.holoToolBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "\(member?.title ?? "")，\(blockMeta(block: block, member: member, placement: placement))"))
        .offset(x: leadingInset + laneFraction * contentWidth, y: y)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func mergedBlock(_ merged: TaskTimelineLayout.MergedGroup, availableWidth: CGFloat) -> some View {
        let y = TaskTimelineMath.yOffset(
            minutes: TaskTimelineMath.minutesSinceMidnight(merged.start, calendar: calendar),
            hourHeight: hourHeight
        )
        let durationMinutes = CGFloat(calendar.dateComponents([.minute], from: merged.start, to: merged.visualEnd).minute ?? 60)
        let height = max(60, durationMinutes / 60 * hourHeight)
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
            if member.importance == .unknown { return .holoChartStone }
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
        if let member {
            if member.importance == .unknown {
                parts.append(String(localized: "待确认"))
            }
            if let due = member.dueDate, calendar.isDate(due, inSameDayAs: session.selectedDay) {
                parts.append(dueText(member))
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 现在线（朱砂 1pt + 左端 7pt 圆点 + 右上「现在 HH:mm」）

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

private struct VerticalDashedRule: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return path
    }
}
