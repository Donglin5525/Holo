//
//  TaskPaperUnplannedTray.swift
//  Holo
//
//  R4 纸感时间轴「待排入」托盘 + 专用排入弹层：
//  - 托盘里每条待排入任务可直接点按 → 立即为该任务弹出「安排时段」落入下方时间轴；
//  - 点右侧「全部排入」打开专用排入弹层，每行带明确「排入」按钮，一键安排到当前选中日。
//

import SwiftUI

struct TaskPaperUnplannedTray: View {
    let unplannedMembers: [TaskRecordSnapshot]
    let onScheduleMember: (TaskRecordSnapshot) -> Void
    let onOpenUnplannedSheet: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(Color.holoRuleStrong)
                .frame(height: 0.5)
                .accessibilityHidden(true)

            if unplannedMembers.isEmpty {
                emptyContent
            } else {
                filledContent
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var filledContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onOpenUnplannedSheet) {
                HStack(spacing: 6) {
                    Text(String(localized: "待排入 \(unplannedMembers.count)"))
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.4)
                        .monospacedDigit()
                        .foregroundStyle(Color.holoInkSoft)
                    Text(String(localized: "· 点任务排进下方时间轴"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.holoInkFaint)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 2) {
                        Text(String(localized: "全部"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.holoInkDeep)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "待排入，\(unplannedMembers.count)项，点击查看全部"))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(unplannedMembers.prefix(12))) { member in
                        Button {
                            HapticManager.selection()
                            onScheduleMember(member)
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(TaskPaperListColor.resolve(listID: member.listID, colorHex: member.listColorHex))
                                    .frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                                Text(member.title)
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color.holoInkDeep)
                                    .lineLimit(1)
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color.holoInkSoft)
                            }
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .background(
                                Capsule().fill(Color.holoPaperWarm)
                            )
                            .overlay(
                                Capsule().strokeBorder(Color.holoRuleStrong, lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "排入 \(member.title)"))
                    }
                }
            }
        }
        .padding(.top, 8)
    }

    private var emptyContent: some View {
        HStack {
            Text(String(localized: "待排入 0"))
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.4)
                .monospacedDigit()
                .foregroundStyle(Color.holoInkSoft)
            Text(String(localized: "· 没有悬着的事了"))
                .font(.system(size: 12))
                .foregroundStyle(Color.holoInkFaint)
            Spacer()
        }
        .padding(.top, 8)
    }
}

// MARK: - 专用「待排入」排程弹层（每行直接点「排入」落入时间轴）

struct TaskPaperUnplannedSheet: View {
    let dayLabel: String
    let members: [TaskRecordSnapshot]
    let now: Date
    let calendar: Calendar
    let onSchedule: (TaskRecordSnapshot) -> Void
    let onOpenDetail: (TaskRecordSnapshot) -> Void
    let onClose: () -> Void

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "待排入 · \(dayLabel)"),
            onClose: onClose,
            footerBackground: .holoToolBackground,
            footerShowsDivider: false
        ) {
            if members.isEmpty {
                VStack(spacing: 8) {
                    Text(String(localized: "没有待排入的任务了。"))
                        .font(.holoEditorialSerifFixed(size: 17))
                        .foregroundStyle(Color.holoInkDeep)
                    Text(String(localized: "所有活动任务都已有时间段安排。"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoInkSoft)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 48)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(String(localized: "点「排入」为任务设定 \(dayLabel) 的执行时段，它会立刻出现在下方时间轴里。"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoInkSoft)
                            .padding(.bottom, 12)

                        HoloHairlineDivider()

                        ForEach(members) { member in
                            unplannedRow(member)
                            HoloHairlineDivider()
                        }
                    }
                    .padding(.horizontal, HoloSpacing.page)
                    .padding(.vertical, 8)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.holoToolBackground)
    }

    private func unplannedRow(_ member: TaskRecordSnapshot) -> some View {
        let meta = TaskPaperRowMeta.make(
            for: member,
            context: .general,
            now: now,
            calendar: calendar
        )
        return HStack(alignment: .center, spacing: 12) {
            Button {
                onOpenDetail(member)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(member.title)
                        .font(.system(size: 15.5))
                        .foregroundStyle(Color.holoInkDeep)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let meta {
                        HStack(spacing: 5) {
                            if let timeText = meta.timeText {
                                Text(timeText)
                                    .monospacedDigit()
                                    .foregroundStyle(meta.isOverdue ? Color.holoChart4 : Color.holoInkSoft)
                            }
                            if let listName = meta.listName {
                                if meta.timeText != nil {
                                    Text("·").foregroundStyle(Color.holoInkFaint)
                                }
                                Circle()
                                    .fill(TaskPaperListColor.resolve(listID: member.listID, colorHex: member.listColorHex))
                                    .frame(width: 6, height: 6)
                                Text(listName)
                                    .foregroundStyle(Color.holoToolTextSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .font(.system(size: 12))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                HapticManager.selection()
                onSchedule(member)
            } label: {
                Text(String(localized: "排入"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.holoToolBackground)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(Capsule().fill(Color.holoInkDeep))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "把\(member.title)排入\(dayLabel)时间轴"))
        }
        .padding(.vertical, 10)
    }
}
