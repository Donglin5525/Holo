//
//  TaskPaperCalendarDaySheet.swift
//  Holo
//
//  日历纸感轻抽屉：
//  - TaskPaperCalendarDaySheet：月历/周视图点选某日后弹出，支持直接勾选、查看详情、进入单日时间轴与新建；
//  - TaskPaperHourSlotSheet：单日时间轴点空白整点后弹出，支持在该小时新建或挑一件未安排任务放进来。
//

import SwiftUI

struct TaskPaperCalendarDaySheet: View {
    let day: Date
    let isToday: Bool
    let members: [TaskRecordSnapshot]
    let isCompleting: (UUID) -> Bool
    let calendar: Calendar
    let onToggleCompletion: (TaskRecordSnapshot) -> Void
    let onOpenDetail: (TaskRecordSnapshot) -> Void
    let onEnterDayTimeline: () -> Void
    let onCreateForDay: () -> Void
    let onClose: () -> Void

    private var titleText: String {
        let month = calendar.component(.month, from: day)
        let dateNum = calendar.component(.day, from: day)
        if isToday {
            return String(format: "%d月%d日 · 今天", month, dateNum)
        }
        let wdSymbols = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let wdIdx = max(0, min(6, calendar.component(.weekday, from: day) - 1))
        return String(format: "%d月%d日 · %@", month, dateNum, wdSymbols[wdIdx])
    }

    private var shortDayText: String {
        String(format: "%d月%d日", calendar.component(.month, from: day), calendar.component(.day, from: day))
    }

    var body: some View {
        HoloSheetScaffold(
            title: titleText,
            onClose: onClose,
            footerBackground: .holoToolBackground,
            footerShowsDivider: false
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if members.isEmpty {
                        VStack(spacing: 8) {
                            Text(String(localized: "这一天还没有安排。"))
                                .font(.holoEditorialSerifFixed(size: 18))
                                .foregroundStyle(Color.holoInkSoft)
                            Text(String(localized: "可以切去时间轴安排空档，或直接新建一件。"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(Color.holoInkSoft)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    } else {
                        HoloHairlineDivider()
                        ForEach(members) { member in
                            dayRow(member)
                            HoloHairlineDivider()
                        }
                    }

                    VStack(spacing: 10) {
                        Button(action: onEnterDayTimeline) {
                            Text(String(localized: "进入 \(shortDayText) 的单日时间轴 →"))
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Color.holoInkDeep)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.holoRuleStrong, lineWidth: 0.5)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button(action: onCreateForDay) {
                            Text(String(localized: "在这天新建任务"))
                                .font(.system(size: 13))
                                .foregroundStyle(Color.holoInkSoft)
                                .frame(maxWidth: .infinity, minHeight: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 16)
                    .padding(.bottom, 12)
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, 8)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.holoToolBackground)
    }

    private func dayRow(_ member: TaskRecordSnapshot) -> some View {
        let isDone = member.completed || isCompleting(member.id)
        return HStack(spacing: 10) {
            TaskPaperCheckCircle(
                state: isDone ? .done : .open,
                size: 18,
                accessibilityLabelText: isDone
                    ? String(localized: "恢复 \(member.title)")
                    : String(localized: "完成 \(member.title)"),
                action: {
                    HapticManager.light()
                    onToggleCompletion(member)
                }
            )
            .padding(.leading, -10)

            Button {
                onOpenDetail(member)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(member.title)
                        .font(.system(size: 15))
                        .foregroundStyle(isDone ? Color.holoInkSoft : Color.holoInkDeep)
                        .strikethrough(isDone, color: Color.holoInkSoft)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(metaText(member))
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkSoft)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func metaText(_ member: TaskRecordSnapshot) -> String {
        var parts: [String] = []
        if let start = member.plannedStart, let end = member.plannedEnd, member.hasValidPlannedRange {
            parts.append("\(Self.timeFormatter.string(from: start))–\(Self.timeFormatter.string(from: end))")
        } else if member.isAllDay {
            parts.append(String(localized: "全天"))
        } else if let due = member.dueDate {
            parts.append(String(localized: "\(Self.timeFormatter.string(from: due)) 截止"))
        }
        if let listName = member.listName, !listName.isEmpty {
            parts.append(listName)
        }
        return parts.joined(separator: " · ")
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}

// MARK: - 单日时间轴空白小时排程抽屉

struct TaskPaperHourSlotSheet: View {
    let day: Date
    let hour: Int
    let unplannedMembers: [TaskRecordSnapshot]
    let calendar: Calendar
    let onCreateAtHour: () -> Void
    let onPlaceTask: (TaskRecordSnapshot) -> Void
    let onClose: () -> Void

    private var titleText: String {
        let month = calendar.component(.month, from: day)
        let dateNum = calendar.component(.day, from: day)
        return String(format: "安排 %d月%d日 %02d:00", month, dateNum, hour)
    }

    var body: some View {
        HoloSheetScaffold(
            title: titleText,
            onClose: onClose,
            footerBackground: .holoToolBackground,
            footerShowsDivider: false
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Button(action: onCreateAtHour) {
                        Text(String(localized: "在这个时间新建任务"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.holoPrimary)
                    .padding(.top, 8)
                    .padding(.bottom, 14)

                    if !unplannedMembers.isEmpty {
                        Text(String(localized: "或者挑一件还没安排时间的任务"))
                            .font(.system(size: 11.5, weight: .medium))
                            .tracking(0.6)
                            .foregroundStyle(Color.holoInkSoft)
                            .padding(.top, 4)
                            .padding(.bottom, 8)

                        HoloHairlineDivider()

                        ForEach(unplannedMembers) { member in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(member.title)
                                        .font(.system(size: 14.5))
                                        .foregroundStyle(Color.holoInkDeep)
                                        .lineLimit(1)
                                    if let listName = member.listName, !listName.isEmpty {
                                        Text(listName)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(Color.holoInkSoft)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Button {
                                    HapticManager.selection()
                                    onPlaceTask(member)
                                } label: {
                                    Text(String(localized: "放进来"))
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color.holoToolBackground)
                                        .padding(.horizontal, 12)
                                        .frame(minHeight: 30)
                                        .background(Capsule().fill(Color.holoInkDeep))
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            HoloHairlineDivider()
                        }
                    }
                }
                .padding(.horizontal, HoloSpacing.page)
                .padding(.vertical, 8)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.holoToolBackground)
    }
}
