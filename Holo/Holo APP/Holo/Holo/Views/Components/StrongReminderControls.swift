//
//  StrongReminderControls.swift
//  Holo
//
//  任务与习惯共用的强提醒开关行与底锚定系统闹钟权限引导浮层。
//  放在 Views/Components 以避免功能模块间横向耦合。
//

import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

// MARK: - 可复用强提醒开关行（任务 / 习惯共用）

struct StrongReminderToggleRow: View {

    @Binding var isEnabled: Bool
    var isDisabled: Bool = false
    var showSummaryLink: Bool = false

    @ObservedObject private var scheduler = StrongReminderScheduler.shared
    @ObservedObject private var store = StrongReminderStore.shared
    @State private var showAuthSheet = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: HoloSpacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("强提醒")
                        .holoText(.body)
                        .foregroundStyle(isDisabled ? Color.holoToolTextSecondary : Color.holoToolText)

                    Text("到点全屏震动响铃，穿透静音")
                        .holoText(.metadata)
                        .foregroundStyle(Color.holoToolTextSecondary)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { isEnabled && !isDisabled },
                    set: { newValue in
                        handleToggle(newValue)
                    }
                ))
                .labelsHidden()
                .tint(.holoPrimary)
                .disabled(isDisabled)
            }
            .frame(minHeight: 48)

            if showSummaryLink && isEnabled && !isDisabled {
                HoloHairlineDivider()
                HStack {
                    Text("铃声与贪睡")
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoToolTextSecondary)
                    Spacer()
                    Text(store.summaryText)
                        .holoText(.supporting)
                        .foregroundStyle(Color.holoToolTextSecondary)
                        .monospacedDigit()
                }
                .frame(minHeight: 40)
            }
        }
        .sheet(isPresented: $showAuthSheet) {
            StrongReminderAuthSheet(
                status: scheduler.authorizationStatus,
                onAuthorize: {
                    Task {
                        let granted = await scheduler.requestAuthorization()
                        if granted {
                            isEnabled = true
                        }
                        showAuthSheet = false
                    }
                },
                onOpenSettings: {
                    #if canImport(UIKit)
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                    #endif
                    showAuthSheet = false
                },
                onCancel: {
                    showAuthSheet = false
                }
            )
            .presentationDetents([.height(250)])
            .presentationDragIndicator(.visible)
        }
    }

    private func handleToggle(_ newValue: Bool) {
        guard !isDisabled else { return }
        if !newValue {
            isEnabled = false
            return
        }
        scheduler.refreshAuthorizationStatus()
        if scheduler.isAuthorized {
            isEnabled = true
        } else {
            showAuthSheet = true
        }
    }
}

// MARK: - 底锚定系统闹钟权限引导抽屉

struct StrongReminderAuthSheet: View {
    let status: StrongReminderAuthorizationStatus
    let onAuthorize: () -> Void
    let onOpenSettings: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HoloSpacing.md) {
            Text("需要系统闹钟权限")
                .font(.custom("HoloNoteSerif-Bold", size: 19))
                .foregroundStyle(Color.holoToolText)

            Text("用于到点全屏持续震动与响铃，并穿透静音与专注模式。")
                .holoText(.supporting)
                .foregroundStyle(Color.holoToolTextSecondary)

            Spacer(minLength: 4)

            if status == .denied {
                Button("前往系统设置开启", action: onOpenSettings)
                    .buttonStyle(HoloPrimaryButtonStyle(isCapsule: false, fillsWidth: true))
            } else {
                Button("开启权限", action: onAuthorize)
                    .buttonStyle(HoloPrimaryButtonStyle(isCapsule: false, fillsWidth: true))
            }

            Button("取消", action: onCancel)
                .buttonStyle(HoloSecondaryButtonStyle(isCapsule: false, fillsWidth: true))
        }
        .padding(.horizontal, HoloSpacing.page)
        .padding(.top, HoloSpacing.lg)
        .padding(.bottom, HoloSpacing.md)
        .background(Color.holoToolBackground.ignoresSafeArea())
    }
}
