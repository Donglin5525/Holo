//
//  TaskRepeatOccurrenceViews.swift
//  Holo
//
//  重复任务「未来期」的只读展示件（数据来自 RepeatOccurrenceProjection，不是真实记录）：
//  - RepeatOccurrenceToken：「重复」字标，复用任务行外层轻标注的既有形态；
//  - RepeatOccurrenceText：日期时间文案（跟随语言）；
//  - TaskRepeatOccurrenceDetailContent / Sheet：只读详情（标题、时间、重复规则、所属任务）。
//    这一期还没生成，能做的只有「转到这条重复任务」——完成 / 编辑 / 删除一概不出现。
//

import SwiftUI

// MARK: - 文案

nonisolated enum RepeatOccurrenceText {

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMdE")
        return f
    }()

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    /// 「12月26日 周六」/「Sat, Dec 26」
    static func dayTitle(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }

    private static func clock(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    /// 行内时间：「14:00–15:00」/「09:00 截止」/「全天」
    static func timeText(dueDate: Date, isAllDay: Bool, plannedStart: Date?, plannedEnd: Date?) -> String {
        if let start = plannedStart, let end = plannedEnd {
            return "\(clock(start))–\(clock(end))"
        }
        if isAllDay { return String(localized: "全天") }
        return String(localized: "\(clock(dueDate)) 截止")
    }

    /// 详情里的一行时间：「12月26日 周六 · 09:00 截止」
    static func whenText(dueDate: Date, isAllDay: Bool, plannedStart: Date?, plannedEnd: Date?) -> String {
        "\(dayTitle(dueDate)) · \(timeText(dueDate: dueDate, isAllDay: isAllDay, plannedStart: plannedStart, plannedEnd: plannedEnd))"
    }

    static func timeText(_ occurrence: RepeatOccurrence) -> String {
        timeText(dueDate: occurrence.dueDate, isAllDay: occurrence.isAllDay,
                 plannedStart: occurrence.plannedStart, plannedEnd: occurrence.plannedEnd)
    }

    static func whenText(_ occurrence: RepeatOccurrence) -> String {
        whenText(dueDate: occurrence.dueDate, isAllDay: occurrence.isAllDay,
                 plannedStart: occurrence.plannedStart, plannedEnd: occurrence.plannedEnd)
    }
}

// MARK: - 「重复」字标

private extension RepeatOccurrence {
    /// 与任务行的重复标识是同一枚信号（TaskPaperRow.signalState）
    var repeatSignal: HoloStatusSignal {
        HoloStatusSignal(id: "repeat", priority: .p1Active, tone: .neutral, iconName: "repeat", text: repeatLabel)
    }
}

/// 「重复」字标：图标 + 短词，与真实任务行的重复标识同一形态
struct RepeatOccurrenceToken: View {
    let occurrence: RepeatOccurrence

    var body: some View {
        HoloStatusSignalStrip(signals: [occurrence.repeatSignal])
            .fixedSize(horizontal: true, vertical: false)
    }
}

/// 窄位置（月历格、周视图「全天」细带）里标记后续期的虚线色条：
/// 与真实任务条同一版式，只是实线色条换成虚线，表示「还没落地的预告」。
/// 这些位置放不下「重复」图标加短词，完整的重复标识在当天抽屉与只读详情里展示。
struct RepeatOccurrenceDashedBar: View {
    var height: CGFloat = 12

    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 0.5, y: 0))
            path.addLine(to: CGPoint(x: 0.5, y: height))
        }
        .stroke(Color.holoChartStone, style: StrokeStyle(lineWidth: 1, lineCap: .butt, dash: [2, 2]))
        .frame(width: 1, height: height)
        .accessibilityHidden(true)
    }
}

// MARK: - 只读详情

/// 未来期只读详情：标题、时间、重复规则、所属任务。
/// 「转到这条重复任务」由宿主放在弹层底栏，这里不自带按钮。
struct TaskRepeatOccurrenceDetailContent: View {
    let occurrence: RepeatOccurrence
    /// 所属任务（当前这一期）；它已不在当前快照里时为 nil
    let sourceTask: TaskRecordSnapshot?
    /// 回到当天清单（日抽屉内嵌时才传；独立弹层靠左上关闭）
    var onBack: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let onBack {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(String(localized: "回到这一天"))
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Color.holoInkSoft)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 4)
            }

            Text(occurrence.title)
                .font(.system(size: 19))
                .foregroundStyle(Color.holoInkDeep)
                .lineLimit(3)
                .padding(.bottom, 6)

            Text(RepeatOccurrenceText.whenText(occurrence))
                .font(.system(size: 13))
                .monospacedDigit()
                .foregroundStyle(Color.holoInkSoft)

            RepeatOccurrenceToken(occurrence: occurrence)
                .padding(.top, 12)

            HoloHairlineDivider()
                .padding(.vertical, 14)

            detailRow(String(localized: "重复规则"), value: occurrence.repeatDescription)
            detailRow(String(localized: "所属任务"), value: occurrence.title, footnote: sourceLine)

            Text(String(localized: "这是按重复规则提前画出的后续期。完成当前这一期后它才会正式生成，现在还不能直接修改或完成。"))
                .font(.system(size: 12.5))
                .foregroundStyle(Color.holoInkSoft)
                .lineSpacing(4)
                .padding(.top, 8)
        }
    }

    /// 所属任务当前这一期的时间；任务已不在时如实说明
    private var sourceLine: String {
        guard let sourceTask, let due = sourceTask.dueDate else {
            return String(localized: "原记录可能已被删除，或当前版本暂时无法打开。")
        }
        let when = RepeatOccurrenceText.whenText(dueDate: due, isAllDay: sourceTask.isAllDay, plannedStart: nil, plannedEnd: nil)
        return String(localized: "当前期 \(when)")
    }

    private func detailRow(_ title: String, value: String, footnote: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(Color.holoInkSoft)
            Text(value)
                .font(.system(size: 14.5))
                .foregroundStyle(Color.holoInkDeep)
                .fixedSize(horizontal: false, vertical: true)
            if let footnote {
                Text(footnote)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.holoInkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 14)
    }
}

/// 未来期只读详情弹层（给不在抽屉里的入口用：单日时间轴的「全天」条）
struct TaskRepeatOccurrenceDetailSheet: View {
    let occurrence: RepeatOccurrence
    let sourceTask: TaskRecordSnapshot?
    let onClose: () -> Void
    /// 「转到这条重复任务」；所属任务已不在时传 nil，底栏按钮随之不出现（没有可去的地方）
    var onJumpToTask: (() -> Void)? = nil

    var body: some View {
        HoloSheetScaffold(
            title: RepeatOccurrenceText.dayTitle(occurrence.dueDate),
            onClose: onClose,
            primaryTitle: onJumpToTask == nil ? nil : String(localized: "转到这条重复任务"),
            primaryAction: onJumpToTask,
            footerBackground: .holoToolBackground,
            footerShowsDivider: false
        ) {
            ScrollView {
                TaskRepeatOccurrenceDetailContent(occurrence: occurrence, sourceTask: sourceTask)
                    .padding(.horizontal, HoloSpacing.page)
                    .padding(.vertical, 8)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color.holoToolBackground)
    }
}
