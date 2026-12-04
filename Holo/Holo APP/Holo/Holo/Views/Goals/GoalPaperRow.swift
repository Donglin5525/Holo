//
//  GoalPaperRow.swift
//  Holo
//
//  目标列表纸本无卡行（2026-12-03 对齐 10-P9-目标.md §4.1）：
//  彻底告别灰蒙蒙的 16pt 圆角卡片、大色块方块图标与橙色粗进度条，改为直落纸底的刊物排印：
//  衬线 21pt 标题 + 细线框状态词（HoloInlineStamp）+ 衬线 15pt 节奏/进展句
//  + 1pt 轨道配 3pt 暖墨进度条 + 11.5pt 等宽小字 + 0.5pt 发丝底线。
//

import SwiftUI
import CoreData

struct GoalPaperRow: View {
    @ObservedObject var goal: Goal
    var isReviewDue: Bool
    var facts: GoalListCardFacts
    var showsBottomRule: Bool = true

    private var stamp: (text: String, tone: HoloInlineStamp.PaperStampTone)? {
        switch goal.goalStatus {
        case .completed:
            return (String(localized: "已完成"), .neutral)
        case .paused:
            return (String(localized: "已暂停"), .neutral)
        case .active:
            if isReviewDue {
                return (String(localized: "待回顾"), .neutral)
            }
            if let deadline = goal.deadline, deadline < Date() {
                return (String(localized: "已到期"), .alert)
            }
            return nil
        }
    }

    private var dueText: String? {
        if goal.goalStatus == .completed {
            guard let completedAt = goal.completedAt else { return nil }
            return GoalListCard.dayText(completedAt) + String(localized: " 达成")
        }
        guard let deadline = goal.deadline else { return nil }
        return GoalListCard.dayText(deadline) + String(localized: " 截止")
    }

    private var showsProgressTrack: Bool {
        goal.isQuantitative && goal.goalStatus == .active
    }

    private var narrativeLine: (text: String, isMuted: Bool)? {
        if goal.goalStatus == .completed {
            if let completedAt = goal.completedAt {
                return (GoalListCard.dayText(completedAt) + String(localized: " 达成。"), true)
            }
            return nil
        }
        if goal.goalStatus == .paused {
            return nil
        }
        if let summary = facts.summaryText, !summary.isEmpty {
            return (summary, false)
        }
        if goal.isQuantitative, facts.valueText == nil {
            return (String(localized: "还没有记录，点进去记下第一次进展。"), true)
        }
        return nil
    }

    var body: some View {
        if goal.managedObjectContext == nil || goal.isDeleted || goal.deletedAt != nil {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(goal.title.holoSerifSafe)
                        .font(.holoEditorialSerifFixed(size: 21, bold: true))
                        .foregroundStyle(Color.holoInkDeep)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let stamp {
                        HoloInlineStamp(text: stamp.text, tone: stamp.tone, fontSize: 10.5)
                    }
                }

                if let narrativeLine {
                    Text(narrativeLine.text.holoSerifSafe)
                        .font(.holoEditorialSerifFixed(size: 15))
                        .foregroundStyle(narrativeLine.isMuted ? Color.holoInkSoft : Color.holoAlmanacInk)
                        .lineSpacing(6)
                        .lineLimit(2)
                        .padding(.top, 6)
                }

                if showsProgressTrack {
                    progressTrack
                        .padding(.top, 12)
                }

                if facts.valueText != nil || dueText != nil {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if let valueText = facts.valueText {
                            Text(valueText)
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(Color.holoInkSoft)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(1)
                        }
                        Spacer(minLength: 0)
                        if let dueText {
                            Text(dueText)
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(Color.holoInkSoft)
                                .fixedSize()
                        }
                    }
                    .padding(.top, showsProgressTrack ? 8 : 6)
                }
            }
            .padding(.top, 18)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(goal.goalStatus == .paused ? 0.55 : 1)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                if showsBottomRule {
                    Rectangle().fill(Color.holoRule).frame(height: HoloPaperMetrics.hairline)
                }
            }
        }
    }

    private var progressTrack: some View {
        let fraction = min(max(facts.progress ?? 0, 0), 1)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Color.holoRuleStrong)
                    .frame(height: 1)
                if let raw = facts.progress, raw > 0 {
                    Rectangle()
                        .fill(Color.holoAlmanacInk)
                        .frame(width: max(3, proxy.size.width * fraction), height: 3)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
