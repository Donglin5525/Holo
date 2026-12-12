//
//  TaskPaperPendingSheet.swift
//  Holo
//
//  列表 / 时间轴模式点击「待确认 N」时就地弹出的轻处理弹层：
//  不把用户切回四象限，停留在当前视图即可逐条分类、排入时间轴或看详情。
//

import SwiftUI

struct TaskPaperPendingSheet: View {
    let members: [TaskRecordSnapshot]
    let showsScheduleAction: Bool
    let now: Date
    let calendar: Calendar
    let onClassify: (TaskRecordSnapshot) -> Void
    let onSchedule: ((TaskRecordSnapshot) -> Void)?
    let onOpenDetail: (TaskRecordSnapshot) -> Void
    let onClose: () -> Void

    var body: some View {
        HoloSheetScaffold(
            title: String(localized: "待确认 · \(members.count) 件"),
            onClose: onClose,
            footerBackground: .holoToolBackground,
            footerShowsDivider: false
        ) {
            if members.isEmpty {
                VStack(spacing: 8) {
                    Text(String(localized: "没有待确认的任务了。"))
                        .font(.holoEditorialSerifFixed(size: 17))
                        .foregroundStyle(Color.holoInkDeep)
                    Text(String(localized: "所有任务都已明确轻重缓急。"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.holoInkSoft)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 48)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(String(localized: "这些任务尚未判断重要或紧急程度，可以直接在这里归类，不用切离当前视图。"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.holoInkSoft)
                            .padding(.bottom, 12)

                        HoloHairlineDivider()

                        ForEach(members) { member in
                            pendingRow(member)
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

    private func pendingRow(_ member: TaskRecordSnapshot) -> some View {
        let meta = TaskPaperRowMeta.make(
            for: member,
            context: .general,
            now: now,
            calendar: calendar
        )
        return HStack(alignment: .center, spacing: 10) {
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

            HStack(spacing: 8) {
                if showsScheduleAction, let onSchedule {
                    Button {
                        HapticManager.selection()
                        onSchedule(member)
                    } label: {
                        Text(String(localized: "排入"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.holoInkDeep)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 30)
                            .overlay(
                                Capsule().strokeBorder(Color.holoRuleStrong, lineWidth: 0.75)
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    HapticManager.selection()
                    onClassify(member)
                } label: {
                    Text(String(localized: "分类"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.holoToolBackground)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .background(Capsule().fill(Color.holoInkDeep))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 10)
    }
}
