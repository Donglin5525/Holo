//
//  FocusComponents.swift
//  Holo
//
//  专注模块的小组件：纸感分段控件、胶囊选项、今日目标点、时长文案。
//

import SwiftUI

/// 纸感分段控件（原型里的「开始 | 统计」「周 月 年」「时长 次数」）
struct FocusSegmented<SegmentID: Hashable>: View {
    let items: [(value: SegmentID, title: String)]
    @Binding var selection: SegmentID
    var compact: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items.indices, id: \.self) { i in
                let item = items[i]
                let on = item.value == selection
                Button {
                    withAnimation(HoloAnimation.resolved(HoloAnimation.quick, reduceMotion: reduceMotion)) {
                        selection = item.value
                    }
                } label: {
                    Text(item.title)
                        .font(.system(size: compact ? 12 : 13, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Color.holoToolText : Color.holoToolTextSecondary)
                        .frame(maxWidth: compact ? nil : .infinity)
                        .padding(.horizontal, compact ? 12 : 0)
                        .padding(.vertical, compact ? 5 : 7)
                        .background(
                            RoundedRectangle(cornerRadius: compact ? 8 : 9, style: .continuous)
                                .fill(on ? Color.holoToolSurface : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: compact ? 10 : 12, style: .continuous).fill(Color.holoToolInset)
        )
    }
}

/// 胶囊选项（时长、休息）
struct FocusChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? Color.holoToolBackground : Color.holoToolText)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().fill(isOn ? Color.holoToolText : Color.holoToolInset))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 今日目标：一个个点填满（沿用年鉴点阵语言）
struct FocusGoalDots: View {
    let done: Int
    let goal: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<max(goal, 1), id: \.self) { i in
                Circle()
                    .fill(i < done ? Color.holoToolText : Color.clear)
                    .overlay(Circle().stroke(Color.holoToolText.opacity(i < done ? 1 : 0.3), lineWidth: 1))
                    .frame(width: 14, height: 14)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "今日目标"))
        .accessibilityValue("\(done)/\(goal)")
    }
}

enum FocusFormat {

    /// 「16 时 10 分」「45 分」
    static func duration(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return String(localized: "\(m) 分") }
        if m == 0 { return String(localized: "\(h) 时") }
        return String(localized: "\(h) 时 \(m) 分")
    }

    /// 倒计时 mm:ss（向上取整，避免 00:00 提前出现）
    static func clock(seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func time(_ date: Date) -> String { timeFormatter.string(from: date) }
}
