//
//  TaskFocusSection.swift
//  Holo
//
//  任务详情里的「专注」区：累计次数与时长、最近记录、开始按钮（预绑定该任务）。
//  任务与专注双向打通：专注完成后时长会累计进任务的实际耗时。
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "moonphase.first.quarter").holoIconSize(.lg).foregroundStyle(Color.holoToolText)
                VStack(alignment: .leading, spacing: 2) {
                    Text("专注").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.holoToolText)
                    Text(done.isEmpty ? String(localized: "还没有专注过") : String(localized: "已专注 \(done.count) 次 · \(FocusFormat.duration(minutes: totalMinutes))"))
                        .font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary)
                }
                Spacer()
                if isCompleted {
                    EmptyView()
                } else if engine.isActive {
                    Button("回到专注") { NotificationCenter.default.post(name: .focusOpenSessionRequested, object: nil) }
                        .buttonStyle(.holoSecondary)
                } else {
                    Button("开始") { request = FocusStartRequest(binding: .task(id: taskID, title: taskTitle)) }
                        .buttonStyle(.holoPrimary)
                }
            }
            if !recent.isEmpty {
                HoloHairlineDivider()
                ForEach(recent) { s in
                    HStack {
                        Text(FocusStatsFormat.dayTitle(s.startedAt) + " " + FocusFormat.time(s.startedAt))
                        Spacer()
                        Text(s.completed ? FocusFormat.duration(minutes: s.plannedSeconds / 60) : String(localized: "放下"))
                    }
                    .font(.system(size: 12)).foregroundStyle(Color.holoToolTextSecondary)
                }
            }
        }
        .padding(.vertical, 4)
        .focusFlow(request: $request)
        .task { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .focusDataDidChange)) { _ in reload() }
    }

    private func reload() {
        sessions = (try? FocusSessionRepository.shared.snapshots(boundTo: .task, id: taskID)) ?? []
    }
}
