//
//  HomeMoonPhaseCoachCoordinator.swift
//  Holo
//
//  协调 1.2.2 首页月相切换聚光灯蒙版的展示、永久关闭与「去设置看看」一键直达。
//

import Foundation
import Combine

@MainActor
final class HomeMoonPhaseCoachCoordinator: ObservableObject {

    static let shared = HomeMoonPhaseCoachCoordinator()

    @Published var isPresented: Bool = false
    @Published var openAppearanceTrigger: Int = 0

    private let defaults: UserDefaults
    private var cancellables: Set<AnyCancellable> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        HomeTemplateManager.shared.$currentStyle
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                HomeMoonPhaseCoachSettings.markDismissed(defaults: self.defaults)
                self.isPresented = false
            }
            .store(in: &cancellables)
    }

    func resolveEligibilityAtLaunch() {
        HomeMoonPhaseCoachSettings.resolveEligibilityIfNeeded(defaults: defaults)
    }

    func evaluatePresentationIfNeeded(isHomeVisibleOnTop: Bool, deepLinkPending: Bool) {
        guard !isPresented else { return }
        guard HomeMoonPhaseCoachSettings.shouldPresent(
            isHomeVisibleOnTop: isHomeVisibleOnTop,
            deepLinkPending: deepLinkPending,
            defaults: defaults
        ) else {
            return
        }
        isPresented = true
    }

    func dismiss() {
        HomeMoonPhaseCoachSettings.markDismissed(defaults: defaults)
        isPresented = false
    }

    func openAppearanceSettings() {
        HomeMoonPhaseCoachSettings.markDismissed(defaults: defaults)
        isPresented = false
        openAppearanceTrigger += 1
    }
}
