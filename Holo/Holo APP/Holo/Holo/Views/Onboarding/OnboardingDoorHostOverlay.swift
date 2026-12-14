//
//  OnboardingDoorHostOverlay.swift
//  Holo
//
//  新手引导 V6 根层全屏容器：
//  放在 ContentView 最外层 ZStack（覆盖 iPhone 底栏与 iPad 侧边栏），
//  内部分发「选一扇门」首屏与「记好页」，避免使用 fullScreenCover 套 sheet 导致 presentation 卡死。
//

import SwiftUI

struct OnboardingDoorHostOverlay: View {

    @ObservedObject var coordinator: OnboardingDoorFlowCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.holoToolBackground.ignoresSafeArea()

            switch coordinator.step {
            case .doors:
                OnboardingDoorsView(
                    onSelectDoor: { door in
                        coordinator.selectDoor(door)
                    },
                    onSkip: {
                        coordinator.chooseBrowseFirst()
                    }
                )
                .transition(.opacity)

            case .done(let completion):
                OnboardingDoneView(
                    completion: completion,
                    showsReminderPrimer: coordinator.shouldShowNotificationPrimerOnDone,
                    onRecordAnother: {
                        coordinator.chooseRecordAnother()
                    },
                    onSkipReminderAndEnter: {
                        coordinator.chooseSkipReminderAndEnterHome()
                    },
                    onAcceptReminder: {
                        Task {
                            await coordinator.chooseRemindMe()
                        }
                    },
                    onChangeReminderTime: { hour, minute in
                        coordinator.updateDoneHabitReminderTime(hour: hour, minute: minute)
                    }
                )
                .transition(.opacity)

            #if os(iOS)
            case .appearance:
                OnboardingAppearance(coordinator: coordinator)
            #endif
            case .name:
                OnboardingNameView(
                    draft: $coordinator.nameDraft,
                    onConfirm: {
                        coordinator.commitName()
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(HoloAnimation.resolved(HoloAnimation.smooth, reduceMotion: reduceMotion), value: coordinator.step)
        .preferredColorScheme(DarkModeManager.shared.colorScheme)
    }
}
