//
//  HoloWidgetsBundle.swift
//  HoloWidgets
//
//  Holo 桌面、负一屏与 iOS 18 控制中心小组件入口。
//

import WidgetKit
import SwiftUI

@main
struct HoloWidgetsBundle: WidgetBundle {
    var body: some Widget {
        HoloDailyKanbanWidget()
        HoloQuickActionsWidget()
        HoloFinanceWidget()
        HoloTodoWidget()
        HoloHabitWidget()
        HoloThoughtMemoryWidget()
        HoloGoalWidget()
        HoloAnniversaryWidget()
        #if os(iOS)
        HoloVoiceLaunchWidget()
        HoloFocusLiveActivity()
        if #available(iOS 18.0, *) {
            HoloVoiceControlWidget()
            HoloBookkeepingControlWidget()
            HoloThoughtControlWidget()
        }
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            HoloStrongReminderLiveActivity()
        }
        #endif
        #endif
    }
}
