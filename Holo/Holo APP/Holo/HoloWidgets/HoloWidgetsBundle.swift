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
        HoloVoiceLaunchWidget()
        HoloFinanceWidget()
        HoloTodoWidget()
        HoloHabitWidget()
        HoloThoughtMemoryWidget()
        HoloGoalWidget()
        HoloAnniversaryWidget()
        HoloFocusLiveActivity()
        if #available(iOS 18.0, *) {
            HoloVoiceControlWidget()
            HoloBookkeepingControlWidget()
            HoloThoughtControlWidget()
        }
    }
}
