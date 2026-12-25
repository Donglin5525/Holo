//
//  HoloTodoWidget.swift
//  HoloWidgets
//
//  今日待办 · 纸本高审美版（新四象限 P1/P2/逾期标签、34pt 勾选大热区、跨天自动重算）
//

import AppIntents
import SwiftUI
import WidgetKit

struct HoloTodoWidget: Widget {
    let kind = HoloWidgetKind.todo.rawValue

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: HoloTodoProvider()) { entry in
            HoloTodoWidgetView(entry: entry)
        }
        .configurationDisplayName("今日待办")
        .description("今天还剩什么，桌面和锁屏看一眼。")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
        .contentMarginsDisabled()
    }
}

private struct HoloTodoProvider: TimelineProvider {
    func placeholder(in context: Context) -> HoloWidgetEntry<HoloWidgetTodoSnapshot> {
        HoloWidgetEntry(date: Date(), value: .sample(), entitlement: .plusPreview())
    }

    func getSnapshot(in context: Context, completion: @escaping (HoloWidgetEntry<HoloWidgetTodoSnapshot>) -> Void) {
        completion(HoloWidgetEntry(
            date: Date(),
            value: .sample(),
            entitlement: widgetEntitlement(for: context)
        ))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HoloWidgetEntry<HoloWidgetTodoSnapshot>>) -> Void) {
        let now = Date()
        let store = HoloWidgetSnapshotStore()
        let entitlement = store.readEntitlement() ?? .free()
        guard entitlement.isPlusActive else {
            let entry = HoloWidgetEntry(date: now, value: HoloWidgetTodoSnapshot.empty(date: now), entitlement: entitlement)
            completion(Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 30))))
            return
        }
        Task { @MainActor in
            let snapshot = HoloWidgetDataStore.shared.freshTodoSnapshot(now: now, store: store)
            let entry = HoloWidgetEntry(date: now, value: snapshot, entitlement: entitlement)
            completion(Timeline(entries: [entry], policy: .after(nextWidgetRefreshDate(from: now, interval: 60 * 30))))
        }
    }
}

private struct HoloTodoWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: HoloWidgetEntry<HoloWidgetTodoSnapshot>

    private var value: HoloWidgetTodoSnapshot { entry.value }

    var body: some View {
        Group {
            if entry.entitlement.isPlusActive {
                #if os(iOS)
                if family == .accessoryRectangular {
                    accessoryRectangular
                        .containerBackground(for: .widget) { Color.clear }
                } else {
                    Group {
                        if value.items.isEmpty {
                            Link(destination: tasksURL) { emptyState }
                        } else if family == .systemSmall {
                            todoSmall
                        } else if family == .systemLarge {
                            todoLarge
                        } else {
                            todoMedium
                        }
                    }
                    .holoWidgetBackground(colorScheme: colorScheme)
                }
                #else
                Group {
                    if value.items.isEmpty {
                        Link(destination: tasksURL) { emptyState }
                    } else if family == .systemSmall {
                        todoSmall
                    } else if family == .systemLarge {
                        todoLarge
                    } else {
                        todoMedium
                    }
                }
                .holoWidgetBackground(colorScheme: colorScheme)
                #endif
            } else {
                HoloLockedWidgetView()
                    .holoLockedWidgetBackground(family: family, colorScheme: colorScheme)
            }
        }
    }

    private var tasksURL: URL { URL(string: "holo://tasks")! }
    private var addTaskURL: URL { URL(string: "holo://tasks/new")! }

    // MARK: Small

    private var todoSmall: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(value.pendingCount == 0 ? String(localized: "已清零") : String(localized: "剩 \(value.pendingCount) 项"))
                    .font(HoloWidgetTypography.serif(14, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(textPrimary)
                Spacer()
                if !value.dateText.isEmpty {
                    Text(value.dateText)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(textTertiary)
                }
            }

            HoloWidgetHairline(colorScheme: colorScheme)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(leadingItems(2, includeCompleted: true)) { item in
                    todoSmallRow(item)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .widgetURL(tasksURL)
    }

    private func todoSmallRow(_ item: HoloWidgetTodoItem) -> some View {
        HStack(spacing: 4) {
            Button(intent: HoloTodoToggleIntent(taskID: item.id.uuidString)) {
                checkCircle(completed: item.isCompleted, size: 17)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, -6)

            Text(item.title)
                .font(.system(size: 12, weight: item.isCompleted ? .regular : .medium))
                .foregroundStyle(item.isCompleted ? textTertiary : textPrimary)
                .strikethrough(item.isCompleted, color: textTertiary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    // MARK: Medium

    private var todoMedium: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 8)
            HoloWidgetHairline(colorScheme: colorScheme)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(leadingItems(3, includeCompleted: true)) { item in
                    todoRow(item)
                }
            }
            .padding(.top, 6)
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    // MARK: Large

    private var todoLarge: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 10)
            HoloWidgetHairline(colorScheme: colorScheme)

            VStack(alignment: .leading, spacing: 0) {
                let displayItems = leadingItems(6, includeCompleted: true)
                ForEach(Array(displayItems.enumerated()), id: \.element.id) { idx, item in
                    todoRow(item)
                        .frame(maxHeight: .infinity)
                    if idx < displayItems.count - 1 {
                        HoloWidgetHairline(colorScheme: colorScheme)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            HoloWidgetHairline(colorScheme: colorScheme)

            Link(destination: tasksURL) {
                HStack(spacing: 10) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(trackTint)
                            Capsule()
                                .fill(primaryTint)
                                .frame(width: geo.size.width * progressRatio)
                        }
                    }
                    .frame(height: 4)

                    Text(progressText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(textSecondary)
                }
            }
            .padding(.top, 10)
        }
        .padding(16)
    }

    // MARK: 零件

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Link(destination: tasksURL) {
                HStack(spacing: 5.5) {
                    HoloWidgetSignalDot(color: primaryTint)
                    Text(value.pendingCount == 0 ? String(localized: "今日待办") : String(localized: "今日待办 · 剩 \(value.pendingCount) 项"))
                        .font(HoloWidgetTypography.serif(family == .systemLarge ? 15.5 : 14, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(textPrimary)
                    Spacer()
                    if !value.dateText.isEmpty {
                        Text(value.dateText)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(textTertiary)
                    }
                }
            }
            Link(destination: addTaskURL) {
                HoloWidgetTactileKey(style: .secondary, colorScheme: colorScheme, cornerRadius: 6) {
                    Text("+ 新建")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                }
            }
        }
    }

    private func leadingItems(_ limit: Int, includeCompleted: Bool) -> [HoloWidgetTodoItem] {
        var items = Array(value.items.filter { !$0.isCompleted }.prefix(limit))
        if includeCompleted, items.count < limit,
           let completed = value.items.first(where: \.isCompleted) {
            items.append(completed)
        }
        return items
    }

    private func todoRow(_ item: HoloWidgetTodoItem) -> some View {
        HStack(spacing: 4) {
            Button(intent: HoloTodoToggleIntent(taskID: item.id.uuidString)) {
                checkCircle(completed: item.isCompleted, size: family == .systemLarge ? 19 : 18)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, -7)

            Link(destination: item.detailDeepLink) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: family == .systemLarge ? 13.5 : 13, weight: item.isCompleted ? .regular : .medium))
                        .foregroundStyle(item.isCompleted ? textTertiary : textPrimary)
                        .strikethrough(item.isCompleted, color: textTertiary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if !item.isCompleted {
                        HoloWidgetTodoPriorityTag(item: item, colorScheme: colorScheme)
                    }
                }
                .contentShape(Rectangle())
            }
        }
    }

    private func checkCircle(completed: Bool, size: CGFloat) -> some View {
        ZStack {
            if completed {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(successTint)
                    .frame(width: size, height: size)
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.48, weight: .bold))
                    .foregroundStyle(Color.white)
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(textTertiary, lineWidth: 1.4)
                    .frame(width: size, height: size)
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("今日待办")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(textSecondary)
            Spacer(minLength: 0)
            Text("今日清朗，暂无待办")
                .font(HoloWidgetTypography.serif(family == .systemSmall ? 14.5 : 16, weight: .bold))
                .foregroundStyle(textPrimary)
            if family != .systemSmall {
                Text("有新安排时，随时在 Holo 记上一笔")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(textSecondary)
            }
            Spacer(minLength: 0)
            Text("+ 新建待办")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(primaryTint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(family == .systemSmall ? 14 : 16)
    }

    private var progressRatio: Double {
        guard value.totalToday > 0 else { return 0 }
        return min(1, Double(value.completedToday) / Double(value.totalToday))
    }

    private var progressText: String {
        "\(value.completedToday)/\(value.totalToday) · \(Int((progressRatio * 100).rounded()))%"
    }

    // MARK: - 锁屏矩形配件

    private var accessoryRectangular: some View {
        let nextTodo = value.items.first(where: { !$0.isCompleted })
        return VStack(alignment: .leading, spacing: 2) {
            Text(value.pendingCount == 0
                 ? String(localized: "今日待办 · 已清零")
                 : String(localized: "待办 · 剩 \(value.pendingCount) 项"))
                .font(.system(size: 11.5, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
            if let nextTodo {
                Text(nextTodo.title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            } else {
                Text(String(localized: "留白的一天"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(nextTodo?.detailDeepLink ?? tasksURL)
        .widgetAccentable()
    }

    private var primaryTint: Color { HoloWidgetBrand.primary(for: colorScheme) }
    private var successTint: Color { HoloWidgetBrand.success(for: colorScheme) }
    private var textPrimary: Color { HoloWidgetBrand.textPrimary(for: colorScheme) }
    private var textSecondary: Color { HoloWidgetBrand.textSecondary(for: colorScheme) }
    private var textTertiary: Color { HoloWidgetBrand.textTertiary(for: colorScheme) }
    private var trackTint: Color { HoloWidgetBrand.progressTrack(for: colorScheme) }
}
