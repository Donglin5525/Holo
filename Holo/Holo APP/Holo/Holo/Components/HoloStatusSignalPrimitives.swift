//
//  HoloStatusSignalPrimitives.swift
//  Holo
//
//  方向二「行内字标 + 异常独占胶囊」统一功能生效状态轻标注原语（2026-12-20 东林拍板）。
//  设计真源：docs/design/2026-12-20-功能生效状态外层轻标注/spec.md
//  原则：
//  - P0 异常/待处理态：全圆实体微胶囊（固定第 1 槽、永不折叠）
//  - P1 高感知已生效开关：彻底无框无底色，10.5pt 细图标 + 11pt 短词 + 细竖隔线
//  - 单行最多露 2 枚，第 3 项起收敛为 +N，点进轻详情查看全部参数
//

import SwiftUI

// MARK: - 1. 数据模型

nonisolated enum HoloStatusSignalPriority: Int, Comparable, Sendable {
    /// 异常 / 待处理态（强制首位、永不折叠）
    case p0Exception = 0
    /// 高感知已生效功能
    case p1Active = 1

    static func < (lhs: HoloStatusSignalPriority, rhs: HoloStatusSignalPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

nonisolated enum HoloStatusSignalTone: Equatable, Sendable {
    case warning
    case error
    case info
    case success
    case neutral
}

nonisolated struct HoloStatusSignal: Identifiable, Equatable, Sendable {
    let id: String
    let priority: HoloStatusSignalPriority
    let tone: HoloStatusSignalTone
    let iconName: String?
    let text: String
    let maxWidth: CGFloat?

    init(
        id: String,
        priority: HoloStatusSignalPriority,
        tone: HoloStatusSignalTone,
        iconName: String? = nil,
        text: String,
        maxWidth: CGFloat? = nil
    ) {
        self.id = id
        self.priority = priority
        self.tone = tone
        self.iconName = iconName
        self.text = text
        self.maxWidth = maxWidth
    }

    var isExceptionCapsule: Bool {
        priority == .p0Exception
    }
}

nonisolated struct HoloStatusSignalSelection: Equatable, Sendable {
    let visible: [HoloStatusSignal]
    let overflowCount: Int

    var isEmpty: Bool {
        visible.isEmpty && overflowCount == 0
    }
}

// MARK: - 2. 纯逻辑选择器与短词收敛器

nonisolated enum HoloStatusSignalSelector {
    static func select(
        from rawSignals: [HoloStatusSignal],
        maxVisible: Int = 2
    ) -> HoloStatusSignalSelection {
        guard maxVisible > 0, !rawSignals.isEmpty else {
            return HoloStatusSignalSelection(visible: [], overflowCount: max(0, rawSignals.count))
        }

        // 按 id 去重，保留首次出现
        var seen: Set<String> = []
        var deduped: [HoloStatusSignal] = []
        deduped.reserveCapacity(rawSignals.count)
        for item in rawSignals where seen.insert(item.id).inserted {
            deduped.append(item)
        }

        // 按 priority 稳定排序（保留同级内的声明顺序）
        let indexed = deduped.enumerated().sorted { lhs, rhs in
            if lhs.element.priority != rhs.element.priority {
                return lhs.element.priority < rhs.element.priority
            }
            return lhs.offset < rhs.offset
        }
        let sorted = indexed.map(\.element)

        let visible = Array(sorted.prefix(maxVisible))
        let overflowCount = max(0, sorted.count - visible.count)
        return HoloStatusSignalSelection(visible: visible, overflowCount: overflowCount)
    }
}

nonisolated enum HoloStatusSignalFormatter {
    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    /// 将计划执行起止时间格式化为 `HH:mm–HH:mm`；任一为空返回 nil。
    static func plannedRangeText(
        start: Date?,
        end: Date?,
        calendar: Calendar = .current
    ) -> String? {
        guard let start, let end, end > start else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "HH:mm"
        return "\(f.string(from: start))–\(f.string(from: end))"
    }

    /// 兼容任意来源的长重复文案，统一收敛为 ≤ 5 字外层短词。
    static func shortRepeatLabel(from raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 先去掉结束条件后缀（「，直到…」「，重复N次」）
        let base = trimmed
            .components(separatedBy: CharacterSet(charactersIn: "，,"))
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? trimmed

        let lower = base.lowercased()
        if lower == "daily" || base.contains("每天") || base.contains("每日") {
            return String(localized: "每天")
        }
        if base.contains("工作日") || lower == "weekdays" {
            return String(localized: "工作日")
        }
        if base.contains("每两周") || base.contains("每隔 2 周") || base.contains("每隔2周") {
            return String(localized: "每两周")
        }
        if let dayMatch = extractInterval(from: base, pattern: #"每隔\s*(\d+)\s*天"#) {
            return dayMatch == 1 ? String(localized: "每天") : String(localized: "每\(dayMatch)天")
        }
        if let weekMatch = extractInterval(from: base, pattern: #"每隔\s*(\d+)\s*周"#) {
            if weekMatch == 1 { return String(localized: "每周") }
            if weekMatch == 2 { return String(localized: "每两周") }
            return String(localized: "每\(weekMatch)周")
        }
        if let monthMatch = extractInterval(from: base, pattern: #"每隔\s*(\d+)\s*个?月"#) {
            return monthMatch == 1 ? String(localized: "每月") : String(localized: "每\(monthMatch)月")
        }
        if let yearMatch = extractInterval(from: base, pattern: #"每隔\s*(\d+)\s*年"#) {
            return yearMatch == 1 ? String(localized: "每年") : String(localized: "每\(yearMatch)年")
        }
        if lower == "weekly" || base.contains("每周") {
            return String(localized: "每周")
        }
        if lower == "monthly" || base.contains("每月") {
            return String(localized: "每月")
        }
        if lower == "yearly" || base.contains("每年") {
            return String(localized: "每年")
        }
        if base.count <= 4 {
            return base
        }
        return String(localized: "重复")
    }

    private static func extractInterval(from text: String, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let numRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Int(text[numRange])
    }

    /// 强提醒统一信号工厂：
    /// - 未开启：nil
    /// - 不支持平台（iOS 17–25 / macOS）：nil（不误报待授权）
    /// - 开启但未授权：P0 `.warning` 实体胶囊 `强提醒·待授权`
    /// - 开启且已授权：P1 `.info` 无框字标 `强提醒`（或 `强提醒 07:15`）
    static func strongReminderSignal(
        enabled: Bool,
        authStatusIsAuthorized: Bool,
        isPlatformSupported: Bool,
        timeSuffix: String? = nil
    ) -> (signal: HoloStatusSignal, needsAuthorizationAction: Bool)? {
        guard enabled, isPlatformSupported else { return nil }
        if !authStatusIsAuthorized {
            return (
                HoloStatusSignal(
                    id: "strongReminder",
                    priority: .p0Exception,
                    tone: .warning,
                    iconName: "bell.slash",
                    text: String(localized: "强提醒·待授权")
                ),
                true
            )
        }
        let label: String
        if let timeSuffix, !timeSuffix.isEmpty {
            label = String(localized: "强提醒 \(timeSuffix)")
        } else {
            label = String(localized: "强提醒")
        }
        return (
            HoloStatusSignal(
                id: "strongReminder",
                priority: .p1Active,
                tone: .info,
                iconName: "bell.badge.fill",
                text: label
            ),
            false
        )
    }
}

// MARK: - 3. 方向二视图组件（无框字标 + 异常独占胶囊）

struct HoloStatusSignalStrip: View {
    let signals: [HoloStatusSignal]
    var maxVisible: Int = 2
    var leadingInset: CGFloat = 0
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil

    private var selection: HoloStatusSignalSelection {
        HoloStatusSignalSelector.select(from: signals, maxVisible: maxVisible)
    }

    var body: some View {
        let sel = selection
        if !sel.isEmpty || (actionTitle != nil && onAction != nil) {
            HStack(alignment: .center, spacing: 6) {
                ForEach(Array(sel.visible.enumerated()), id: \.element.id) { index, signal in
                    if index > 0 && !sel.visible[index - 1].isExceptionCapsule && !signal.isExceptionCapsule {
                        separatorBar
                    }
                    signalItem(signal)
                }

                if sel.overflowCount > 0 {
                    if let last = sel.visible.last, !last.isExceptionCapsule {
                        separatorBar
                    }
                    Text("+\(sel.overflowCount)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: 4)

                if let actionTitle, !actionTitle.isEmpty, let onAction {
                    Button(action: onAction) {
                        Text(actionTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.holoToolAction)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.vertical, 3)
                            .padding(.leading, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.leading, leadingInset)
        }
    }

    private var separatorBar: some View {
        Rectangle()
            .fill(Color.holoToolBorder)
            .frame(width: 1, height: 9)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func signalItem(_ signal: HoloStatusSignal) -> some View {
        if signal.isExceptionCapsule {
            exceptionCapsule(signal)
        } else {
            bareToken(signal)
        }
    }

    private func exceptionCapsule(_ signal: HoloStatusSignal) -> some View {
        let fg = foregroundColor(for: signal.tone)
        let bg: Color = signal.tone == .error ? .holoErrorLight : Color.holoToolWarning.opacity(0.11)
        let border: Color = signal.tone == .error
            ? Color.holoToolError.opacity(0.45)
            : Color.holoToolWarning.opacity(0.48)

        return HStack(spacing: 3.5) {
            if let iconName = signal.iconName {
                Image(systemName: iconName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(signal.text)
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 7)
        .frame(height: 19)
        .background(bg, in: Capsule())
        .overlay {
            Capsule().strokeBorder(border, lineWidth: 0.75)
        }
        .frame(maxWidth: signal.maxWidth, alignment: .leading)
        .fixedSize(horizontal: signal.maxWidth == nil, vertical: true)
    }

    private func bareToken(_ signal: HoloStatusSignal) -> some View {
        HStack(spacing: 3) {
            if let iconName = signal.iconName {
                Image(systemName: iconName)
                    .font(.system(size: 10, weight: .medium))
                    .accessibilityHidden(true)
            }
            Text(signal.text)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(foregroundColor(for: signal.tone))
        .frame(maxWidth: signal.maxWidth, alignment: .leading)
        .fixedSize(horizontal: signal.maxWidth == nil, vertical: true)
    }

    private func foregroundColor(for tone: HoloStatusSignalTone) -> Color {
        switch tone {
        case .warning: return .holoToolWarning
        case .error: return .holoToolError
        case .info: return .holoToolInfo
        case .success: return .holoToolSuccess
        case .neutral: return .holoToolTextSecondary
        }
    }
}
