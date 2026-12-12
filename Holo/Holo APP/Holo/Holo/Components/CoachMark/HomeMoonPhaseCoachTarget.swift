//
//  HomeMoonPhaseCoachTarget.swift
//  Holo
//
//  1.2.2 月相引导聚光灯的坐标上报修饰器。
//  仅在蒙版展示期间上报目标全局 frame，平时零 GeometryReader / 零布局开销。
//

import SwiftUI

enum HomeMoonPhaseCoachTargetID {
    static let iphoneSettings = "home.moonPhaseCoach.iphoneSettings"
    static let ipadSidebarSettings = "home.moonPhaseCoach.ipadSidebarSettings"
    static let ipadDrawerTrigger = "home.moonPhaseCoach.ipadDrawerTrigger"
}

struct HomeMoonPhaseCoachFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct MoonPhaseCoachReportingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var moonPhaseCoachReporting: Bool {
        get { self[MoonPhaseCoachReportingKey.self] }
        set { self[MoonPhaseCoachReportingKey.self] = newValue }
    }
}

private struct MoonPhaseCoachTargetModifier: ViewModifier {
    let id: String
    @Environment(\.moonPhaseCoachReporting) private var isReporting

    func body(content: Content) -> some View {
        content.background {
            if isReporting {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: HomeMoonPhaseCoachFramesKey.self,
                        value: [id: geo.frame(in: .global)]
                    )
                }
            }
        }
    }
}

extension View {
    func moonPhaseCoachTarget(_ id: String) -> some View {
        modifier(MoonPhaseCoachTargetModifier(id: id))
    }
}
