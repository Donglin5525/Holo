//
//  TaskFocusSection.swift
//  Holo
//
//  任务详情里的「专注」区（纸感无卡重构）：
//  去掉刺眼的橙色大按钮，改为克制的细线行；仅在有历史记录时展开最近 3 次。
//

import SwiftUI

struct TaskFocusSection: View {
    let taskID: UUID
    let taskTitle: String
    /// 已完成的任务只保留累计与记录，不再提供「开始」
    var isCompleted = false

    @State private var sessions: [FocusSessionSnapshot] = []
    @State private var request: FocusStartRequest?
    @ObservedObject private var engine = FocusEngine.shared

    private var done: [FocusSessionSnapshot] { sessions.filter(\.completed) }
    private var totalMinutes: Int { done.reduce(0) { $0 + $1.countedMinutes } }
    private var recent: [FocusSessionSnapshot] { Array(sessions.sorted { $0.startedAt > $1.startedAt }.prefix(3)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text(String(localized: "专注"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.holoToolText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Text(done.isEmpty
                        ? String(localized: "未专注过")
                        : String(localized: "已 \(done.count) 次 · \(FocusFormat.duration(minutes: totalMinutes))"))
                        .font(.system(size: 12.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                if !isCompleted {
                    if engine.isActive {
                        Button {
                            NotificationCenter.default.post(name: .focusOpenSessionRequested, object: nil)
                        } label: {
                            Text(String(localized: "回到专注"))
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Color.holoToolText)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            request = FocusStartRequest(binding: .task(id: taskID, title: taskTitle))
                        } label: {
                            HStack(spacing: 3) {
                                Text(String(localized: "开始"))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Color.holoToolText)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(minHeight: 46)

            if !recent.isEmpty {
                VStack(spacing: 6) {
                    ForEach(recent) { s in
                        HStack {
                            Text(FocusStatsFormat.dayTitle(s.startedAt) + " " + FocusFormat.time(s.startedAt))
                                .lineLimit(1)
                            Spacer()
                            Text(s.completed ? FocusFormat.duration(minutes: s.plannedSeconds / 60) : String(localized: "放下"))
                                .lineLimit(1)
                        }
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                    }
                }
                .padding(.bottom, 10)
            }

            HoloHairlineDivider()
        }
        .focusFlow(request: $request)
        .task { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .focusDataDidChange)) { _ in reload() }
    }

    private func reload() {
        sessions = (try? FocusSessionRepository.shared.snapshots(boundTo: .task, id: taskID)) ?? []
    }
}
