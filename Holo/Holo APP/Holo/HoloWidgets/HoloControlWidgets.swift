//
//  HoloControlWidgets.swift
//  HoloWidgets
//
//  iOS 18 控制中心与锁屏底栏快捷控件：
//  指定习惯静默 +1 / 专注 25 分钟 / 语音问 Holo / 快捷记一笔 / 闪念速记。
//

import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
struct HoloHabitIncrementControlProvider: AppIntentControlValueProvider {
    struct Value {
        let habitID: String
        let title: String
        let statusText: String
    }

    func previewValue(configuration: HoloControlHabitConfigIntent) -> Value {
        Value(habitID: "", title: configuration.selectedHabit?.title ?? String(localized: "戒烟"), statusText: "3/5")
    }

    func currentValue(configuration: HoloControlHabitConfigIntent) async throws -> Value {
        let snapshot = HoloWidgetSnapshotStore().readHabit()
        let pool = snapshot?.availableHabits ?? []
        let target = configuration.selectedHabit.flatMap { sel in pool.first(where: { $0.id.uuidString == sel.id }) }
            ?? pool.first(where: { $0.supportsQuickIncrement && $0.isBadHabit == true })
            ?? pool.first(where: { $0.supportsQuickIncrement })
            ?? pool.first(where: { $0.habitKind == .checkIn })
            ?? pool.first

        guard let target else {
            return Value(habitID: "", title: String(localized: "快捷习惯"), statusText: "+1")
        }
        let status: String = {
            if target.prefersNumericSheet {
                return String(localized: "需输数")
            }
            if target.supportsQuickIncrement {
                let current = target.todayValue ?? 0
                let curStr = current.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", current) : String(format: "%.1f", current)
                if let limit = target.targetValue, limit > 0 {
                    let limStr = limit.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", limit) : String(format: "%.1f", limit)
                    return "\(curStr)/\(limStr)"
                }
                return "\(curStr)"
            }
            return target.isCompletedToday ? String(localized: "已打") : String(localized: "打卡")
        }()
        return Value(habitID: target.id.uuidString, title: target.name, statusText: status)
    }
}

@available(iOS 18.0, *)
struct HoloHabitIncrementControlWidget: ControlWidget {
    let kind = HoloWidgetKind.controlHabitIncrement.rawValue

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(
            kind: kind,
            provider: HoloHabitIncrementControlProvider()
        ) { value in
            ControlWidgetButton(action: HoloControlHabitIncrementIntent(habitID: value.habitID)) {
                Label("\(value.title) \(value.statusText)", systemImage: "plus.circle.fill")
            }
        }
        .displayName("习惯快捷 +1")
        .description("不回桌面、不进 App，在控制中心直接给指定习惯 +1 或打卡。")
    }
}

@available(iOS 18.0, *)
struct HoloFocusControlWidget: ControlWidget {
    let kind = HoloWidgetKind.controlFocus.rawValue

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: kind) {
            ControlWidgetButton(action: HoloOpenFocusControlIntent()) {
                Label("专注 25m", systemImage: "timer")
            }
        }
        .displayName("专注 25 分钟")
        .description("一键打开 Holo 并开始一段 25 分钟专注。")
    }
}

@available(iOS 18.0, *)
struct HoloVoiceControlWidget: ControlWidget {
    let kind = HoloWidgetKind.controlVoice.rawValue

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: kind) {
            ControlWidgetButton(action: HoloOpenVoiceControlIntent()) {
                Label("问 Holo", systemImage: "waveform")
            }
        }
        .displayName("语音问 Holo")
        .description("一键打开 HoloAI 并直接拉起语音输入。")
    }
}

@available(iOS 18.0, *)
struct HoloBookkeepingControlWidget: ControlWidget {
    let kind = HoloWidgetKind.controlBookkeeping.rawValue

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: kind) {
            ControlWidgetButton(action: HoloOpenBookkeepingControlIntent()) {
                Label("记一笔", systemImage: "yensign.circle")
            }
        }
        .displayName("快捷记一笔")
        .description("一键打开 Holo 记账面板。")
    }
}

@available(iOS 18.0, *)
struct HoloThoughtControlWidget: ControlWidget {
    let kind = HoloWidgetKind.controlThought.rawValue

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: kind) {
            ControlWidgetButton(action: HoloOpenThoughtControlIntent()) {
                Label("闪念速记", systemImage: "square.and.pencil")
            }
        }
        .displayName("闪念速记")
        .description("一键打开 Holo 新想法编辑器。")
    }
}
