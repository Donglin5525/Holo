//
//  HoloControlWidgets.swift
//  HoloWidgets
//
//  iOS 18 控制中心与锁屏底栏 3 个快捷启动按钮：
//  语音问 Holo / 快捷记一笔 / 闪念速记（均对免费用户开放）。
//

import AppIntents
import SwiftUI
import WidgetKit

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
