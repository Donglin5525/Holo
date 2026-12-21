//
//  HoloTimeStepper.swift
//  Holo
//
//  通知详情页时间步进器（「− 08:00 +」）：
//  步进走 SettingsTimeStepping 的 30 分钟吸附规则；点中间时间数字弹原生中文滚轮选择精确分钟。
//

import SwiftUI

struct HoloTimeStepper: View {
    @Binding var date: Date
    var disabled: Bool = false
    var onChange: () -> Void = {}

    @State private var showPickerSheet = false

    private var currentMinutes: Int {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return SettingsTimeStepping.minutes(hour: comps.hour ?? 8, minute: comps.minute ?? 0)
    }

    var body: some View {
        HStack(spacing: HoloPaperMetrics.stepperGap) {
            stepButton(systemName: "minus", enabled: !disabled && currentMinutes > 0) {
                applyMinutes(SettingsTimeStepping.previous(from: currentMinutes))
            }

            Button {
                guard !disabled else { return }
                showPickerSheet = true
            } label: {
                Text(SettingsTimeStepping.format(minutes: currentMinutes))
                    .font(.system(size: 16))
                    .monospacedDigit()
                    .foregroundStyle(disabled ? Color.holoInkSoft : Color.holoInkDeep)
                    .frame(minWidth: 52, minHeight: HoloPaperMetrics.hitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HoloPressStyle())
            .disabled(disabled)
            .accessibilityLabel(Text("选择时间 \(SettingsTimeStepping.format(minutes: currentMinutes))"))

            stepButton(systemName: "plus", enabled: !disabled && currentMinutes < SettingsTimeStepping.maxMinutes) {
                applyMinutes(SettingsTimeStepping.next(from: currentMinutes))
            }
        }
        .opacity(disabled ? 0.45 : 1)
        .sheet(isPresented: $showPickerSheet) {
            pickerSheet
        }
    }

    private func stepButton(systemName: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            HapticManager.selection()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color.holoToolTextSecondary)
                .frame(width: HoloPaperMetrics.stepperButton, height: HoloPaperMetrics.stepperButton)
                .overlay(Circle().strokeBorder(Color.holoRuleStrong, lineWidth: HoloPaperMetrics.hairline))
                .frame(width: HoloPaperMetrics.hitTarget, height: HoloPaperMetrics.hitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoloPressStyle())
        .disabled(!enabled)
    }

    private func applyMinutes(_ minutes: Int) {
        let comps = SettingsTimeStepping.components(minutes: minutes)
        var dateComps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        dateComps.hour = comps.hour
        dateComps.minute = comps.minute
        if let updated = Calendar.current.date(from: dateComps) {
            date = updated
            onChange()
        }
    }

    private var pickerSheet: some View {
        VStack(spacing: 12) {
            DatePicker(
                "",
                selection: Binding(
                    get: { date },
                    set: { newValue in
                        date = newValue
                        onChange()
                    }
                ),
                displayedComponents: .hourAndMinute
            )
            #if canImport(UIKit)
            .datePickerStyle(.wheel)
            #endif
            .labelsHidden()
            .environment(\.locale, SeedLanguage.current.displayLocale)

            Button("完成") {
                showPickerSheet = false
            }
            .buttonStyle(.holoPaperInk)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, 12)
        .presentationDetents([.height(300)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(HoloPaperMetrics.sheetCornerRadius)
        .presentationBackground(Color.holoToolBackground)
    }
}
