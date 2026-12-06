//
//  TodayBriefSection.swift
//  Holo
//
//  新版「今天」核心区块：基于共用理解底座的每日行动编排与就地重排/反馈。
//  严格遵循纸本无卡底座（HoloEditorialPrimitives），不使用 AI 味装饰与模板话术。
//

import SwiftUI

struct TodayBriefSection: View {
    let brief: HoloTodayBriefRecord?
    let isLoading: Bool
    let habitRowsByID: [String: HoloTodayHabitRow]
    let onToggleHabit: (HoloTodayHabitRow) -> Void
    let onOpenTask: (UUID) -> Void
    let onReplan: (String) -> Void
    let onSkipToday: (HoloTodayBriefActionItem) -> Void
    let onNotApplicable: (HoloTodayBriefActionItem) -> Void

    @State private var isReplanExpanded = false
    @State private var replanDraft = ""
    @FocusState private var isReplanFocused: Bool

    private let quickMoods = ["今天很忙", "有点累", "今晚有空"]

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            headerRow

            if isReplanExpanded {
                replanComposer
            }

            if let brief {
                Text(brief.payload.openingLine)
                    .holoText(.body)
                    .foregroundStyle(Color.holoToolText)
                    .lineSpacing(5)
                    .accessibilityIdentifier("today-brief-opening")

                let visibleItems = visibleActionItems(from: brief.payload.items)
                if !visibleItems.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                            briefActionRow(
                                item,
                                showsDivider: index < visibleItems.count - 1 || brief.payload.avoidNote != nil
                            )
                        }
                    }
                }

                if let avoidNote = brief.payload.avoidNote, !avoidNote.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: HoloSpacing.xs) {
                        Image(systemName: "minus.circle")
                            .holoIconSize(.sm, weight: .regular)
                            .foregroundStyle(Color.holoToolTextSecondary)
                        Text(avoidNote)
                            .holoText(.supporting)
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineSpacing(3)
                    }
                    .padding(.top, HoloSpacing.xs)
                }
            } else if isLoading {
                Text("正在梳理今天…")
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolTextSecondary)
                    .padding(.vertical, HoloSpacing.sm)
            }
        }
        .animation(HoloAnimation.quick, value: isReplanExpanded)
    }

    // MARK: - Subviews

    private var headerRow: some View {
        HStack(alignment: .center, spacing: HoloSpacing.sm) {
            HoloAIBadge(title: "今日建议")
            Spacer()
            Button(isReplanExpanded ? "收起" : "调整一下") {
                isReplanExpanded.toggle()
                if isReplanExpanded {
                    isReplanFocused = true
                } else {
                    isReplanFocused = false
                }
            }
            .buttonStyle(.holoGhostInk)
            .accessibilityIdentifier("today-replan-toggle")
        }
    }

    private var replanComposer: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: HoloSpacing.xs) {
                    ForEach(quickMoods, id: \.self) { mood in
                        Button {
                            submitReplan(mood)
                        } label: {
                            Text(mood)
                                .holoText(.metadata)
                                .foregroundStyle(Color.holoToolText)
                                .padding(.horizontal, HoloSpacing.sm + 4)
                                .padding(.vertical, 8)
                                .frame(minHeight: 36)
                                .background(Color.holoToolSurface)
                                .clipShape(Capsule())
                                .overlay {
                                    Capsule().strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: HoloSpacing.sm) {
                TextField("比如：晚上回得晚，留两件轻的", text: $replanDraft)
                    .focused($isReplanFocused)
                    .holoText(.supporting)
                    .foregroundStyle(Color.holoToolText)
                    .padding(.horizontal, HoloSpacing.sm + 4)
                    .frame(minHeight: 44)
                    .background(Color.holoToolSurface)
                    .clipShape(RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: HoloRadius.md, style: .continuous)
                            .strokeBorder(Color.holoToolBorder, lineWidth: 0.75)
                    }
                    .submitLabel(.send)
                    .onSubmit {
                        submitReplan(replanDraft)
                    }

                Button("重排") {
                    submitReplan(replanDraft)
                }
                .buttonStyle(.holoPrimary)
                .disabled(replanDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
            }
        }
        .padding(.bottom, HoloSpacing.xs)
    }

    private func visibleActionItems(from items: [HoloTodayBriefActionItem]) -> [HoloTodayBriefActionItem] {
        items.filter { item in
            if item.kind == .habit, let habitID = item.habitID?.lowercased() {
                return habitRowsByID[habitID] != nil
            }
            return true
        }
    }

    private func briefActionRow(_ item: HoloTodayBriefActionItem, showsDivider: Bool) -> some View {
        let linkedHabit = item.habitID.flatMap { habitRowsByID[$0.lowercased()] }
        let linkedTaskID = item.taskID.flatMap(UUID.init(uuidString:))
        let isDone = linkedHabit?.isDone == true

        return HoloCardlessRow(showsDivider: showsDivider) {
            HStack(alignment: .top, spacing: HoloSpacing.sm + 2) {
                if let linkedHabit {
                    Button {
                        onToggleHabit(linkedHabit)
                    } label: {
                        Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                            .holoIconSize(.md, weight: .regular)
                            .foregroundStyle(isDone ? Color.holoToolAction : Color.holoToolTextSecondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else if let linkedTaskID {
                    Button {
                        onOpenTask(linkedTaskID)
                    } label: {
                        Image(systemName: "circle")
                            .holoIconSize(.md, weight: .regular)
                            .foregroundStyle(Color.holoToolAction)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Image(systemName: nonActionIconName(for: item.kind))
                        .holoIconSize(.md, weight: .regular)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(width: 28, height: 28)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .holoText(.body)
                        .fontWeight(.medium)
                        .strikethrough(isDone, color: Color.holoToolTextSecondary)
                        .foregroundStyle(isDone ? Color.holoToolTextSecondary : Color.holoToolText)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !item.reason.isEmpty {
                        Text(item.reason)
                            .holoText(.metadata)
                            .foregroundStyle(Color.holoToolTextSecondary)
                            .lineLimit(2)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if let linkedHabit {
                        onToggleHabit(linkedHabit)
                    } else if let linkedTaskID {
                        onOpenTask(linkedTaskID)
                    }
                }

                Menu {
                    Button("今天不做") {
                        onSkipToday(item)
                    }
                    Button("这条不适用我") {
                        onNotApplicable(item)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .holoIconSize(.sm, weight: .medium)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多操作")
            }
        }
    }

    private func nonActionIconName(for kind: HoloTodayBriefItemKind) -> String {
        switch kind {
        case .event: return "text.quote"
        case .budget: return "yensign.circle"
        case .task: return "arrow.up.right.circle"
        case .rest, .habit: return "circle.dotted"
        }
    }

    private func submitReplan(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isReplanFocused = false
        isReplanExpanded = false
        replanDraft = ""
        onReplan(trimmed)
    }
}
