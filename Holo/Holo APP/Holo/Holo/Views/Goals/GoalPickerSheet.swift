//
//  GoalPickerSheet.swift
//  Holo
//
//  归属目标单选器：从任务/习惯详情页改归属目标（含「无归属」）
//

import SwiftUI

struct GoalPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    /// 当前归属目标 ID（决定哪行打勾；「无归属」行据此显示移除语义）
    let currentGoalId: UUID?
    /// 选中目标回调；nil 表示「无归属」（移除当前关联）
    let onSelect: (Goal?) -> Void

    @State private var goals: [Goal] = []

    var body: some View {
        NavigationStack {
            List {
                Group {
                    ForEach(goals.renderable, id: \.id) { goal in
                        Button {
                            onSelect(goal)
                            dismiss()
                        } label: {
                            HStack(spacing: HoloSpacing.sm) {
                                Image(systemName: goal.goalDomain.icon)
                                    .foregroundColor(.holoPrimary)
                                    .frame(width: 22)
                                Text(goal.title)
                                    .foregroundColor(.holoTextPrimary)
                                    .lineLimit(1)
                                Spacer()
                                if goal.id == currentGoalId {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(.holoPrimary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                    }

                    Button {
                        onSelect(nil)
                        dismiss()
                    } label: {
                        Label("无归属", systemImage: "square.dashed")
                            .foregroundColor(.holoTextSecondary)
                    }

                    if goals.isEmpty {
                        Text("还没有进行中的目标，可在「个人 → 我的目标」中创建")
                            .font(.holoCaption)
                            .foregroundColor(.holoToolTextSecondary)
                            .padding(.top, 4)
                    }
                }
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .navigationTitle("选择目标")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .holoSheetShell()
            #if os(macOS)
            // Mac：纸本弹层头（只有 ✕ 关闭，选中即收起）
            .holoMacSheetHeader(String(localized: "选择目标"))
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundColor(.holoToolTextSecondary) }
                            .accessibilityLabel(Text("关闭"))
                }
            }
            #endif
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            // goals 只在目标列表页加载，从任务/习惯侧进入时需主动刷新
            GoalRepository.shared.loadGoals()
            goals = GoalRepository.shared.goals.filter { $0.goalStatus == .active }
        }
    }
}
