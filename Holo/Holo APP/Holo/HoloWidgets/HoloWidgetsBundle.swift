//
//  HoloWidgetsBundle.swift
//  HoloWidgets
//
//  Holo 桌面、负一屏、锁屏与 iOS 18 控制中心小组件入口。
//

import WidgetKit
import SwiftUI

@main
struct HoloWidgetsBundle: WidgetBundle {
    var body: some Widget {
        HoloSingleHabitWidget()
        HoloSleepWidget()
        HoloDailyKanbanWidget()
        HoloFinanceWidget()
        HoloHabitWidget()
        HoloTodoWidget()
        HoloDailyInsightWidget()
        HoloLifeHeatmapWidget()
        HoloFocusWidget()
        HoloQuickActionsWidget()
        HoloThoughtMemoryWidget()
        HoloGoalWidget()
        HoloAnniversaryWidget()
        #if os(iOS)
        HoloVoiceLaunchWidget()
        HoloFocusLiveActivity()
        if #available(iOS 18.0, *) {
            HoloHabitIncrementControlWidget()
            HoloFocusControlWidget()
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
